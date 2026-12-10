#!/usr/bin/env python3
"""Test Crow's generated launcher and private store seeding without booting it.

Usage: python3 scripts/test-crow-container-runtime.py /nix/store/...-crow-ai-start [/nix/store/...-crow-ai-reload]
Build Crow first, then obtain the arguments from
nix eval --raw .#nixosConfigurations.crow.config.systemd.services.container@crow-ai.serviceConfig.ExecStart
nix eval --raw .#nixosConfigurations.crow.config.systemd.services."container@crow-ai".serviceConfig.ExecReload --apply builtins.head
The reload argument is optional; without it only the launcher is tested.
"""

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest


RUNTIME = Path(sys.argv.pop(1))
RELOAD = Path(sys.argv.pop(1)) if len(sys.argv) > 1 else None
SEED = Path(__file__).resolve().parents[1] / "hosts/crow/ai-container-seed-nix.sh"
BASH = shutil.which("bash")


def mock_script(directory, name, body):
    path = directory / name
    path.write_text(f"#!{sys.executable}\n{body}\n")
    path.chmod(0o755)
    return path


class CrowContainerRuntimeTests(unittest.TestCase):
    def test_launch_boundaries(self):
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            log = directory / "calls.jsonl"
            mock = mock_script(
                directory,
                "nspawn",
                "import json, os, sys\n"
                "with open(os.environ['CROW_TEST_LOG'], 'a') as output:\n"
                "    output.write(json.dumps(sys.argv[1:]) + '\\n')\n",
            )
            source, replacements = re.subn(
                r"/nix/store/[^\s]+/bin/systemd-nspawn", str(mock), RUNTIME.read_text()
            )
            self.assertEqual(replacements, 2)
            launcher = directory / "launch"
            launcher.write_text(source)
            root = directory / "existing-guest"
            root.mkdir()
            subprocess.run(
                [BASH, str(launcher)],
                env=os.environ | {
                    "root": str(root),
                    "CROW_TEST_LOG": str(log),
                    "EXTRA_NSPAWN_FLAGS": "--bind=/nix/var/nix/daemon-socket",
                },
                check=True,
            )
            bootstrap, guest = [json.loads(line) for line in log.read_text().splitlines()]
            for call in (bootstrap, guest):
                self.assertIn("--private-users=1048576:1048576", call)
                self.assertIn("--private-users-ownership=map", call)
                self.assertIn("--settings=no", call)
                self.assertIn("--notify-ready=yes", call)
                self.assertFalse(any("daemon-socket" in arg for arg in call))
                self.assertFalse(any("/nix/var/nix/db" in arg for arg in call))
            self.assertIn("--register=no", bootstrap)
            self.assertIn("--bind-ro=/nix/store:/nix/store:idmap", bootstrap)
            self.assertFalse(any(arg.startswith("--bind=/nix/store") for arg in bootstrap))
            self.assertIn("--bind=/var/lib/crow-ai/nix:/nix:idmap", guest)
            self.assertIn("--network-veth", guest)
            # The empty sysfs seed lets nested user namespaces mount sysfs
            # (rootless Docker/runc); only the boot invocation needs it.
            self.assertIn("--bind-ro=/run/crow-ai-sysfs-seed:/run/host/sysfs-seed", guest)
            self.assertFalse(any("sysfs-seed" in arg for arg in bootstrap))
            self.assertFalse(any(arg.startswith(("--bind=/nix/", "--bind-ro=/nix/store:")) for arg in guest))
            self.assertFalse(any("profiles/per-container" in arg for arg in guest))

    def seed(self, directory, paths):
        closure = directory / "paths"
        closure.write_text("\n".join(str(path) for path in paths) + "\n")
        return subprocess.run(
            [BASH, "-euo", "pipefail", str(SEED), str(directory / "nix"), str(closure)],
            capture_output=True,
            text=True,
        )

    def test_seed_copies_without_sharing_inodes_and_preserves_existing_state(self):
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            original = RUNTIME.read_bytes()
            self.assertEqual(self.seed(directory, [RUNTIME]).returncode, 0)
            destination = directory / "nix/store" / RUNTIME.name
            self.assertEqual(destination.read_bytes(), original)
            self.assertNotEqual(destination.stat().st_ino, RUNTIME.stat().st_ino)
            destination.chmod(0o644)
            destination.write_text("guest state")
            self.assertEqual(self.seed(directory, [RUNTIME]).returncode, 0)
            self.assertEqual(destination.read_text(), "guest state")
            self.assertEqual(RUNTIME.read_bytes(), original)

    def test_failed_seed_is_retryable_and_rejects_non_store_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            missing = Path("/nix/store/00000000000000000000000000000000-crow-test-missing")
            self.assertNotEqual(self.seed(directory, [missing]).returncode, 0)
            self.assertEqual(list((directory / "nix/store").iterdir()), [])
            self.assertNotEqual(self.seed(directory, ["/etc/passwd"]).returncode, 0)
            self.assertEqual(self.seed(directory, [RUNTIME]).returncode, 0)


@unittest.skipIf(
    RELOAD is None or sys.platform != "linux",
    "no reload script path given" if RELOAD is None else "boundary guard reads /proc",
)
class CrowContainerReloadTests(unittest.TestCase):
    def rewrite(self, text, mocks, registration, seed_root):
        """Point the generated script at test doubles and fixtures."""
        for pattern, replacement in [
            (r"/nix/store/[^\s]+/bin/systemd-nspawn", str(mocks["nspawn"])),
            (r"/nix/store/[^\s]+/bin/systemd-run", str(mocks["systemd-run"])),
            (r"/nix/store/[^\s]+/bin/systemctl", str(mocks["systemctl"])),
            (r"/nix/store/[^\s]+/registration", str(registration)),
            (r"/var/lib/nixos-containers/\.crow-ai-seed\.", str(seed_root) + "/seed."),
        ]:
            text, count = re.subn(pattern, replacement, text)
            self.assertGreaterEqual(count, 1)
        return text

    def expected_tokens(self, text):
        match = re.search(r"printf '%s\\n' (.*?)\s*\|", text, re.S)
        self.assertIsNotNone(match)
        # escapeShellArgs quotes arguments only when they need it.
        return [token.strip("'") for token in match.group(1).split()]

    def run_reload(self, helper_argv):
        """Run the reload with mocked binaries against a boundary helper."""
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            logs = {
                "nspawn": directory / "nspawn.jsonl",
                "systemd-run": directory / "systemd-run.jsonl",
            }
            mocks = {
                "nspawn": mock_script(
                    directory,
                    "nspawn",
                    "import json, os, sys\n"
                    f"with open({str(logs['nspawn'])!r}, 'a') as output:\n"
                    "    output.write(json.dumps(sys.argv[1:]) + '\\n')\n",
                ),
                "systemd-run": mock_script(
                    directory,
                    "systemd-run",
                    "import json, os, sys\n"
                    f"with open({str(logs['systemd-run'])!r}, 'a') as output:\n"
                    "    stdin = sys.stdin.read()\n"
                    "    output.write(json.dumps({'argv': sys.argv[1:],"
                    " 'stdin': stdin}) + '\\n')\n",
                ),
                "systemctl": mock_script(
                    directory,
                    "systemctl",
                    "import os, sys\n"
                    "if 'MainPID' in sys.argv:\n"
                    "    print(os.environ['CROW_TEST_MAIN_PID'])\n",
                ),
            }
            registration = directory / "registration"
            registration.write_text("registration-fixture\n")
            seed_root = directory / "seed-root"
            seed_root.mkdir()
            # The helper keeps the boundary tokens in its own argv (a plain
            # exec of sleep would replace them), exactly like nspawn does.
            helper_bin = directory / "boundary-helper"
            helper_bin.write_text("#!/bin/sh\nsleep 30\n")
            helper_bin.chmod(0o755)
            helper = subprocess.Popen([str(helper_bin)] + helper_argv)
            try:
                script = directory / "reload"
                script.write_text(
                    self.rewrite(RELOAD.read_text(), mocks, registration, seed_root)
                )
                script.chmod(0o755)
                result = subprocess.run(
                    [BASH, str(script)],
                    env=os.environ
                    | {"CROW_TEST_MAIN_PID": str(helper.pid)},
                    stdin=subprocess.DEVNULL,
                    capture_output=True,
                    text=True,
                )
            finally:
                helper.terminate()
                helper.wait()
            entries = {
                name: [json.loads(line) for line in log.read_text().splitlines()]
                for name, log in logs.items()
                if log.exists()
            }
            leftovers = list(seed_root.iterdir()) if seed_root.exists() else None
            return result, entries, leftovers

    def test_reload_refuses_changed_boundary(self):
        result, entries, _ = self.run_reload(["--bind=/rewired-boundary"])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("boundary changed", result.stderr)
        self.assertIn("Restart the container", result.stderr)
        self.assertEqual(entries.get("nspawn", []), [])
        self.assertEqual(entries.get("systemd-run", []), [])

    def test_reload_seeds_registers_and_activates_in_place(self):
        tokens = self.expected_tokens(RELOAD.read_text())
        result, entries, leftovers = self.run_reload(tokens)
        self.assertEqual(result.returncode, 0, result.stderr)

        seeds = entries.get("nspawn", [])
        self.assertEqual(len(seeds), 1)
        seed_call = seeds[0]
        self.assertIn("--register=no", seed_call)
        self.assertIn("--settings=no", seed_call)
        self.assertIn("--private-users=1048576:1048576", seed_call)
        self.assertIn("--private-users-ownership=map", seed_call)
        self.assertIn("--bind-ro=/nix/store:/nix/store:idmap", seed_call)
        self.assertIn("--bind=/var/lib/crow-ai/nix:/run/crow-private-nix:idmap", seed_call)
        self.assertIn("/run/crow-private-nix", seed_call)
        self.assertIn("/run/crow-nix-closure/store-paths", seed_call)
        # The throwaway seed root is cleaned up whether or not nspawn ran.
        self.assertEqual(leftovers, [])

        runs = entries.get("systemd-run", [])
        self.assertEqual(len(runs), 2)
        register, activate = runs
        self.assertIn("-M", register["argv"])
        self.assertIn("crow-ai", register["argv"])
        self.assertIn("--pipe", register["argv"])
        self.assertIn("--wait", register["argv"])
        self.assertIn("/run/current-system/sw/bin/sh", register["argv"])
        payload = register["argv"][register["argv"].index("-c") + 1]
        self.assertIn("nix-daemon.service", payload)
        self.assertIn("--load-db", payload)
        self.assertIn("--profile /nix/var/nix/profiles/system", payload)
        self.assertIn("gcroots/crow-runtime", payload)
        self.assertEqual(register["stdin"], "registration-fixture\n")
        self.assertIn("-M", activate["argv"])
        self.assertIn("crow-ai", activate["argv"])
        self.assertEqual(activate["argv"][-1], "switch")
        self.assertIn("/bin/switch-to-configuration", activate["argv"][-2])


if __name__ == "__main__":
    unittest.main()

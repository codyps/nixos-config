"""Safety contracts for Crow's host-only network recovery."""

import importlib.util
import json
import os
from pathlib import Path
import subprocess
import unittest
from unittest import mock


script = Path(os.environ.get(
    "CROW_NETWORK_RECOVER_SCRIPT",
    Path(__file__).resolve().parents[1] / "hosts/crow/network-recover.py",
))
spec = importlib.util.spec_from_file_location("crow_network_recover", script)
recovery = importlib.util.module_from_spec(spec)
spec.loader.exec_module(recovery)
NETWORKCTL = "/fixture/bin/networkctl"


def link(name, state="configured", carrier="carrier"):
    return {"Name": name, "AdministrativeState": state, "CarrierState": carrier}


class RecoveryTests(unittest.TestCase):
    def run_recovery(self, interfaces, failures=None, query_error=None, stdout=None):
        calls = []
        failures = failures or {}

        def run(command, **kwargs):
            calls.append(command)
            self.assertTrue(kwargs["check"])
            self.assertTrue(kwargs["capture_output"])
            self.assertTrue(kwargs["text"])
            self.assertNotIn("shell", kwargs)
            if command[-1] == "list":
                self.assertEqual(kwargs["timeout"], 10)
                if query_error:
                    raise query_error
                return subprocess.CompletedProcess(
                    command, 0, stdout if stdout is not None
                    else json.dumps({"Interfaces": interfaces}), "",
                )
            self.assertEqual(kwargs["timeout"], 20)
            if command[-1] in failures:
                raise failures[command[-1]]
            return subprocess.CompletedProcess(command, 0, "", "")

        with mock.patch.object(recovery.subprocess, "run", side_effect=run):
            result = recovery.recover(NETWORKCTL)
        return result, calls[1:]

    def test_healthy_links_are_untouched_even_without_addresses(self):
        result, calls = self.run_recovery([link("enp3s0"), link("wlp6s0")])
        self.assertEqual((result, calls), (0, []))

    def test_retries_only_failed_connected_host_links(self):
        result, calls = self.run_recovery([
            link("enp3s0", "failed"), link("wlp6s0", "failed"),
            link("ve-crow-ai", "failed"), link("tailscale0", "failed"),
            link("iv-enp3s0", "failed"), link("other", "failed"),
        ])
        self.assertEqual(result, 0)
        self.assertEqual(calls, [
            [NETWORKCTL, "reconfigure", "enp3s0"],
            [NETWORKCTL, "reconfigure", "wlp6s0"],
        ])

    def test_unplugged_and_unassociated_interfaces_are_untouched(self):
        result, calls = self.run_recovery([
            link("enp3s0", "failed", "no-carrier"),
            link("wlp6s0", "failed", "dormant"),
        ])
        self.assertEqual((result, calls), (0, []))

    def test_configuring_unmanaged_and_missing_links_are_untouched(self):
        for interfaces in (
            [], [link("enp3s0", "configuring")],
            [link("wlp6s0", "unmanaged")], [{"Name": "enp3s0"}],
        ):
            with self.subTest(interfaces=interfaces):
                self.assertEqual(self.run_recovery(interfaces), (0, []))

    def test_retry_error_does_not_prevent_recovering_the_other_interface(self):
        for error in (
            subprocess.CalledProcessError(1, [NETWORKCTL]),
            subprocess.TimeoutExpired([NETWORKCTL], 20),
            OSError("fixture failure"),
        ):
            with self.subTest(error=error):
                result, calls = self.run_recovery(
                    [link("enp3s0", "failed"), link("wlp6s0", "failed")],
                    failures={"enp3s0": error},
                )
                self.assertEqual(result, 1)
                self.assertEqual([call[-1] for call in calls], ["enp3s0", "wlp6s0"])

    def test_query_errors_never_modify_links(self):
        for error in (
            subprocess.CalledProcessError(1, [NETWORKCTL]),
            subprocess.TimeoutExpired([NETWORKCTL], 10),
            OSError("fixture failure"),
        ):
            with self.subTest(error=error):
                self.assertEqual(self.run_recovery([], query_error=error), (1, []))

    def test_malformed_state_never_modifies_links(self):
        for stdout in (
            "not json", "null", "[]", "{}",
            '{"Interfaces": {}}',
            '{"Interfaces": [null]}',
            '{"Interfaces": [{"Name": "enp3s0", "AdministrativeState": "failed", "CarrierState": "carrier"}, null]}',
        ):
            with self.subTest(stdout=stdout):
                self.assertEqual(self.run_recovery([], stdout=stdout), (1, []))


if __name__ == "__main__":
    unittest.main()

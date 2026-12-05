"""Close DSH 0.2.2-rc.1's explicit API-key dialog after a successful save.

Run inside npm exec's package environment, before starting the harness. This
touches only the pinned UI bundle, never the harness home or credential store.
"""

import json
from pathlib import Path
import shutil
import sys


ORIGINAL = """const finishCredential = (changed) => {
\t\t\t\tif (!changed) {
\t\t\t\t\tcomplete();
\t\t\t\t\treturn;
\t\t\t\t}
\t\t\t\tcontroller.load();
\t\t\t};"""
PATCHED = ORIGINAL.replace(
    "controller.load();", "controller.load();\n\t\t\t\tcomplete();"
)


def patch_bundle(package):
    manifest = json.loads((package / "package.json").read_text())
    if (manifest.get("name"), manifest.get("version")) != (
        "@deepseek-ai/dsh-client-ui-settings-models", "0.2.2-rc.1"
    ):
        raise RuntimeError("DeepSeek dialog hotfix requires UI package 0.2.2-rc.1")
    bundle = package / "lib/client.js"
    source = bundle.read_text()
    if source.count(PATCHED) == 1 and ORIGINAL not in source:
        return
    if source.count(ORIGINAL) != 1 or PATCHED in source:
        raise RuntimeError("DeepSeek dialog hotfix: unexpected UI bundle; refusing to patch")
    bundle.write_text(source.replace(ORIGINAL, PATCHED))


def main():
    executable = shutil.which("dsh")
    if executable is None:
        raise RuntimeError("Run the DeepSeek dialog hotfix inside npm exec")
    scope = Path(executable).resolve().parents[2]
    patch_bundle(scope / "dsh-client-ui-settings-models")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError) as error:
        sys.exit(str(error))

import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest


spec = importlib.util.spec_from_file_location(
    "deepseek_hotfix", Path(__file__).resolve().parents[1] / "hosts/crow/deepseek-harness-hotfix.py"
)
hotfix = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hotfix)


class DialogHotfixTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.package = Path(self.directory.name)
        (self.package / "lib").mkdir()
        (self.package / "package.json").write_text(json.dumps({
            "name": "@deepseek-ai/dsh-client-ui-settings-models", "version": "0.2.2-rc.1"
        }))
        self.bundle = self.package / "lib/client.js"
        self.bundle.write_text("// before\n" + hotfix.ORIGINAL + "\n// after\n")

    def test_successful_save_and_cancel_close_dialog(self):
        hotfix.patch_bundle(self.package)
        # Run the shipped handler: success must both refresh Models and close
        # the explicit dialog; cancellation closes without refreshing Models.
        script = """
        const assert = require('node:assert/strict');
        let loads = 0, closes = 0;
        const controller = { load() { loads++; return Promise.resolve(); } };
        const complete = () => { closes++; };
        """ + self.bundle.read_text() + """
        finishCredential(true);
        assert.equal(loads, 1);
        assert.equal(closes, 1);
        finishCredential(false);
        assert.equal(loads, 1);
        assert.equal(closes, 2);
        """
        subprocess.run(["node", "-"], input=script, text=True, check=True)

    def test_second_start_is_idempotent_and_preserves_surrounding_bundle(self):
        hotfix.patch_bundle(self.package)
        first = self.bundle.read_text()
        hotfix.patch_bundle(self.package)
        self.assertEqual(first, self.bundle.read_text())
        self.assertEqual(first, "// before\n" + hotfix.PATCHED + "\n// after\n")

    def test_unexpected_bundle_is_not_modified(self):
        for source in ["changed upstream", hotfix.ORIGINAL * 2]:
            with self.subTest(source=source):
                self.bundle.write_text(source)
                with self.assertRaises(RuntimeError):
                    hotfix.patch_bundle(self.package)
                self.assertEqual(self.bundle.read_text(), source)

    def test_other_release_is_not_modified(self):
        manifest = self.package / "package.json"
        manifest.write_text(manifest.read_text().replace("0.2.2-rc.1", "0.2.3"))
        original = self.bundle.read_text()
        with self.assertRaises(RuntimeError):
            hotfix.patch_bundle(self.package)
        self.assertEqual(self.bundle.read_text(), original)


if __name__ == "__main__":
    unittest.main()

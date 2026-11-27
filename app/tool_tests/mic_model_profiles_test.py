"""Packaging/restore checks: retained model store, selected resources and modes."""
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).parents[1] / "tools"))
from bundle_mic_models import bundle
from mic_model_profiles import PROFILES, active_profile, save_profile


class ModelProfilesTests(unittest.TestCase):
    def fixture(self, root):
        store = root / "model-store"
        store.mkdir()
        for name in PROFILES["all"]["models"]:
            folder = store / name
            folder.mkdir()
            (folder / "coremldata.bin").write_bytes(name.encode())
        for name in PROFILES["all"]["licenses"] + PROFILES["all"]["data"] + ["NOTICE.md"]:
            (store / name).write_text(name)
        (store / "manifest.json").write_text(json.dumps({"files": ["legacy"], "echoOnlyFrontend": {},
                                                       "dtln512": {}, "vocals": {}, "nkf": {}}))
        return store

    def snapshot(self, folder):
        return {str(p.relative_to(folder)): p.read_bytes() for p in folder.rglob("*") if p.is_file()}

    def test_focused_all_focused_without_pruning_store(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            store = self.fixture(root)
            original = self.snapshot(store)
            output = root / "Runner.app/NeuralMicModels"
            for name in ["focused", "all", "focused"]:
                result = bundle(store, output, name)
                self.assertEqual(result["enabledModes"], PROFILES[name]["modes"])
                self.assertEqual({p.name for p in output.glob("*.mlmodelc")}, set(PROFILES[name]["models"]))
                self.assertEqual(self.snapshot(store), original)
            manifest = json.loads((output / "manifest.json").read_text())
            self.assertEqual(set(manifest), {"dtln512", "vocals", "nkf"})
            self.assertFalse((output / "localvqe14_frontend.f32").exists())
            self.assertEqual(json.loads((output / "profile.json").read_text())["enabledModes"], [2, 9, 10])

    def test_missing_dependency_preserves_previous_app_resources(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            store = self.fixture(root)
            output = root / "Runner.app/NeuralMicModels"
            bundle(store, output, "focused")
            original = self.snapshot(output)
            (store / "NKFGain.mlmodelc/coremldata.bin").unlink()
            with self.assertRaisesRegex(ValueError, "Missing model resource"):
                bundle(store, output, "focused")
            self.assertEqual(self.snapshot(output), original)

    def test_refuses_model_store_and_arbitrary_output(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            store = self.fixture(root)
            original = self.snapshot(store)
            for output in [store, root / "recordings", root / "NeuralMicModels"]:
                with self.assertRaises(ValueError):
                    bundle(store, output, "focused")
            self.assertEqual(self.snapshot(store), original)

    def test_profile_defaults_and_restoration(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / "profile.json"
            self.assertEqual(active_profile(config), "focused")
            save_profile("all", config)
            self.assertEqual(active_profile(config), "all")
            save_profile("focused", config)
            self.assertEqual(active_profile(config), "focused")
            config.write_text('{"profile":"invalid"}')
            with self.assertRaises(ValueError):
                active_profile(config)


if __name__ == "__main__":
    unittest.main()

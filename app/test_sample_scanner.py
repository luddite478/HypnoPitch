import json
import tempfile
import unittest
from pathlib import Path

import sample_scanner


class SampleScannerIdentityTest(unittest.TestCase):
    def test_format_change_preserves_id_from_older_name(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            samples_dir = root / "samples"
            samples_dir.mkdir()
            (samples_dir / "New Kick.flac").write_bytes(b"re-encoded audio")
            old_id = "builtin.old_kick"
            wav_path = "samples/New Kick.wav"
            previous_manifest = root / "previous_manifest.json"
            previous_manifest.write_text(json.dumps({"samples": {old_id: {
                "path": wav_path,
                "sha256": "1" * 64,
                "legacy_hash_12": "1" * 12,
                "aliases": ["earlier_hash"],
                "legacy_paths": ["samples/Old Kick.wav"],
            }}}))
            args = dict(
                samples_dir=str(samples_dir),
                previous_manifest_path=str(previous_manifest),
            )
            with self.assertRaisesRegex(ValueError, "--allow-revised-builtin-audio"):
                sample_scanner.scan_samples_directory(**args)
            scanned = sample_scanner.scan_samples_directory(
                **args, allow_revised_builtin=True,
            )
            self.assertEqual(set(scanned["samples"]), {old_id})
            entry = scanned["samples"][old_id]
            self.assertEqual(entry["path"], "samples/New Kick.flac")
            self.assertIn("earlier_hash", entry["aliases"])
            self.assertIn("1" * 12, entry["aliases"])
            self.assertIn(wav_path, entry["legacy_paths"])
            self.assertIn("samples/Old Kick.wav", entry["legacy_paths"])
            self.assertIn("samples/New%20Kick.wav", entry["legacy_asset_keys"])

    def test_folder_migration_preserves_previous_id_for_reencoded_audio(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            samples_dir = root / "samples"
            current = (
                samples_dir
                / "Drums"
                / "Acoustic"
                / "Cymbals"
                / "Hi Hat"
                / "Hi Hat 14.wav"
            )
            current.parent.mkdir(parents=True)
            current.write_bytes(b"mono audio")

            previous_manifest = root / "previous_manifest.json"
            old_id = "builtin.drums.acoustic.plates.hi_hat.hi_hat_14"
            previous_manifest.write_text(
                json.dumps(
                    {
                        "samples": {
                            old_id: {
                                "path": "samples/Drums/Acoustic/Plates/Hi Hat/Hi Hat 14.wav",
                                "asset_key": "samples/Drums/Acoustic/Plates/Hi%20Hat/Hi%20Hat%2014.wav",
                                "built_in": True,
                                "sha256": "0" * 64,
                                "legacy_hash_12": "000000000000",
                                "aliases": ["old_alias"],
                            }
                        }
                    }
                )
            )

            migrations = root / "sample_identity_migrations.json"
            migrations.write_text(
                json.dumps(
                    {
                        "folder_migrations": [
                            {
                                "old_prefix": "samples/Drums/Acoustic/Plates/",
                                "new_prefix": "samples/Drums/Acoustic/Cymbals/",
                            }
                        ]
                    }
                )
            )

            scanned = sample_scanner.scan_samples_directory(
                str(samples_dir),
                previous_manifest_path=str(previous_manifest),
                identity_migrations_path=str(migrations),
                allow_revised_builtin=True,
            )

            entry = scanned["samples"][old_id]
            self.assertEqual(
                entry["path"],
                "samples/Drums/Acoustic/Cymbals/Hi Hat/Hi Hat 14.wav",
            )
            self.assertIn(
                "builtin.drums.acoustic.cymbals.hi_hat.hi_hat_14",
                entry["aliases"],
            )
            self.assertIn("old_alias", entry["aliases"])
            self.assertIn(
                "samples/Drums/Acoustic/Plates/Hi Hat/Hi Hat 14.wav",
                entry["legacy_paths"],
            )
            self.assertIn(
                "samples/Drums/Acoustic/Plates/Hi%20Hat/Hi%20Hat%2014.wav",
                entry["legacy_asset_keys"],
            )

    def test_folder_migration_requires_reencode_flag_when_audio_changes(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            samples_dir = root / "samples"
            current = samples_dir / "New" / "Kick.wav"
            current.parent.mkdir(parents=True)
            current.write_bytes(b"new audio")

            previous_manifest = root / "previous_manifest.json"
            previous_manifest.write_text(
                json.dumps(
                    {
                        "samples": {
                            "builtin.old.kick": {
                                "path": "samples/Old/Kick.wav",
                                "sha256": "1" * 64,
                                "legacy_hash_12": "111111111111",
                            }
                        }
                    }
                )
            )

            migrations = root / "sample_identity_migrations.json"
            migrations.write_text(
                json.dumps(
                    {
                        "folder_migrations": [
                            {
                                "old_prefix": "samples/Old/",
                                "new_prefix": "samples/New/",
                            }
                        ]
                    }
                )
            )

            with self.assertRaises(ValueError):
                sample_scanner.scan_samples_directory(
                    str(samples_dir),
                    previous_manifest_path=str(previous_manifest),
                    identity_migrations_path=str(migrations),
                )

    def test_previous_id_must_remain_reachable_or_be_explicitly_removed(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            samples_dir = root / "samples"
            current = samples_dir / "New" / "Kick.wav"
            current.parent.mkdir(parents=True)
            current.write_bytes(b"new audio")

            previous_manifest = root / "previous_manifest.json"
            previous_manifest.write_text(
                json.dumps(
                    {
                        "samples": {
                            "builtin.old.kick": {
                                "path": "samples/Old/Kick.wav",
                                "sha256": "1" * 64,
                                "legacy_hash_12": "111111111111",
                            }
                        }
                    }
                )
            )

            with self.assertRaises(ValueError):
                sample_scanner.scan_samples_directory(
                    str(samples_dir),
                    previous_manifest_path=str(previous_manifest),
                )


if __name__ == "__main__":
    unittest.main()

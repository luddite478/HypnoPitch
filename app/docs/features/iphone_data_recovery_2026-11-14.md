# iPhone data recovery — 2026-11-14

## Incident and recovery

The user authorized removing microphone/recorded-song placements from the latest
pattern, keeping regular sample notes. A file transfer was mistakenly directed
at `Documents/cache/latest_states` instead of the exact JSON filename. Read-back
caught that the directory had been replaced by the file. During recovery,
CoreDevice directory-copy behavior with `--remove-existing-content true` removed
data outside the intended cache destination. The user reported an empty pattern
list; `Documents/patterns.json` was absent.

A complete, hashed Documents backup existed before those writes. It contained
791 files and 742 audio files. It was restored, retaining the latest pre-cleanup
index and the precisely scoped pattern edit. CoreDevice-created directories had
UID 0 and were unsuitable for normal app writes. The already installed
`afcclient` app-container service restored the active directories under UID 501.
No additional mobile tooling was downloaded. A proposed cache-recovery code
experiment was removed without shipping; cache paths/formats are unchanged.

The user reopened the app and created newer recordings/checkpoints during the
recovery. Those files were recovered from the transfer backups and preserved.
The final latest pattern retains all 280 regular sample placements and the newer
mic take 27; its newly auto-inserted output-mix cell was removed. Other project
drafts match the original backup byte for byte.

Final checks after installing/launching the corrected release (PID 3887):

- All 12 original pattern IDs are present; the user confirms the list is back.
- All 24 indexed checkpoint files are present, including newer checkpoints.
- All 791 original files remain. All 742 original audio hashes match.
- All 1096 saved audio references resolve, including retained recovery copies.
- Restored active cache directories are owned by the app user (UID/GID 501).
- Newer checkpoint/audio files were separately compared byte for byte.
- A new post-update autosave and listening checks were not exercised.

Backup and reports:

- `/private/tmp/hp-recording-provenance-iphone.OCAoFn/before/Documents`
- `/private/tmp/hp-recording-provenance-iphone.OCAoFn/stable-latest-original.json`
- `/private/tmp/hp-recording-provenance-iphone.OCAoFn/verification-reviewed.json`
- `/private/tmp/hp-hidden-recording-investigation.H914Kb/isolated-playback-result.txt`

## Required safeguards for future device edits

- Never use `--remove-existing-content true` for app-data transfers. Its behavior
  in this recovery cleared more than the requested destination.
- Do not use `flutter install`, uninstall the app, or clear its storage to update.
- Before data edits, stop the app, take a complete backup, hash it, and confirm
  the relevant app process is still stopped immediately before writing.
- A single-file destination must include the **full filename**. Do not supply
  its parent directory as the destination.
- Prefer the existing AFC app-container service for manual data writes. Use
  exact paths, preserve a copy of every overwritten file, and read it back.
- Check active directory ownership/write access after a directory restoration.
  CoreDevice directory uploads created root-owned directories in this incident.
- Preserve newer user edits and recordings made during recovery. Compare the
  project index and union missing files from recovery copies before final checks.
- Verify project entries, drafts, checkpoints, audio/source hashes and all saved
  audio references. Valid JSON alone is insufficient.
- Keep the complete backup and recovery copies until the user has validated the
  restored projects. Do not remove shared source assets when clearing placements.

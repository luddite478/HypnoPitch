# Android microphone model inputs

Run `python3 tools/fetch_android_mic_models.py` from `app` before building Android.
It restores the two pinned DTLN TFLite files, the original MDX Vocals ONNX model,
and the pinned Android inference runtimes, verifying SHA-256 for each artifact.
The downloaded artifacts and model exports are ignored by Git.

On a fresh checkout, restore `nkf_gain.onnx` from a local copy matching the
hash in `tools/fetch_android_mic_models.py`, or regenerate it with
`tools/export_android_nkf_onnx.py` and verify the output hash. Run
`python3 tools/export_mic_aec14_frontend.py` to prepare the LocalVQE frontend
under `ios/NeuralMicModels/` before running the Android fetch script. The fetch
script copies and verifies those weights for Android.

For iOS preparation, see
[`docs/features/microphone_self_build.md`](../../docs/features/microphone_self_build.md).

Gradle stages the five model files as Android assets under `mic_models/`.
`MicrophonePlatformHandler` installs/verifies them on its worker, and passes the
private installed directory back for the existing native FFI model-directory
command. Files are verified once per artifact/hash/size/mtime per activity.
The models are not unconditional Flutter assets, so iPhone builds bundle only
their existing Core ML resources. No processing model or weights are substituted.

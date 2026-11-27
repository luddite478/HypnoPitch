LocalVQE v1.3 neural voice enhancement model, Apache-2.0.
Original model: https://github.com/localai-org/LocalVQE (LocalAI team).
Core ML conversion: https://huggingface.co/FluidInference/localvqe-coreml (FluidInference).
Model files are unmodified. Exact source revision and SHA-256 hashes: manifest.json.
HypnoPitch supplies its own host-clock capture, sample-rate conversion and Core ML adapter.
No FluidAudio package is linked. This experimental model is not a quality guarantee.

Fetch the compiled model before an iOS build: python3 app/tools/fetch_mic_neural_model.py
The app bundles the model and performs no runtime download or audio upload.

Echo-only alternative: LocalVQE v1.4-AEC, same upstream Apache-2.0 license.
Core ML conversion by aufklarer: https://huggingface.co/aufklarer/LocalVQE-v1.4-AEC-200K-CoreML
Matched host adaptive filter and codec from soniqo/speech-swift, Apache-2.0,
commit a57702e6f523fa36ac5532d2bdc5f35f701a052c. Original filter derives from
localai-org/LocalVQE. Controller data and analysis window are concatenated
without numeric modification; exact array order and hashes are in manifest.json.
No speech-swift package is linked. Source/provenance: native/third_party/localvqe_aec.

DTLN-AEC 512: original model/weights by Nils L. Westhausen (MIT),
https://github.com/breizhn/DTLN-aec . Core ML conversion by MimicScribe (MIT),
commit ecb641dcb4b152fd10b1261a869aaa1e8acf0174. Both MIT notices are bundled.
Model source packages are unmodified and hash-pinned. HypnoPitch supplies its own
strict offline adapter, complete-clip reference alignment and latency draining.
No MimicScribe Swift runtime or its linked gain controller is used.

UVR-MDX-NET Voc FT vocal separator: model by Kimberley Jensen, distributed via
Ultimate Vocal Remover / TRvlvr/model_repo, MIT. Core ML fp16 conversion by Gyoom,
https://huggingface.co/gyoom/UVR-MDX-CoreML , revision aa27ab16896fdb298cdb73cceb76c950e7580c00.
Conversion MIT license is bundled as MDX-CoreML-LICENSE. Hash-pinned model source
packages are unmodified. HypnoPitch implements the documented STFT/iSTFT contract
and chunk overlap-add locally, with no third-party runtime package linked.

NKF-AEC: Tencent / THL A29 Limited, BSD-3-Clause (NKF-LICENSE).
Official source/checkpoint: https://github.com/fjiang9/NKF-AEC .
HypnoPitch converts the 5302-parameter gain network to real-valued float32 Core ML
and hosts the STFT, reference alignment and adaptive filter natively. Source
package, upstream checkpoint and hashes are pinned in manifest.json. Reproduce
with app/tools/export_mic_nkf_model.py; normal builds only compile the bundled
source package with Xcode. Fixed common 0.1 model-input scaling is undone on
output. This experimental frontend is not a singing or movement-quality claim.

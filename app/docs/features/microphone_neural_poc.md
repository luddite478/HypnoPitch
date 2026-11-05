# Neural microphone experiment — 2026-11-03

For the current product goal, headphone/speaker distinction, candidate simple
controls, listening results and next experiments, start with
[Microphone recording: current status](microphone_recording_status.md).
This document preserves the iteration history and technical evidence. Early
sections describe the initial LocalVQE prototype; later revisions supersede its
model choice, sample-rate limits and UI details. The many-model menu is temporary
research UI. Calibration is an optional product candidate only if its benefit
justifies the extra step.

Current test (2026-11-04): **DTLN 512** is the default. **Vocals** and
**DTLN → Vocals** add stem-separation comparisons. **Filter only** and
**Filter → Vocals** test gentler adaptive subtraction. **Calibrate → Vocals**
adds one quiet loop before recording; Enhanced/Echo only remain.
Input is **Bottom**;
the front-mic approach was rejected by the user and removed from the UI.
Recording backing defaults to 0 dB; no automatic volume reduction is added.

## Initial neural-path decision and reason

The Apple VoiceProcessingIO experiment did not meet the user's quality target.
Voice broke up on dense backing notes; lowering playback helped but left audible
speaker bleed. Actual takes showed no missing input frames, digital clipping, or
render deadline misses. This does not prove that the speaker itself was linear.
The user deletes the old voice cell before each test: old-take playback was not
the cause. Further ducking or edge-fade changes do not address this failure.

The user accepts a few seconds of local processing after Stop. Replace the Apple
processed recording with **raw mic + actual speaker reference**, then run neural
acoustic echo cancellation off the audio thread. No mic monitoring or upload.
Already suppressed speech in old Apple-processed takes cannot be reliably
recovered; this needs new captures.

## Initial neural prototype

[LocalVQE v1.3](https://github.com/localai-org/LocalVQE) takes a microphone signal
and a playback reference. The [FluidInference Core ML conversion](https://huggingface.co/FluidInference/localvqe-coreml)
provides the fp32, 4096-sample variant used here. The model has 4.8M parameters,
approximately 19 MB of weights, 33 explicit recurrent states, and a 256-sample
algorithmic delay. Each take resets its states; the adapter drains and removes
the delay, preserving sample count. This is an experimental integration, not a
claim of reliable full-volume isolation on every phone.

Pinned model revision: `4205430781c240397073d6f7bf676fb4c732fc12`. All four compiled
files have SHA-256 checks in `ios/NeuralMicModels/manifest.json`. Apache-2.0 license
and attribution are bundled. No entire third-party Swift package is linked.
Run `python3 app/tools/fetch_mic_neural_model.py` from the repository root before
an iOS build; compiled model downloads are ignored by Git. No runtime network
access is needed. iOS 17+ is required for this experiment; the app's deployment
target remains iOS 14.

Considered alternatives: RNNoise/DeepFilterNet are useful noise suppressors but
do not provide this explicit playback-reference AEC contract. LocalVQE 1.4's
smaller echo-only model also needs its adaptive-filter/delay-estimator frontend;
its residual mask alone is not a substitute. DTLN-AEC is another explicit-reference
candidate, requiring a different inference runtime. Generic voice extraction
can also preserve unwanted vocals played by the speaker, so it is not the first
choice for a sequencer.

## Initial neural audio path and limits

1. Keep one AVAudioEngine owning SunVox output and microphone input. Use
   PlayAndRecord/default with Apple voice processing disabled. The first
   experiment requires 48 kHz built-in input and rejects other input rates.
2. Arm preallocated buffers, prime input/output for 120 ms, then start playback.
   Capture mic and post-application-gain output independently, with host timestamps
   and sample-continuity checks. There is no main-thread inference or file writing
   inside audio callbacks.
3. During capture, send the same mono waveform to both output channels and copy
   that waveform as the reference. Merely downmixing a stereo reference after
   sending different waveforms to the two speakers would leave unmatched echo.
   Ordinary playback remains stereo. Recording gain defaults to **0 dB**; the
   existing quieter choices remain available for controlled comparisons.
4. Stop the saved interval at main Stop or the native loop boundary. Gather
   another 100 ms for processing context; both streams must finish before the
   worker reads them. Crop the final result to the original start/end interval.
   Backing continues across repeated loops and during processing.
5. Map both first timestamps onto a common 48 kHz grid. Reject missing coverage
   inside the take or discontinuous streams. Use identical centered 127-tap FIR
   conversion to 16 kHz, then local Core ML CPU inference. Model delay handling
   is separate from acoustic echo delay, which the model estimates internally.
6. Save the cleaned **16 kHz mono voice** with 5 ms edge fades. Apply the fixed
   per-take voice gain described below, respecting the peak ceiling. Publish
   through the existing unused-slot/sample-library path, then ordinary playback.

The model's 8 kHz frequency ceiling is a real voice-quality limit. This first
version is not intended for full-bandwidth instruments. Hardware nonlinearities,
microphone clipping, moving the phone, or bad timestamp alignment may still
defeat cancellation. Physical output/input timing remains an acoustic validation
item; host timestamps alone do not prove sample-accurate physical alignment.

Cancellation invalidates the take generation; the worker checks between chunks
and never publishes stale work. A model/timing failure is surfaced to the user,
not silently replaced by uncleaned audio. The UI displays cleanup progress and
queues Play until the sample is ready.

One local comparison set is kept in `Library/Caches/mic_neural_latest/`:
`raw_mic.wav`, `speaker_reference.wav`, `clean_voice_unscaled.wav`, and
`clean_voice.wav`. It is overwritten
on the next successful take, excluded from backup, and never uploaded. Raw and
reference include processing context; cleaned voice is cropped. Per-take JSON
contains offsets, continuity, processing duration, model identity, and levels.

## Evidence before device listening

Desktop: Apple M1, Core ML CPU, release adapter. Eight evaluation pairs included
three public DTLN-AEC examples and synthetic mixtures of a voice-only public
recording with the app's kick/synth pattern. The synthetic room used known delayed
reflection taps, with linear and mild nonlinear speaker variants. This is not a
physical iPhone-room dataset, and one favorable fixture cannot establish reliability.

| Synthetic comparison | Measured result |
| --- | --- |
| Voice + linear backing echo | SI-SDR −4.54 → 7.34 dB; voice gain −1.23 dB |
| Voice + mildly nonlinear echo | SI-SDR −4.54 → 7.12 dB; voice gain −1.26 dB |
| Voice only | Level change −0.20 dB; SI-SDR 24.22 dB relative to input |
| Backing only | About 55 dB energy reduction in these two fixtures |
| Ten-second inputs | About 0.51–0.59 s inference on M1, excluding model load |

Do not use double-talk energy reduction as an echo metric: muting speech would
also reduce energy. The synthetic voice target allows checking preservation;
real public double-talk examples do not provide the same clean target here.

Host checks: FIR passband level/phase and alias rejection, timeline placement,
existing boundary/continuity/fade tests, four Dart transport tests, and changed
Dart-file analysis. The production Objective-C++ adapter matches the independent
Swift evaluation sample-for-sample, resets state across repeated takes, and
handles cancellation before inference. Physical-device performance and listening
results are recorded separately below.

### Physical device integration check

Release build installed on the connected iPhone SE (iPhone12,8), preserving app
storage. The opt-in `HP_MIC_NEURAL_CHECK=1` launch creates an empty in-memory
project and exercises capture → native loop boundary → Core ML → WAV → unused
Sampler → cell publication. It refuses to run over an initialized user project.
Normal launches do not execute it.

Result: state 7/published, Apple voice processing **off**, zero input/reference
discontinuities, transport still playing after the capture loop. Output was
31,679 frames at 16 kHz (about 1.98 seconds); cold model load plus inference took
0.865 seconds. The installed model weight hash matches the pinned manifest.
The app was then relaunched normally with both diagnostic launch flags disabled.
This empty-pattern check establishes integration, not dense-backing voice quality.
The user's listening test remains outstanding.

### Quiet voice feedback and output gain

The user reported better separation but very quiet saved voice. Their latest
7.97975-second take (`Mic_1793733551327.wav`) had raw-mic RMS −30.86 dBFS and
cleaned RMS −31.01 dBFS, with peaks −10.77 and −11.09 dBFS respectively. There
were no stream discontinuities or clipped samples. These are overall signal
levels, not isolated-speech quality measurements. The existing save path applied
unity gain, leaving the naturally low input level in the sample.

Revision `mic-neural-2` measures active 50 ms windows after cleanup, excluding
windows below −50 dBFS or 20 dB below the loudest window. It aims the 90th
percentile of remaining window RMS at −18 dBFS using one constant gain for the
whole take. Maximum boost is +18 dB, constrained by a −1 dBFS sample-peak ceiling.
Near-silent output is left at unity gain; model overshoot still gets attenuated.
No compressor, time-varying AGC, or voice gate is added. Boost also raises any
remaining echo/noise, so separation must still be judged at the new listening
level. `clean_voice_unscaled.wav` preserves the pre-gain model result for analysis.

Tests cover quiet speech level, long silent pauses, a limiting plosive,
near-silence, maximum boost, and oversized peaks. Diagnostics now report the
applied output gain, its dB value, pre-gain peak, and active-window level.

On the copied real take, the production gain calculation yields +9.27 dB,
bringing its peak from −11.09 to −1.82 dBFS. Native unit and iOS syntax checks
pass. The release build succeeded and was installed on the iPhone SE with normal
launch flags. Listening verification of the louder newly recorded sample is pending.

### Persistent playback-level drop after recording

The user observed normal samples becoming quieter during recording and remaining
quiet afterward; switching patterns restored loudness. The mic engine stays
prepared after a take, so its session policy also governs later playback.
Apple's SDK explicitly states that Measurement mode disables some input/output
dynamics processing and lowers output playback level. The latest take had 0 dB
recording attenuation, identical source/output peaks (0.491096), and +17.68 dB
saved-voice gain, consistent with a downstream playback-policy issue.

Revision `mic-neural-3` uses Default mode with the same PlayAndRecord,
MixWithOthers/DefaultToSpeaker policy as ordinary playback. Default mode is also
explicit at ordinary playback initialization. Apple voice-processing AEC remains
disabled; the neural model still handles cancellation. Default mode may retain
ordinary system processing, so input is not claimed to be completely unprocessed
hardware audio. Diagnostics now record actual mode/category, output port, and
mixer gain. No additional voice or backing boost was added in this revision.

The UI meter is callback peak multiplied by three, not a calibrated volume
percentage. Its 20–30% range represents roughly −23.5 to −20 dBFS input peaks;
saved-voice gain is applied afterward. Filling the meter is not a capture target.

Device verification after installation: revision 3 reported Default mode after
the take, mixer output gain 1, Apple voice processing off, zero input/reference
gaps, and successful cell publication while playback continued. The 1.98-second
integration take processed in 0.848 seconds. Normal launch flags were restored.
This checks session state and recording integration; the user's loudness and
dense-pattern separation comparison is still required.

### Echo-only alternative — 2026-11-04

At high speaker volume the user still hears broken/robotic voice; lowering
speaker volume improves it. They prefer keeping playback at the chosen level.
No automatic attenuation is introduced. The previous full enhancer remains
available; the new default **Echo only** selects LocalVQE v1.4-AEC's complete
hybrid: GCC-PHAT bulk-delay priming, learned adaptive Kalman filter, matched
512/256 sqrt-Hann codec, and stateful Core ML residual mask. It omits the older
model's joint noise-suppression/dereverberation task. [Model contract](https://huggingface.co/aufklarer/LocalVQE-v1.4-AEC-200K-CoreML).

The selector is available while stopped; **Enhanced** selects the previous
v1.3 model for the next take. Echo only needs iOS 18+. Both use the same capture,
voice-level adjustment, 16 kHz sample output, and 0 dB default recording backing.
Each take latches its model choice. States reset between takes; processing is
cancelled between frames and never falls back to a different model silently.
The codec drains/discards its 256-sample latency to preserve take timing.

Model revision: `10e904d53a1303bb46eb17950b1c840543d0af75`.
The matched controller/filter source is vendored unmodified from speech-swift
commit `a57702e6f523fa36ac5532d2bdc5f35f701a052c`, with Apache-2.0 license/provenance.
Controller/window float data is reproducible with
`python3 app/tools/export_mic_aec14_frontend.py`; the existing model-fetch script
verifies both model bundles and the controller/window hash. No Swift package or
runtime download is added. Diagnostics include model identity, estimated delay,
delay confidence, available built-in mic sources/polar patterns and selected mic.

Desktop checks use the same fixtures as v1.3, without output gain:

| Fixture | Enhanced v1.3 | Echo only v1.4 |
| --- | --- | --- |
| Voice only, SI-SDR vs original | 24.22 dB | 51.05 dB |
| Voice + linear simulated backing, SI-SDR | 7.34 dB | 10.68 dB |
| Voice + mildly nonlinear backing, SI-SDR | 7.12 dB | 10.97 dB |
| Backing only, energy reduction | ~55 dB | ~24–25 dB |
| Severe simulated speaker saturation, SI-SDR | 1.64 dB | 0.21 dB |

These tests suggest better speech preservation under some conditions, with more
residual echo. Both struggle with severe saturation; v1.4 is not established as
better at full phone volume. Its ten-second fixtures processed in about 0.50–0.57
seconds per pass on M1 CPU. The last stored real-phone pair was at **65%**, not
full volume, and has no clean speech target, so no objective full-volume quality
claim is made from it. Host tests cover fresh-state repeatability, nonfinite
input rejection, cancellation before/during inference, finite exact-length output,
and non-hop-aligned capture lengths. Changed Dart files pass analysis and the
existing four transport tests pass.

If both models damage speech at full volume, the next contained experiment is
**one backing-only calibration loop**. Record the actual acoustic backing while
the user stays quiet, then align/use that template on a subsequent identical loop.
Unlike the digital reference, it contains actual speaker distortion and room
reflections. The sequencer's repeated pattern makes this practical, although
movement, input gain drift and nondeterministic sample/effect playback must be
handled. This is a proposed optional calibration, not implemented or assumed to
solve the problem. Directional/front/back microphone selection is another
physical-separation experiment once device source capabilities are known.

### Directional input experiment

The iPhone SE reports Bottom/Omnidirectional, Front/Cardioid, and Back/Subcardioid
input choices. The existing path selected Bottom. A new stopped-transport input
selector exposes **Bottom** (baseline/default) and **Front directional**. Front
selects the built-in front data source with a Cardioid polar pattern; the user
should face the screen when speaking. Unsupported selection reports an error
instead of silently recording a different microphone. This is a physical-input
experiment, not a claim of improved separation before the listening comparison.

Changing input rebuilds the prepared engine while stopped, reruns input/output
readiness checks, and arms the next take. Model selection alone does not rebuild
the graph. The control row wraps on narrow screens. Actual selected source and
polar pattern are included in diagnostics. The device-check launch can select
front input with `HP_MIC_INPUT_CHECK=front` alongside `HP_MIC_NEURAL_CHECK=1`;
ordinary launches never run this check.

Physical iPhone SE check passed with actual **Front / Cardioid**, Default session
mode, Apple voice processing off, unity output mixer, zero stream gaps, and
successful sample publication while loops continued. Its 1.98-second take
processed in 0.596 seconds. This validates routing and integration, not improved
voice quality at full volume. Face the screen and compare a fresh take against
Bottom input using the same pattern/volume and selected model.

The explicit Bottom/Omnidirectional comparison also passed (0.226 s processing,
zero gaps, successful publication, continuing transport). The app was relaunched
normally with diagnostic recording disabled. Default input remains Bottom;
Front directional is an explicit user choice. Full-volume voice quality for
either input remains a listening-test result to collect.

### DTLN 512 and the bottom-mic baseline

The user gets a decent result only with Enhanced and −18 dB backing, and still
reports very poor full-volume voice. Front mic was rejected. Revision 5 forces
Bottom in the app, removes the front-mic selector, and restores Enhanced as the
default model. Recording gain stays a manual choice; the default is still 0 dB.

**DTLN 512** adds the 10.4M-parameter, approximately 40 MB two-stage
[DTLN-AEC model](https://github.com/breizhn/DTLN-aec), using the hash-pinned
[MimicScribe Core ML conversion](https://github.com/MimicScribe/dtln-aec-coreml)
at `ecb641dcb4b152fd10b1261a869aaa1e8acf0174`. The community conversion is
archived. Original/conversion MIT licenses are bundled. Source packages are
cached outside resources and compiled by the existing model-fetch script using
Xcode, avoiding duplicate source/compiled models in the app bundle.

The app has its own strict adapter: no linked input compressor, no hard clipping,
and no passthrough on inference failure. Core ML can use available compute units.
Before inference, whole-take averaged GCC-PHAT estimates reference delay within
±250 ms, rejecting weak correlation. Only the reference moves, preserving speech
timing. The 512/128 codec is unwindowed as in the original DTLN runner; it drains
and removes the 384-sample overlap latency. LSTM state resets for every take.

Tests include cancellation before alignment, during alignment, and during
inference; nonfinite-input rejection; fresh-state repeatability; exact finite
output length, including a real non-hop-aligned capture; and known-delay
synthetic signals. The native adapter exactly matches an independent Swift
runner sample-for-sample on the severe nonlinear fixture when both use the
known 240-sample delay. Automatic alignment found that same delay.

DTLN's synthetic voice-only SI-SDR was 19.11 dB (−0.16 dB gain), linear mixed
speech 10.00 dB, mild nonlinear 9.81 dB, and severe nonlinear 5.44 dB. On that
severe fixture, v1.3 scored 1.64 dB and v1.4 0.21 dB. This supports testing the
heavier alternative, not a full-volume phone-quality claim. Ten-second DTLN
inference took about 3.2 seconds on M1, excluding ~0.8-second model load.

The iPhone SE release build passed the DTLN device check: actual Bottom /
Omnidirectional input, model 2, Default session mode, unity output mixer,
Apple voice processing off, no stream gaps, and sample publication while
transport continued. Cold processing of the 1.98-second integration take took
2.331 seconds. The app was relaunched normally with diagnostics disabled.
This is an integration/performance check, not a full-volume quality result.

The last five valid user captures now retain synchronized float32 mic/reference
pairs and crop/settings metadata in `Library/Caches/mic_neural_takes/` (bounded
to approximately 20 MB for five maximum-length takes). This permits identical
take comparisons across models. These files stay local and are excluded from
backup; model failures retain valid captured data, cancellation discards the
cancelled take's archive. Opt-in device diagnostics do not consume this cache.
The previous latest-only WAV cache remains for convenient inspection.

### Music vocal separation and a two-stage path

The user finds DTLN 512 reasonably good and its speed acceptable. They requested
music stem/vocal-separation alternatives, then proposed cancelling playback first
(including any vocal samples in the backing) and applying another cleanup stage.
Revision 6 adds **Vocals** and **DTLN → Vocals**, with DTLN 512 retained as default.
No front-mic UI or automatic backing attenuation is introduced.

**Vocals** uses [UVR MDX-Net Voc FT](https://huggingface.co/gyoom/UVR-MDX-CoreML),
the approximately 33 MB fp16 Core ML conversion at
`aa27ab16896fdb298cdb73cceb76c950e7580c00` (MIT license/provenance bundled).
It predicts a vocal stem from the microphone mix without a playback reference.
The worker resamples original 48 kHz mic data to 44.1 kHz, duplicates mono to
stereo, and applies the documented complex-as-channels STFT contract: 6144 FFT,
1024 hop, 3072 frequency bins, 256 time frames, periodic Hann, centered reflect
padding, unnormalized analysis and normalized overlap-add synthesis. Output is
the vocal spectrogram, not the instrumental residual. Fixed model chunks use
overlapping crossfades, preserve exact sample count, and produce a 44.1 kHz WAV.

**DTLN → Vocals** first cancels the actual backing using DTLN and the reference,
then resamples its result into the vocal separator. Backing vocals can leak
through direct stem separation, so the first stage has a meaningful role. Its
16 kHz bandwidth limit remains; upsampling does not recover lost detail. Both
paths use the same per-take output-gain policy, evaluated with 50 ms windows at
the actual output rate. Normal capture/loop cutoff/publication semantics remain.

Core ML uses CPU+GPU for MDX. Loading and stateless inference are asynchronous;
the worker polls cancellation while waiting. Cancelled GPU jobs may finish,
but their callbacks retain their own input objects and never touch take buffers,
progress, or global capture state. This permits prompt worker shutdown instead
of waiting synchronously for an entire large inference. Tests cover nonfinite
input, exact finite sample count, repeatability, cancellation and immediate fresh
processing after cancellation. The native DSP/model result matches an independent
NumPy/Swift pipeline at about 70 dB SNR (maximum error 0.000117) on a voice fixture.
Resampler tests cover amplitude, phase, length, alias rejection and gain policy
at both 16 and 44.1 kHz. Changed Dart analysis and four transport tests pass.

Synthetic tests, all without output normalization:

| Fixture | DTLN 512 | Vocals alone | DTLN → Vocals |
| --- | --- | --- | --- |
| Severe nonlinear instrumental echo, SI-SDR | 5.44 dB | 8.17 dB | 5.64 dB |
| Backing containing another voice plus instruments, SI-SDR | 6.77 dB | −6.48 dB | 6.77 dB |

The second fixture stays below full scale (peak about 0.87); all models process
the same mixture and reference. These fixtures illustrate different failure
modes, not universal model rankings or phone listening results. Voice-only MDX
SI-SDR was 36.13 dB with −0.21 dB level change and zero measured output lag.
Warm MDX inference took about 0.5 s per fixed chunk on M1; phone measurements are
recorded separately. No claim is made that two stages always improve a take or
can restore voice erased by the first stage.

Both revision-6 iPhone SE checks passed with Bottom/Omnidirectional, Default
session mode, unity output mixer, Apple voice processing off, zero stream gaps,
and successful sample publication while transport continued. Direct Vocals took
5.722 s; DTLN → Vocals took 5.762 s for their approximately 1.98-second integration
takes (a fixed MDX context block is processed even for a short take). Outputs
were 87,315 / 87,316 frames at 44.1 kHz. Diagnostics were disabled on normal
relaunch. Full-volume listening quality remains the user's test.

An actual archived Bottom/100%-speaker/0-dB-backing take (`Mic_1793776804664`)
was also processed offline through all three paths using identical input. That
older archive has 16 kHz mic data, so direct stem input was upsampled and lacks
the extra bandwidth available to new raw-mic Vocals takes. Local comparison WAVs
use the same crop/edge fades/output-gain policy; no clean target exists for an
objective speech-quality score. These recordings stay outside the repository.

For future identical-take comparisons, each of the last five archived captures
also retains `mic_48k.f32`, with its frame count/rate in `take.json`. The total
cache bound is now approximately 50 MB for five maximum-length takes. Older
16 kHz-only archives remain readable. The latest two-stage debug capture also
keeps its unscaled first-stage output as `stage1_dtln.f32` at 16 kHz.

## Listening gate

Use the same phone position and speaker volume for: voice only, backing only,
voice over one kick column, and voice over the dense two-column pattern. Check
word/consonant preservation on each hit, speaker leakage, and the first/last word.
Also test singing, humming, sustained notes, vibrato, quiet tails and successive
same-singer vocal overdubs; speech alone is insufficient for the current goal.
Then increase speaker volume and test movement. Compare raw/reference/clean at
matched levels. A silent cleaned take is not a success when the user was talking.
The overall reliable-capture requirement remains open until these tests pass.

### Singing preservation: adaptive subtraction baseline (2026-11-04)

User listening: Vocals preserves singing well but retains existing backing vocals;
DTLN → Vocals is quieter and trims sustained-note tails. The stage causing the
loss has not yet been isolated by listening to its intermediate output.

Revision 7 adds **Filter only** (choice 5) and **Filter → Vocals** (choice 6).
These reuse the exact LocalVQE v1.4 adaptive frontend/controller but bypass the
Core ML residual suppression mask and its STFT codec. This is a different
configuration of existing weights, not a newly trained singing model. It directly
returns `mic - estimated_echo`, with no VAD, gate, speech enhancement, or codec
latency. Each take gets fresh filter state and bulk delay estimation.

The filter runs at 16 kHz. Its estimated echo (`mic16 - residual16`) is resampled
without delay and subtracted from the original aligned 48 kHz mic. The upper band
is preserved rather than reconstructed from 16 kHz. **Upper-band echo is also
preserved**, so this does not provide fullband echo cancellation. Filter only
saves at 48 kHz; the combined option runs MDX at 44.1 kHz. Existing whole-take gain
and edge fades apply. Defaults, speaker route, and manual backing gain are unchanged.
`stage1_filter.f32` stores the 16 kHz intermediate for local diagnostics; stale
stage files are removed when a different mode runs.

Host checks: exact sustained 220 Hz decaying-note passthrough with zero reference,
including a partial final hop; finite output, deterministic fresh-state repeats,
invalid input rejection, cancellation; known low-band subtraction retains an
11 kHz mic component and timing; zero echo preserves wideband input sample-exactly.
Synthetic SI-SDR for the frontend alone: linear mixture 7.56 dB, severe nonlinear
mixture -0.53 dB, backing-vocal mixture 3.64 dB. These are weaker echo-control
results than DTLN and motivate testing the preservation/leakage tradeoff rather
than claiming an overall improvement. CPU time ~0.26 s per 10-second take on M1.

Research evaluation: [Deep Echo Path Modeling (Interspeech 2024)](https://www.isca-archive.org/interspeech_2024/zhao24_interspeech.pdf),
[source/checkpoint](https://github.com/ZhaoF-i/Deep-echo-path-modeling-for-acoustic-echo-cancellation)
commit `7d43a712c1d27f089ef5c7946e782651197ad9a7`, ran locally in PyTorch with
only explicit-complex STFT/ISTFT compatibility changes for current PyTorch.
The checkpoint loaded strictly. Reference was aligned by whole-take correlation.
It passed finite/length checks and zero-reference passthrough but obtained only
0.65 dB SI-SDR on the linear fixture, -4.22 dB on severe nonlinear, and -0.06 dB
on backing vocals. These runs do not reproduce the paper's benchmark and are not
a claim that its published results are invalid; they give no reason to port this
checkpoint into the app yet. Source has no explicit license; it and its weights
remain outside the repository and app bundle.

Same-source listening comparison uses the user's latest combined-mode take
`Mic_1793780190524` (speaker 90%, backing 0 dB), processing its original 48 kHz mic
and synchronized 16 kHz reference through production adapters for all five modes.
Exports are cropped to the same interval and matched using one constant gain per
file to a common achievable active-window RMS, with a shared peak limit and only
5 ms edge fades. This comparison gain is for listening, not a change to app gain.
No reference clean live voice exists for these captures, so subjective preservation
and leakage remain the deciding tests.

Revision 7 release build installed on the iPhone SE. Filter → Vocals passed the
opt-in native device integration check: model 6, state 7 / sample published,
87,314 frames at 44.1 kHz, 4.216 s processing, zero input/reference discontinuities,
Bottom/Omnidirectional, Default session mode, mixer volume 1, Apple voice processing
disabled, and transport continuing after the recording loop. This check validates
integration, not subjective full-volume singing quality.
Filter only also passed on the device: model 5, state 7, 95,037 frames at 48 kHz,
0.162 s processing, zero discontinuities, and transport continued. Normal app
launch restored with diagnostic checks disabled after both tests.

User listening feedback after revision 7: Filter → Vocals is promising, but the
third vocal overdub retains some of the earlier backing vocal tracks. Filter only
captures substantial playback at backing 0 dB and is unsuitable as the final
cleaning path. Keep the combined path as the current subjective candidate; the
next experiment should improve reference-specific rejection of backing vocals,
not add more generic speech suppression. Proposed optional backing-only loop
calibration is pending a workflow preference from the user.

### Quiet-loop calibration → Vocals (revision 8, 2026-11-04)

User approved one backing-only calibration loop, followed automatically by a
voice recording on the next loop, with speaker volume unchanged. Choice 7,
**Calibrate → Vocals**, requires Loop mode. Existing model choices remain available.
The UI shows STAY QUIET / amber input meter, then SING NOW / red recording meter.
Stopping during calibration cancels without saving; stopping during the voice
loop saves a partial take. At the next boundary capture stops and playback keeps
looping. Only the second loop is saved into the selected cell.

Both loops use one continuous timestamp-aligned 48 kHz mic/reference capture.
The first native pattern boundary changes the voice-start marker; the next sets
the end marker. Preallocated storage allows two loops of at most 30 seconds each
plus context. The worker uses the full second-loop length to locate the preceding
quiet loop exactly (a manually stopped take uses the loop duration from section length and BPM,
then aligns the digital references to correct small engine rounding differences).
No inference, allocation, or file writes were added to audio callbacks.

`mic_calibration.h` performs frozen acoustic-template subtraction at 48 kHz.
It finds an integer alignment within ±128 samples and a constant gain using only
**digital playback** from the two loops. Neither alignment nor gain is fitted to
live singing. All acoustic-template reads are confined to the quiet loop; live singing cannot
be read back as a template. Subtraction ends at the voice-end marker. Quiet
pre-context is zeroed before MDX; post-stop context remains captured audio, since
transport may have stopped too.
Digital-reference correlation must reach 0.985, gain must stay within 0.9–1.1,
and the hardware speaker level must remain unchanged. An empty digital backing
skips subtraction. Mismatched backing is reported as an error, not silently saved.
The residual is sent to the same MDX vocal separator, at 44.1 kHz, with bounded
context; final timing, whole-take gain, fades and sample publication are unchanged.

Keep quiet during calibration and keep the phone/room geometry stable across
both passes. This assumes repeatable backing; random sound generators, changing
patterns/effects, movement, or speaker dynamics may reduce cancellation. The first
loop starts cold, whereas the second can contain previous-loop reverb/tails;
those differences may leave residual echo. Calibration can also capture ambient
noise, which is another reason to follow subtraction with VOCALS. These are known
experimental limits, not a claim of solved full-volume recording.

Calibration archives additionally contain `reference_48k.f32` and quiet-loop
markers/full-loop status for identical-take offline reprocessing. With two loops
and the extra wideband reference, five maximum-length calibration archives may
use approximately 154 MB of local Caches (bounded to five, no upload/backup).

Validation: controlled nonlinear speaker echo, 17-sample alignment change,
constant 1.03 playback gain, sustained decaying note plus a near-end component
correlated with the backing; subtraction preserves the expected voice within
1e-6. Also checked partial take, post-take context, unchanged calibration samples,
changed-backing rejection, zero-reference passthrough, cancellation, invalid
samples and invalid markers. Changed Dart files analyze cleanly; all four existing
transport-cycle tests pass. Native iOS 14-target syntax check passes.

Initial iPhone SE full-loop check passed with a generated repeatable backing:
model 7, calibration active/completed, full voice loop, digital correlation 1,
shift -5 samples, 88,196 saved frames at 44.1 kHz (only about 2 seconds, excluding
the quiet loop), state 7 / published, zero capture/reference gaps, transport
continued, Bottom/Omnidirectional, Default mode, mixer 1, and 4.095 s processing.
This verifies nonzero-reference alignment and integration, not singing quality.
Quiet-loop Stop passed on the physical phone: returned to ready (state 1),
calibration not completed, and no take file created.
Manual Stop during the voice loop also passed: calibration active/completed,
correlation 1, shift 0, full-loop flag false, 25,705 saved frames at 44.1 kHz
(~0.583 s), state 7 / published, no capture/reference gaps, processing 3.925 s.
Transport was stopped intentionally in this check. Copied WAV header/frame count
matches the report. The app was then relaunched normally with diagnostic flags off.

### Current handoff and product constraint (2026-11-04)

The latest user direction prioritizes an easy recording flow. Heavy echo/stem
processing belongs to the built-in-speaker experiment; future headphone/earphone
recording is separate work with lighter ambience/noise requirements. A possible
final speaker UI has a simple path (e.g. DTLN), a stronger path (echo removal plus
vocal separation), and an optional calibrated path only if listening demonstrates
a noticeable improvement. Neither three modes nor their final model names are
decided. The full current state and ordered tests are in the
[status and next-experiments document](microphone_recording_status.md).

Next: export the existing calibration subtraction and final MDX result from the
same singing take, with an optional removed-signal comparison; then run a separate
quiet-to-quiet cancellation test. Calibration-only output is not yet exposed by
the demo. User listening feedback on revision 8 remains pending. Full-band frozen
linear/nonlinear fitting is the following research direction if warranted by
those comparisons; the VOCALS-first subtraction proposal is lower priority.

### Same-capture calibration comparison (revision 9, 2026-11-04)

User listening feedback on revision 8: results are decent, with some leakage
acceptable for the lo-fi sound. This changes the immediate emphasis toward
preserving musical voice and understanding separator damage, rather than
requiring removal of every audible trace of backing. Same-singer overdub buildup
remains useful to check; no direct calibration-versus-filter advantage is inferred
from this feedback.

Revision 9 automatically retains the voice interval at four points: raw 48 kHz
mic, frozen calibration subtraction at 48 kHz, exact MDX input at 44.1 kHz and
unscaled MDX output at 44.1 kHz. `mic_calibration_comparison.h` writes float32
stages without gain, fades or clipping, and commits `comparison.json` last.
Exports live alongside each raw archive in `calibration_comparison/`; integration
checks use the latest-only cache instead and do not evict user captures. The
ordinary selected-cell sample still uses the same MDX output/gain/fades. There
is no additional app mode, normal recording step, or processing-weight change.

Saving the exact MDX input avoids recomputing resampling after cropping, which
would change boundary context and fractional sample phase. The manifest records
exact per-rate crops, MDX input offset, zero adapter delay, digital-only calibration
alignment/gain and the eventual sample gain. Raw take metadata now also records
exact 48 kHz crop coordinates and the expected loop period for partial stops.
The archive's success flag now includes the wideband reference write; a failed
reference file is not reported as a complete raw archive. The expected loop period
is reset at each take start rather than retaining an earlier take's value.

`app/tools/compare_mic_calibration.py` (NumPy) reads a copied export, writes
unscaled IEEE-float WAVs, a level-matched A/B PCM pair, and the aligned removed
signal with no gain fitting. Comparison gains use shared active 50 ms windows,
constant per-file gains, an achievable common RMS target, an 18 dB boost bound,
and −1 dBFS peak headroom. Absolute levels, the separator's level change, sample
gain and per-window levels remain separate. No clean target or quality score is
invented. `--quiet-only` requires that the tester stayed quiet during both loops;
it reports pre-MDX residual energy for the whole interval, the first 100 ms and
the remainder, without loudness matching or fitting to the second mic pass.
See the [developer comparison guide](microphone_calibration_comparison.md).

Five maximum-length calibration archives including these stages can occupy
about 265 MB of local Caches. Raw/reference data and comparison artifacts remain
local, excluded from backup, and outside the repository.

Host validation passed: byte-exact partial interval crops, correct MDX context
offset, over-full-scale float preservation, invalid ranges, nonfinite data,
cancellation and stale-success removal. Existing nonlinear calibration subtraction
checks pass unchanged. Python tests verify level matching/headroom, no silence
boost, true unscaled differences, known 6 dB stage loss, known 20 dB quiet residual
reduction, WAV preservation and rejection of incomplete or mixed exports. Native
iOS 14-target syntax check and signed release build pass.

iPhone SE full-loop integration passed: revision 9, model 7, stage export complete,
state 7/sample published, 88,196 frames at 44.1 kHz (95,996 at 48 kHz), digital
correlation 1, shift −4 samples, zero input/reference discontinuities, transport
continued, Bottom/Omnidirectional, Default session mode, mixer volume 1 and Apple
voice processing off. Model processing took 4.015 s, excluding diagnostic file
writes. The copied stage export passed the Mac tool end to end. This generated
backing integration capture contains no controlled singing target; its level
changes are not a musical-quality or acoustic-repeatability result.

Early Stop during the voice loop also passed on the phone: calibration completed,
full-loop flag false, stage export complete, state 7/published, 26,558 frames at
44.1 kHz (28,907 at 48 kHz, about 0.602 s), correlation 1, shift 0, zero stream
gaps and 3.364 s model processing. Playback was intentionally stopped. The Mac
tool accepted the partial export; its unscaled final stage, recorded sample gain
and production edge fades reconstruct the actual published PCM WAV within one
16-bit LSB. The normal app was relaunched with diagnostic flags disabled.

The phone's five cached user takes at the beginning of this session contained
DTLN/DTLN → Vocals, not a calibration capture. A new musical take with the revision-9
exports is needed for the actual stage listening comparison. The quiet-to-quiet
measurement remains a separate optional capture; the integration tests above
are not evidence that the user stayed quiet during both acoustic passes.

### Loud singing followed by speech: strong overdub leak (2026-11-04)

User recorded loud singing in `Mic_1793793263420`, then speech in
`Mic_1793793328851`, both **Calibrate → Vocals**. They report strong leakage of
the singing into the second sample. This exceeds their earlier acceptance of
small lo-fi leaks. The user stayed quiet during calibration but may have changed
volume. Saved speaker levels were 75% and 90% respectively. A between-take change
is valid if the new quiet loop uses the new level; these reports do not establish
a volume change within the second take's calibration/voice pair. The existing
start/end volume guard did not reject either take.

Both takes contain complete revision-9 stage exports, about eight seconds of voice
each, with Bottom input, Apple processing off, recording backing 0 dB, zero stream
gaps and no mic samples reported clipped. Processing was 6.888 s / 7.636 s. The
second render peak was 1.067 with 92 output samples over full scale. This is a
possible distortion contributor, not an established explanation of the leak.

For the speech take, raw mic RMS was −13.27 dBFS; subtraction RMS −13.05 dBFS;
MDX output RMS −15.74 dBFS. The separator changed total mixed-signal RMS by
−2.69 dB, and the published sample gain was **−1.68 dB** (peak headroom), not a
boost. These are levels, not echo-rejection or speech-preservation scores: there
is no clean speech target, and cancellation can change mixture phase/energy.
The first singing take's separator RMS change was −0.41 dB and final gain
−0.44 dB. Matched A/B and unscaled removed-signal files for both takes were
exported locally, outside the repository.

The second take's digital loop alignment passed (shift −15 samples, gain 0.99813,
sampled correlation 0.99913). A full-rate reference check gives correlation
0.99914 after the first 100 ms, with relative mismatch −27.63 dB; the first 100 ms
has a much larger cold-start mismatch. Good digital alignment does not establish
acoustic repeatability or explain the strong singing residual. No fitting to the
speech mic or new app processing has been applied. Next request: one separate
take with the same singing backing, staying quiet during BOTH loops, phone still
and volume fixed. This isolates pre-MDX acoustic subtraction from live speech.

### Quiet-repeat result and handheld-use constraint (2026-11-04)

The user recorded `Mic_1793793701886` in response to the request to stay quiet
during BOTH loops, then reported a somewhat better result when speaker volume
was unchanged and the phone completely still. They explicitly said that this is
unrealistic for everyday app usage. Stationarity is therefore a controlled-test
condition, not an accepted requirement for the everyday speaker path.

The quiet capture has complete revision-9 exports, speaker 90%, backing 0 dB,
Bottom/Omnidirectional, Apple voice processing off, zero input/reference gaps,
no reported mic clipping, and 5.946 s processing. Its render peak was 1.0507 with
128 output samples above full scale. Digital calibration passed: shift −13,
gain 0.99773 and sampled correlation 0.99893.

With no live voice asserted by the tester, raw second-pass mic RMS was −13.515
dBFS and subtraction RMS −13.439 dBFS: **−0.076 dB energy reduction**, effectively
no cancellation. Excluding the first 100 ms gives −0.092 dB. MDX subsequently
reduced total RMS by only 1.763 dB, and final sample gain was −0.694 dB. The
calibration template's RMS was −21.444 dBFS and its correlation with the second
acoustic pass was only 0.179. An independent integer-lag diagnostic over ±100 ms
found the largest whole-pass acoustic correlation at zero extra lag. These
measurements expose an acoustic-template mismatch before MDX; they do not prove
its physical cause or rule out fractional timing, gain/response dynamics, motion
or other captured sounds. No canceller was fitted to the second microphone pass.

Same-capture offline comparisons also ran the production DTLN 512 and
FILTER → VOCALS adapters on the saved singing, speech and quiet intervals. Each
baseline starts fresh with only 100 ms preceding context; it does not learn from
the preceding quiet loop. On the quiet capture, using a common 16 kHz analysis
band to avoid crediting DTLN solely for removing upper bandwidth, energy reductions
were 1.730 dB for DTLN, 1.682 dB for FILTER → VOCALS, 1.653 dB for the installed
CALIBRATE → VOCALS result, and −0.068 dB for subtraction alone. Excluding the
first 100 ms does not change that conclusion. Giving the two baseline models the
full eight-second quiet prelude instead produced 1.543 dB / 2.052 dB reduction,
still weak on this take. These are single-capture measurements, not overall model
rankings. Level-matched singing/speech baseline WAVs and unscaled quiet results
remain local outside the repository.

Next direction: deprioritize mandatory static calibration. Preserve the existing
baselines and stage exports while investigating reference-driven echo modelling
that can handle a changing acoustic path. A frozen 48 kHz model can still diagnose
stationary full-band modelling limitations, but cannot be presented as a solution
to handheld movement without that evidence. Validate on held-out quiet audio,
then musical voice and normal phone movement; do not tune cancellation to erase
the live singer or infer voice preservation from a quiet residual alone.

### Frozen 48 kHz FIR experiment (2026-11-04)

Added `app/tools/fit_mic_echo_model.py` and its numerical/data-isolation tests.
The [full experiment guide](microphone_frozen_echo_model.md) documents inputs,
splits, reference look-ahead guard, candidate grid, solver and reproduction.
Only quiet-loop training/validation choose coefficients, delay or regularization;
the second microphone loop never participates in fitting or model selection.

On `Mic_1793793701886`, the final selected 8192-tap/ridge-0.0001 model gives
16.39 dB training and 11.34 dB separate first-loop quiet validation reduction,
but only 0.044 dB on the following user-designated quiet loop (0.022 dB after
excluding startup). The existing template gave −0.076 dB. The fixed grid's nine
final fits all converged; selected CG took 2614 iterations / about 21 s, and the
grid about 38 s on the desktop. No app inference-speed claim is implied.

Convolution support and convergence were audited using quiet training/validation
and controlled fixtures before the final run. The final support covers both sides
of the training correlation peak, with reference look-ahead guarded out of the
second loop during validation. The second loop is a reused diagnostic holdout,
not a fresh prospective repeat. No live-voice data or second-loop energy chose
the final coefficients, offset, ridge or output gain.

Four checks pass: explicit matrix/FFT adjoint and ridge-solve parity; preservation
of a decaying musical target correlated with playback; unchanged model/selection
when both second-loop mic and reference are replaced; invalid input/shift checks;
and a known linear echo driven by this actual recorded playback reference. That
last controlled target gives 41.04 dB validation and 42.26 dB second-loop reduction.
It checks the fitter and excitation, not real-device echo cancellation quality.

Raw mic, predicted echo, unscaled residual, model coefficients and candidate
reports are local in temporary storage. The app remains mic-neural-9. Because
real second-loop reduction is negligible, no MDX cascade, new app mode, install,
or singing-quality claim follows this experiment. Raw-loop audition was requested
to verify the quiet annotation: the second mic pass is substantially louder and
different from the first. Until confirmed, quiet-loop energy scores are conditional
on the tester's assertion. Source review found no intentional processing/route/gain
change at the calibration-to-voice boundary; it updates time markers and UI labels,
while audio capture remains continuous. The physical cause remains unresolved.

### Raw-loop listening clarification (2026-11-04)

The user hears one voice in the first raw loop and an additional voice line in
the second. When asked its source, they clarify that the project contains two
saved voice samples and the second loop includes both: these are project
playback voices, not a new live performance. This supports treating the take as
backing-only. It does not by itself establish a change in the digital backing,
whose recorded references matched closely. The voice-count difference in the
mic remains an observation to investigate, not a proven input/route bug.

The supplied quiet-loop audition clips were raw microphone input, at one shared
gain, with only small edge fades. Audible instruments there are expected and do
not demonstrate an isolation failure. The actual frozen-model residual is
exported separately. A temporary concern that the extra line might be wanted live
voice is resolved by the user's clarification; the near-zero second-loop model
reduction remains poor under this backing-only annotation. No new app processing
or installation followed this clarification.

### Reference/file-timeline audit (2026-11-04)

The user hears only one voice in the exported digital reference. This was treated
as a clue, not proof of an omitted playback path. Read-only inspection of the
project snapshot found the two current voice cells are slot 75
`Mic_1793793666224.wav` and slot 76 `Mic_1793793701886.wav`, not the older
singing/speech pair `Mic_1793793263420` / `Mic_1793793328851` initially considered
for source matching. The snapshot was saved later than the captures and cannot
alone reconstruct historical cell assignments.

Both actual library WAVs match their project sample-ID SHA-256 hashes, and both
reconstruct from their own archived final stages with exactly zero PCM error.
After accounting for the existing playback pitch (−1 semitone in this audit),
slot 75 has reference correlation about 0.347 in both loops, source phase 43
samples, and fitted digital gains 0.4031 / 0.4027. This is a digital provenance
check, not a canceller fitted to the live mic. Slot 76's similarly tested match
is weak (~0.036), and that exact new file was generated from this capture's
microphone interval; it could not itself be backing during its own creation.
This does not rule out a different saved sample, another audio path, or live
performance as the additional mic voice. It also does not establish a general
sampler-pitch defect; no pitch behavior was changed.

The earlier interpretation of "two voices currently saved in the project" as
proof of two playback voices during the take is insufficient. A direct question
was asked: during this take's SING NOW loop, did the user perform the second
voice or remain completely silent? Until clarified, quiet-only energy metrics
and conclusions based on that label are provisional; preserving a wanted new
voice can leave substantial total energy. This note supersedes the certainty
of the previous raw-loop clarification about playback-only provenance.

Source tracing found the reference is copied from the same mono SunVox render
buffer sent to both AVAudioEngine output channels. Sequencer and native previews
use that render graph. A separate just_audio library player exists and is not
stopped directly by MicRecordingState; some navigation paths stop it, but its runtime
state in this take is unknown. The legacy miniaudio device is requested to stop
on demo preparation. Neither source inspection nor the audition proves an
unreferenced player actually ran. No speculative audio-path fix, model change,
installation, or new phone capture was performed during this audit.

### Faster alternative trials: NKF / NKF → VOCALS (2026-11-04)

The user does not remember the disputed take's exact performance and explicitly
asks to stop spending time on that case and test different solutions. The quiet
annotation remains unverified; earlier second-loop energy ratios are not reliable
echo-rejection scores. No further answer about that take is required as a gate.

Tested official NKF-AEC (5302 parameters, 16 kHz) on the original singing
`Mic_1793793263420` and speech `Mic_1793793328851`. Exports compare A: installed
CALIBRATE → VOCALS output, B: adaptive NKF, C: NKF followed by the same production
resampler/MDX adapter. NKF uses no quiet-loop template or fitted quiet-loop model.
The [comparison guide](microphone_nkf_comparison.md) records source pins, exact
procedure, commands, validation and the listening pack.

The raw checkpoint at native input level diverged on loud singing (peak ~404.6).
A fixed common input scale 0.1, undone on output, stabilized both tested takes;
this is an experimental frontend change, not a physical backing-volume reduction.
The failed output was not included in audition files. Strict loading, zero-reference
note/tail passthrough (max error 2.98e-8), fresh-state exact repeat, finite output,
partial-hop length preservation, native MDX length and PCM headroom checks pass.
NKF processing took 0.49 / 0.45 s on desktop CPU, excluding load/MDX; no phone
performance or movement claim. Level-matched three-way listening files for both
performances are ready locally in `/private/tmp/hypnopitch-NKF-comparison.zip`.
User listening preference is pending. No app build, default, phone installation,
or normal recording workflow changed; next work is listening, not case forensics.

### Self-build phone options: revision 10 (2026-11-04)

The user requested building and installing the solutions themselves. Source
revision **mic-neural-10** adds model 8 **NKF** and model 9 **NKF → Vocals** to
the demo menu; the button displays r10. Both record immediately, without a quiet
loop or Loop-mode requirement. DTLN 512 remains default. Backing stays 0 dB,
Bottom input, no monitoring, and the same selected-cell/library publication path.

The 5302-parameter gain network was converted from the pinned official checkpoint
to real-valued float32 Core ML. Explicit GRU cells match PyTorch's recurrent
implementation; the native host implements centered STFT/iSTFT, fresh adaptive
state, the 0.1/undo scaling, bounded GCC-PHAT and the linear filter updates. No
Python runtime is added to iOS. The small source package is bundled in the repo;
the standard model-preparation script verifies its hashes and compiles it with
Xcode. Provenance/checkpoint/conversion hashes and BSD-3-Clause notice are bundled.

Host native checks passed: exact fresh-state repeat, cancellation before and
during processing followed by successful fresh processing, nonfinite input
rejection, partial-hop count, zero-reference decaying note/tail passthrough
(max error 3.7e-8), and finite output. On identical singing/speech input boundaries
and the same delay, native output matches pinned PyTorch at 132.20 / 131.36 dB SNR,
max error 4.77e-7. Native delays match those takes' 175 / 174 samples at 16 kHz.
Warm native processing took 0.313 / 0.377 s on the desktop; no phone speed claim.
Native NKF followed by production MDX returns finite, exact-length output.

The native GCC FFT is padded to a power of two; its grid can differ from upstream
Python's arbitrary-length FFT. Parity isolates the neural/DSP implementation using
the same native-reported delay. The Python evaluator now uses reference history
only inside its input interval, matching the native boundary convention; the old
offline packs had a few extra milliseconds of reference pre-history. No delay is
applied to the wanted mic timeline.

iOS 14-target syntax checks, Flutter analysis, the four transport tests and an
unsigned iOS release build passed. The resource bundle includes NKFGain and its
license. No r10 install or physical phone test was performed: the user will build,
sign and install it with [these instructions](microphone_self_build.md). Phone
latency/memory, route recovery, normal-motion robustness and subjective musical
quality remain user/device tests. This is an experiment, not a confirmed quality
improvement or a permanent product-mode decision.

### Revision 10 phone update (2026-11-04)

The user then explicitly requested that the agent update the phone. The signed
release build passed and its signature verified with macOS trust-service access.
The r10 binary marker, compiled NKFGain resources and BSD notice were verified in
the bundle. Installation over `com.romansmirnov.audioapp1` succeeded on the same
iPhone SE without uninstalling. The installed app location matched the installer
result; normal launch succeeded from that location with neural/output checks
disabled. Both existing project-cache files remained present. No test project,
new take, model-quality verdict or phone processing-speed measurement was created.
The user can now choose NKF or NKF → Vocals in the r10 menu and record immediately.

### Initial revision-10 listening feedback (2026-11-04)

User reports **NKF is bad**, while **NKF → Vocals is pretty decent**. No more
specific failure symptom or controlled relative ranking was supplied; do not
infer solved same-singer isolation, movement robustness or superiority to the
earlier FILTER → Vocals candidate. The MDX stage is unchanged across combined
paths. The feedback supports keeping NKF → Vocals as a candidate, but does not
alone establish how much NKF helps versus direct VOCALS on identical input.
No new recording, rebuild or deployment was needed to explain this distinction.

### Three-vocal feedback and practical/outdoor tests (2026-11-04)

User reports no noticeable earlier-sample vocals in newer takes after trying
three vocal samples with NKF → Vocals. VOCALS alone retains noticeable instruments
even in the first recording. They explicitly want to keep NKF → Vocals as a
candidate for the final solution despite not knowing exactly which mechanism
explains the improvement. This is subjective real-phone evidence, not a paired
same-capture ranking or a solved repeated-overdub/movement claim.

Next practical checks: normal handheld movement at usual volume, musical onsets/
held notes/vibrato/quiet tails, then at least five overdubs with new-sample solo
audition. The user also asks about ambience removal outdoors. Treat street noise
as a separate target from known-speaker echo: traffic, wind/handling and nearby
voices need their own comparisons. No model here has validated outdoor performance.
Use common captures rather than requiring repeated identical performances. Keep
future earphone playback/ambience cleanup distinct from the current speaker path.
Do not require model-stage attribution or reconstruction of the disputed quiet
take as a condition for these practical trials. No code/build/install changed.

### Scope decision: keep NKF → Vocals; defer street noise (2026-11-04)

The user explicitly separates street/environmental noise removal from the current
speaker-bleed work. Created a [deferred issue](street_noise_removal.md) for it and
removed outdoor tests from the active speaker plan. NKF → Vocals remains the
working candidate. Recommendation: hold broad model exploration while validating
normal handheld use, sustained notes/tails, at least five successive vocal takes,
normal/louder and sparse/dense backing, and basic save/transport usability.
Only reopen model experiments for a specific failure exposed by those tests.
This is a candidate-selection decision, not a claim of production readiness.
No source processing, defaults, app build or phone installation changed.

### Focused build and UI handoff (2026-11-05, revision 11)

At the user's request, retain every experimental implementation, model ID,
download pin and cached weight, but bundle/expose only DTLN 512 (2) and
NKF → Vocals (9). Model preparation defaults to the focused profile. Preparing
with `--profile all` and rebuilding restores all experiments; `--profile focused`
returns to the two-option app. The Xcode resource phase replaces only the built
app's model directory, removing stale weights without pruning the source cache.
Native availability and the Flutter menu read the bundled profile. All processing
algorithms and the DTLN startup default are unchanged.

The signed release app is 313,664,802 bytes; selected model resources are
75,207,953 bytes (previous app 334,025,136 bytes). Four compiled resources are
present: two DTLN parts, NKF gain and MDX VOCALS. Older LocalVQE weights/frontend
are absent from the app and retained in the source store. Required attribution
for retained compiled code remains included. Four packaging/restoration tests,
Flutter analysis, four transport tests, iOS release build and strict signature
verification pass. Installed r11 over the existing iPhone app and launched with
diagnostics disabled; existing project files remain present.

The user will listen later and requests UI work now. Normal handheld use, musical
tails, five overdubs and save/reopen checks remain deferred; they are not a gate
for UI work. No new model search or outdoor-noise work is needed. The user will describe UI changes separately; no UI or transport changes have
been made in this handoff. Keep the full experiment profile available for future
comparisons.

# Separate issue: street and environmental noise removal

Status: **Deferred** by user direction, 2026-11-04. Current work prioritizes
[speaker bleed](microphone_recording_status.md). This issue is not a prerequisite
for selecting or validating the built-in-speaker cancellation candidate.

## Goal

Reduce unreferenced ambience such as traffic, wind/handling noise and room noise
while preserving speech, singing, humming, onsets, vibrato and quiet note tails.
Nearby voices are a distinct challenge; do not promise target-speaker isolation
from a generic voice/music separator.

## Scope and constraints

- Assess environmental noise separately from the app's known speaker playback.
  An echo canceller's playback reference does not describe street noise.
- Wired input/output selection was implemented November 15; physical headphone
  validation remains pending. Bluetooth remains unsupported. Routing does not
  silently change the user's processing choice. No processing is the headphone
  listening baseline; speaker-echo models are not validated ambient denoisers.
- The bundled NKF is a linear echo canceller; DTLN-AEC can also reduce noise but
  differs from DTLN's dedicated speech-denoising model. MDX Vocals separates music
  components and cannot reliably distinguish a nearby voice from the user's.
  A dedicated denoiser needs singing, hum, vibrato and quiet-tail comparisons.
  Sources: [NKF authors](https://github.com/fjiang9/NKF-AEC),
  [DTLN-AEC authors](https://github.com/breizhn/DTLN-aec),
  [DTLN denoising](https://github.com/breizhn/DTLN).
- Keep processing local and ordinary recording simple. Static calibration is not
  the proposed outdoor workflow. Normal handheld use is required.
- No model, UI option or implementation is selected for this issue yet. Existing
  Enhanced/DTLN/VOCALS variants may be comparison baselines, not validated outdoor
  solutions. Preserve musical voice rather than optimizing only speech scores.

## Tests when resumed

Use identical captured input for candidate comparisons. Begin with playback
muted to measure environment cleanup separately; later combine with speaker bleed
if relevant. Include ambient-only intervals and actual speech/singing. Test
traffic, wind/handling and nearby voices separately, with matched listening levels
and retained unscaled results. Evaluate audible noise reduction, voice/tail damage,
processing delay, memory and route recovery. No outdoor-quality claim exists yet.

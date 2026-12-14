# Section navigation stability review

Updated 2026-11-13. Scope: pure playback, automatic Song handoffs, manual section
selection in Song/Loop, and interleaved Stop/Start. Capture processing is separate.
Read [native ownership](../native_state_sync_pattern.md) before changing this path.

## Open findings — deferred by user (November 13)

The user explicitly deferred these findings for later work. No implementation
fixes were made during the critical review. Keep the confirmed correctness bug,
test weakness and unmeasured performance risk distinct. Passing results below
describe the existing test coverage; they do not resolve these findings.

### NAV-1 — High: pending seek can silence playback after structural restore

**Status:** confirmed in a device-free production render reproduction; unfixed.
Shared native code affects both platforms; device incidence has not been measured.

Reproduction ordering:

1. Play an arrangement with two sections and loaded samples.
2. Select section 2, leaving its seek pending before the next audio callback.
3. Commit a prepared structural restore containing only section 1, using the
   production pattern preparation/validation, table apply, pattern commit and
   playback apply functions used by undo.
4. Render and poll playback.

The restored section is 1, but output is silent, the wrapper still reports a
pending seek, and source-frame reads return -2. The same restore without the
pending seek plays normally. The review's 9,600-frame comparison produced audio
energy 3.43761 without the pending seek and 0 with it. No data loss was observed;
another transport command can recover playback.

Cause: `sunvox_wrapper_seek_section` records `g_seek_pending_pattern` separately
from the engine's pending position/pattern/play fields. Structural commit in
`sunvox_wrapper_commit_project_patterns` can select a different destination via
`sv_set_position_and_trigger` or `sv_set_position` without updating the wrapper's
pending target. `hypnopitch_cell_should_trigger` rejects the restored pattern
because it differs from that stale target, so acknowledgement never clears it.
The playback poller also defers while that wrapper flag remains pending.

**Follow-up:** define one consistent cancellation/replacement contract across
navigation and restore under existing native ownership and render exclusion.
Cover target removal, retained/resized/reordered targets, restore before the
first callback, stopped restore, and pending Stop/Start. Verify both audio and
pending-state completion without an extra corrective seek. Preserve normal undo
voice continuity, effect tails and the first-row trigger contract.

The temporary reproduction source is `/private/tmp/hp-section-critical-review.cpp`
(binary at the same path without `.cpp`). It reuses the real fixture and host
archive; it does not exercise the Flutter undo UI/history manager. Temporary
artifacts may disappear: the ordering and expected result above are the durable
reproduction specification. A permanent regression remains to be added.

Likelihood in ordinary use is unknown: the failure requires restore to overlap
the pending-seek interval. Immediate section selection followed by structural
undo is a plausible trigger. No numerical frequency estimate is supported.

### NAV-2 — Medium: concurrent stress test can hide a handoff failure

**Status:** confirmed test-design gap; no separate runtime bug demonstrated.

In `random_bursts` in `section_navigation_stress_test.cpp`, the concurrent case
pauses rendering after the random burst and calls `switch_to_section(target)`
again before comparing audio. This can repair an earlier bad handoff. Reference
audio is also generated through the same navigation implementation, so a
consistent error shared by reference and actual output can evade comparison.
The test still exercises real concurrency and sanitizer checks; its final audio
comparison does not prove every original concurrent handoff succeeded.

**Follow-up:** check the final original request without reissuing it. Coordinate
observation with callback progress/source position, and use independently known
target identity, offsets and expected audio where practical. Add NAV-1's restore
interleavings. A large request count alone is not evidence for uncovered ordering.

### NAV-3 — Medium investigation priority: render-lock duration on weak devices

**Status:** unmeasured performance risk, not a confirmed dropout bug.

Every manual selection performs configuration while rendering is excluded.
Loop seeks scan section mic anchors and reconfigure loaded mic slots; section
effects are reapplied too. Pending render requests coalesce, but that does not
coalesce all control-side work already performed for each tap. The existing
capacity fixture uses two loaded slots and does not establish worst-case timing
with all 100 user slots or weak Android hardware.

**Follow-up:** measure seek lock duration and callback deadline misses under rapid
switching on Redmi, including many loaded mic slots, large sections and active
effects. Optimize demonstrated costs first, for example preparing target ranges
outside render exclusion or skipping unchanged configuration, while retaining
one coherent commit. Do not add workers or a transport rewrite solely on this
unmeasured risk. Actual dropout frequency and worst-case lock duration are unknown.

## Findings and changes

The missing first repeat was reproducible with both WAVs already loaded. It was
a transport/voice-lifetime problem; slower hardware is not required to cause it.
At an automatic Song handoff, the old mic voice's retirement flag survived the
replacement anchor and stopped its new voice. The accepted anchor now clears
that flag. The first-repeat trigger gate remains necessary and is retained.

Manual switching exposed several additional problems:

| Finding | Current behavior |
| --- | --- |
| Plain position changes skip the destination's first-row events during active playback. | A running seek schedules that row on the next render. |
| Live NOTE_OFF IDs do not identify pattern-owned voices. The region helper could also flood the bounded event ring. | The existing render observer retires the original pattern voices before the target row, including ordinary samples and mic takes. |
| Loop switching stopped/restarted transport and created asynchronous fade workers for each tap. | All three navigation exports share one native implementation, resolve current native mode/playing state, and select the target without restarting hardware or creating fades. |
| An old queued PLAY could overwrite a newer target before the first callback. | One fixed engine request retains the latest target/pattern and desired running state; the renderer accepts it after older queued commands. Intermediate unrendered requests coalesce. |
| Mixer updates queued old section settings and could overflow the live-event ring. | Mixer setters apply controls directly under render exclusion, using the existing module handler with the same scaling/clamping. |
| Display-history cursor polling could revert the newly selected section and its effects. | The poller reads the exact render cursor and repeat under one render exclusion. It waits for pending first-row acknowledgement before publishing another position. |
| An old fade could pass its generation check, wait behind Start, then change gain or stop the newer playback. | Generation check and gain/Stop application share native ownership with Start. |
| The legacy SunVox Stop waits by reading a playing flag concurrently written by rendering. | Normal transport Stop uses a coalesced nonblocking request, consumed by rendering; no busy wait or live-event backlog. A later running seek replaces Stop; stopped selection retains Stop. |

## Ownership and timing contract

Manual navigation takes the existing recursive native control mutex, then one
recursive SunVox slot lock. Voice-retirement state, target pattern/sequence,
mic range, repeat reset, layer effects and accepted native playback state change
within that render exclusion. Loaded samples and prepared patterns are reused.
Loop mic ranges use one bounded section scan rather than a section scan per slot.

The audio callback takes no blocking native control ownership. It consumes the
fixed engine request after queued transport events, retires old pattern voices
using their original event IDs, and evaluates the target's first row. Source
cursor reads return the existing busy result (-2) while that row is pending.
The existing voice smoothing/anticlick remains; shared delay/reverb buffers are
not cleaned during a section seek.

Automatic Song mic continuity and mixer changes use the render clock. The
section's layer volume, EQ, drive, reverb send and delay controls take effect
on the destination's first frame, including when it falls inside a callback
buffer. The poller publishes the current position and repeat to the UI.
Rendering retains the existing effect history. If a section changes the delay
division, the new read position can reshape an existing echo.

No project schema, Dart FFI state prefix, additional renderer or global command
framework is introduced. The vendored engine has internal runtime fields and
additional host APIs; every distributed engine binary must be rebuilt. See
[vendor modification record](../../native/sunvox_lib/MODIFICATIONS.md).

## Verification

The tests link the real production wrapper, transport, table/bank and SunVox
engine. Only hardware/capture/undo integration hooks and decoder duration lookup
are stubbed; WAV loading and rendered audio are real. The host build enables the
production mobile boundary hooks in a temporary callback source.

```sh
python3 app/tool_tests/run_mic_song_playback_test.py
python3 app/tool_tests/run_mic_song_playback_test.py --test section_navigation_stress_test
python3 app/tool_tests/run_mic_song_playback_test.py --test section_navigation_stress_test --case song-mixer
python3 app/tool_tests/run_mic_song_playback_test.py --test section_navigation_stress_test --sanitize address
python3 app/tool_tests/run_mic_song_playback_test.py --test section_navigation_stress_test --sanitize thread
```

The mic regression covers separate/shared takes, source discontinuities,
missing/changed repeats, ordinary samples, stopped selection, and concurrent
forward/back seeks at 64/257/480/1024-frame callbacks. Removing the original fixes
reproduces first-repeat silence and old-voice overlap.

The navigation stress suite checks over 16,000 section selections plus 1,000
unrendered Stop/Start bursts. Random cases compare 1,000 accepted destinations
with isolated target audio after smoothing; callbacks range from 64 to 2,048
frames. Coverage includes both modes and all navigation exports, invalid indices,
empty destinations, mixed ordinary/mic cells, varying section lengths, concurrent
rendering, and the 64-section/2,048-row/20-column capacity with real layer clones.
Mixer tests include the production layer/master graph, immediate/queued control
equivalence, retained delay/reverb tails, and released one-shot retirement.
Transport cases cover pending PLAY, Song end, stopped selection, cancelled fades
and rapid Stop/Start. Test fixture teardown cancels fade workers under native
ownership before closing the engine, matching production resource ownership.

Both the complete navigation suite and mic regression pass normally. The complete
navigation suite also passes with AddressSanitizer and ThreadSanitizer, with no
reported errors; the mic regression passes with AddressSanitizer. The separate
native publication/restore/live-voice, render-lock and bus audio regressions pass;
playback restore and foreground recovery also pass. The legacy Stop race was
reproduced before switching the app to `sv_stop_async`.

Clean engine rebuilds completed for Android arm64-v8a/x86_64 and iOS arm64 device.
The signed Android prod release build and unsigned iOS release compilation pass.
The Android APK contains the new engine exports and has the same certificate as
the preceding installed APK. Logs and the preceding installed
APK are under `/private/tmp/hp-section-stability-*`; host logs are under
`/private/tmp/hp-song-playback-review/` and `/private/tmp/hp-section-stress-*`.

Android deployment: after the first attempt was rejected by the phone's install
approval, the user approved a retry. `adb install -r` succeeded on Redmi Note 8
(`ec23c4f7`), with update time **2026-11-12 14:39:00**. The app launched and stayed
resumed. The installed APK's SHA-256 exactly matches the tested release:
`e6c47ecf4201680019314e23790e5f94b309115247a26aeb3cf63ba15e6b7a47`.
Package metadata retains the original 2026-11-06 19:22:58 install and
`/data/user/0/com.hypnopitch.app` data directory.
The previous APK is saved as `/private/tmp/hp-section-stability-android-before.apk`;
the tested update is `app/build/app/outputs/flutter-apk/app-prod-release.apk`.
No uninstall or storage clearing was performed. Private Android audio files
cannot be checksum-read through release ADB `run-as`.

iPhone follow-up (2026-11-12): the latest source was rebuilt with signing,
signature-verified, installed in place on iPhone 14 and launched. The latest app
remained running after verification. All 438 Documents files remain, with all
398 audio files and the project index/latest states checksum-identical. Twelve
checkpoint JSON changes are only container-prefix rebasing of `audio_file_path`;
their relative audio paths and all other fields are unchanged. All 124 saved
audio references resolve. Evidence: `/private/tmp/hp-latest-iphone-install.OK18KV/`.
The original reported manual-launch failure was not established by this update.

## Remaining device validation

Host render correctness does not establish audio deadlines on a weak Android
phone. The capacity fixture uses two loaded sample slots across five layers;
it is not a worst-case measurement of all 100 loaded slots or model processing.
Device listening should repeat the reported section-2 first-repeat case, random
manual switching in both modes, Stop/Start interleaving, and effect-tail checks.
Long device soak and callback timing measurements remain pending.

MIC-1 (worker sample-pitch ownership) and MIC-2 (Android cancelled output cleanup)
remain explicitly deferred. This review does not certify unrelated legacy state
readers, structural edits/mode toggles or the whole application. Legacy Stop
remains in engine teardown and timeline/resource rebuild paths; this change
replaces normal transport Stop and removes Stop/Start from manual navigation.

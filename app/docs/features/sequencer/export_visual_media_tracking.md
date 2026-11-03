# Export visual media tracking

This document describes how the app records which **visual** was used when a user shares a take or library recording **as a video** (iOS and Android). The only supported visual is a **generated sound-wave MP4** at the fixed **default aspect ratio** (`kDefaultExportWaveAspectRatio`, 4:5). Metadata is **persisted**, shown in the UI, and **cleaned up** when unreferenced.

## Purpose

- After a successful **Share → Video** flow, the app stores metadata about the **silent sound-wave video** used as the visual track so it can show a small **thumbnail control** in:
  - the **Takes** dialog (to the left of the SHARE action), and
  - the **Library** recordings list (where the music-note icon is when no visual is tracked).
- The stored path stays valid because the implementation keeps an **app-owned copy** under the app documents directory (`export_visuals/`).

## Data model: `ExportVisualMetadata`

Defined in `app/lib/models/export_visual_metadata.dart`.

| Field            | Meaning |
|------------------|--------|
| `path`           | Absolute path to the **app-managed** media file (see below). |
| `type`           | For sound-wave exports this is **`video`** (silent H.264 MP4). |
| `createdAt`      | When this metadata was written. |
| `isManagedCopy`  | `true` when the file at `path` is owned by the app and may be deleted when unreferenced. |
| `source`         | For the current product this is typically **`sound_wave`** (diagnostics). |

JSON keys on disk: `path`, `type`, `created_at`, `is_managed_copy`, optional `source`.

## Where it is stored

The same visual can be associated with two entities when a recording is linked to both a take and a library row:

1. **Checkpoint (take)** — `exportVisual` on `Checkpoint`; JSON `checkpoints/{patternId}/{checkpointId}.json`, key `export_visual`.
2. **Library item** — `exportVisual` on `LibraryItem`; `library.json`, per-item `export_visual`.

Sync rules when sharing from **Takes** or **Library** are unchanged: both checkpoint and linked library row are updated when applicable.

## App-managed copy: `export_visuals/`

`ExportVisualTrackingService` (`app/lib/services/export/export_visual_tracking_service.dart`):

1. **Creates a copy** after the silent wave MP4 is produced and **before** native mux export runs (same as before).
2. **Returns** `ExportVisualMetadata` with `isManagedCopy: true`.
3. **Deletes** the file when unreferenced (see [Reference counting and cleanup](#reference-counting-and-cleanup)).

The **shared MP4** (muxed take audio + visual) remains **temporary** (deleted after share); only the **silent wave** copy is kept for thumbnails / preview.

## User flow (high level)

```mermaid
flowchart TD
  wave[Render silent sound-wave MP4 batch default 4:5 aspect]
  copy[Copy to export_visuals/]
  export[Native mux: take audio + silent visual]
  share[Share sheet presents MP4]
  persist[Write export_visual to checkpoint and/or library.json]
  ui[Clapper reads app copy path]

  wave --> copy
  copy --> export
  export --> share
  share --> persist
  persist --> ui
```

1. User chooses **Video** (share) or **Attach visual** (takes). Aspect ratio is **fixed** in code (`kDefaultExportWaveAspectRatio`); there is no picker.
2. **[`tryPeekCachedPickedSource`](app/lib/services/export/sound_waveform_video_export_service.dart)** runs first (no overlay). On cache miss only, **[`runWithDeferredBlockingProgressDialog`](app/lib/utils/share_utils.dart)** (**Rendering video…**) wraps **[`buildSoundWavePickedSource`](app/lib/services/export/sound_waveform_video_export_service.dart)** (encode); peek, managed copy, and mux ([`exportVideo`](app/lib/services/export/video_export_service.dart)) run outside that dialog so cached-wave exports never flash **Rendering video…** while copying or muxing.
3. After successful share, persistence runs.

## UI

- **Takes** (`app/lib/widgets/pattern_recordings_overlay.dart`): if `checkpoint.exportVisual != null`, `ExportVisualClapperButton` left of SHARE. Tap = muxed preview (`export_visual_preview.dart`).
- **Library** (`app/lib/screens/library_screen.dart`): same clapper when `item.exportVisual != null`.

`ExportVisualClapperButton` (`app/lib/widgets/export_visual_thumb.dart`): `Icons.movie_creation`; hides if file missing.

## State API

Unchanged:

- `PatternsState.updateCheckpointExportVisual`
- `LibraryState.updateItemExportVisual`
- `LibraryState.updateExportVisualForSourceCheckpoint`

## Reference counting and cleanup

Unchanged (replace visual, delete take/pattern/item, failed share, etc.). See implementation table in git history if needed.

## Aspect ratio

Enum and pixel sizing: [`app/lib/models/export_wave_aspect.dart`](app/lib/models/export_wave_aspect.dart). **Production exports** use **`kDefaultExportWaveAspectRatio`** (4:5); other presets remain in the enum for internal/engine use only.

| Preset | width:height | Notes |
|--------|----------------|-------|
| 9:16 | Portrait | Long side **1080** px (even dimensions; tuned for export speed). |
| 1:1 | Square | Long side 1080 px. |
| 4:5 | Portrait | Long side 1080 px. |
| 16:9 | Landscape | Long side 1080 px. |

Sizing: longest edge = `SoundWaveformVideoExportService.exportMaxDimension` (1080), other edge from ratio, both **even** for encoders.

Sound-wave silent video uses **`exportFps` = 25**; timeline length still matches the take.

## Sound wave pipeline

Single **batch** path: [`buildSoundWavePickedSource`](app/lib/services/export/sound_waveform_video_export_service.dart) analyzes the whole take once (`getAudioPeakEnvelope` / `getAudioSpectrumBands`), then encodes every frame in order with **no wall‑clock pacing**. Spinner time depends on CPU/GPU, not audio duration.

**Disk cache:** [`SoundWaveExportRenderCache`](app/lib/services/export/sound_wave_export_render_cache.dart) stores silent wave MP4s under application support (`sound_wave_export_cache/`), keyed by **SHA-256 of the audio file** plus encode parameters ([`WaveEncodeParams`](app/lib/services/export/sound_wave_export_encode_params.dart), includes aspect/fps/dims/frame count / `kSoundWaveExportCacheFormatVersion`). Repeat exports for the same audio skip re-analysis and re-encode when the cache entry exists; concurrent exports for the same key share one encode. Oldest files are evicted when total cache size exceeds a fixed ceiling (~220 MB).

### Native RGBA channel

| Method | Role |
|--------|------|
| `startRgbaVideoEncode` | Args: `width`, `height`, `fps`, `outputPath`. Optional **`realtime`** (iOS `AVAssetWriter`); HypnoPitch sound-wave export does not pass it (defaults off). |
| `appendRgbaVideoFrameBytes` | Args: `sessionId`, `rgba` (byte array). |
| `appendRgbaVideoFrame` | Args: `sessionId`, `framePath` — fallback if bytes path fails. |
| `finishRgbaVideoEncode` / `cancelRgbaVideoEncode` | End or abort session. |

Android: `app/android/app/src/main/kotlin/com/hypnopitch/app/VideoExportChannelHandler.kt`  
iOS: `app/ios/Runner/VideoExportChannelHandler.swift`, `RgbaFrameVideoEncoder.swift`

### Audio analysis, smoothing, painting

Unchanged:

- Native: `getAudioPeakEnvelope`, `getAudioSpectrumBands` (`AudioPeakEnvelopeExtractor` on both platforms).
- Dart smoothing and `paintSoundWaveExportFrame` in `app/lib/services/export/sound_wave_export_painter.dart`.

**Frame count / duration:** `round(durationMs * exportFps / 1000)` with `exportFps` = 25; `targetDurationMs` for extractors = `(frameCount * 1000 / exportFps)`.

### UX

When the silent-wave **disk cache misses**, **[`runWithDeferredBlockingProgressDialog`](app/lib/utils/share_utils.dart)** ( **`Rendering video…`** ) wraps **encode only** ([`buildSoundWavePickedSource`](app/lib/services/export/sound_waveform_video_export_service.dart)); the overlay appears only after ~420 ms if encoding is still running. **Cache hits** skip that dialog entirely for wave resolution; managed copy and mux still run but are not labeled as rendering. Slow mux after a cache hit does not show this overlay (only real encode does).

## Native mux (`createVideoExport`)

[`VideoExportService.exportVideo`](app/lib/services/export/video_export_service.dart) muxes **take audio** + **silent sound-wave MP4** (`mediaType`: `video`). Photo/visual picker paths on disk remain in `VideoExportService` for possible reuse, but **export UI no longer offers** gallery / files / camera for this feature.

## Platform scope

- **Video export and tracking** — iOS and Android only (`VideoExportService.exportVideo`).

## Files (quick reference)

| Area | File |
|------|------|
| Aspect presets + default | `app/lib/models/export_wave_aspect.dart` (`kDefaultExportWaveAspectRatio`) |
| Metadata type | `app/lib/models/export_visual_metadata.dart` |
| Checkpoint / library models | `app/lib/models/checkpoint.dart`, `app/lib/models/library_item.dart` |
| Copy + unref delete | `app/lib/services/export/export_visual_tracking_service.dart` |
| State | `app/lib/state/patterns_state.dart`, `app/lib/state/library_state.dart` |
| Takes UI + share | `app/lib/widgets/pattern_recordings_overlay.dart` |
| Library UI + share | `app/lib/screens/library_screen.dart` |
| Thumbnail / preview | `app/lib/widgets/export_visual_thumb.dart`, `app/lib/widgets/export_visual_preview.dart` |
| Mux export | `app/lib/services/export/video_export_service.dart` |
| Sound wave | `app/lib/services/export/sound_waveform_video_export_service.dart`, `app/lib/services/export/sound_wave_export_painter.dart`, `sound_wave_export_encode_params.dart`, `sound_wave_export_render_cache.dart` |
| Android native | `app/android/app/src/main/kotlin/com/hypnopitch/app/VideoExportChannelHandler.kt`, `RgbaFrameVideoEncoder.kt` |
| iOS native | `app/ios/Runner/VideoExportChannelHandler.swift`, `RgbaFrameVideoEncoder.swift`, `AudioPeakEnvelopeExtractor.swift` |

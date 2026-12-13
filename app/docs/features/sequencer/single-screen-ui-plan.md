# Single-screen sequencer UI plan

## 1. Launch directly into the sequencer

- Add one presentation switch, `SIMPLE_SEQUENCER_UI`, with the new UI as the default. Setting it to `false` should restore the Projects launch screen, project history, Library, sequencer drawer, Takes, export settings, live recording button, and existing grid and section card styling. Both modes use the current sequencer, native audio engine, and project store.
- Reuse the existing project initialization and `PatternScreen` → `SequencerScreenV2` bootstrap when the sequencer becomes the home screen. Activate the persisted last-opened project before mounting the editor. For upgrades without that preference, use the most recently updated local project. Create one blank project on a fresh install. The working draft takes precedence over a saved snapshot. If a project has only a saved snapshot, pass that snapshot through the existing explicit restore path. A load failure must leave the stored work recoverable and avoid creating a replacement draft over it.
- Use one autosaved workspace. The **Reset** action starts fresh within that workspace. Keep existing projects, drafts, takes, and library data locally so they are available in the old UI. The sequencer’s sample picker, including its local sample access, stays available inside the editor.
- Keep sequencer controls in the editor’s existing panels and overlays. Make system Back dismiss the active overlay or follow the platform’s root-screen behavior. Update the simplified tutorial so it cannot wait for Projects, the drawer, Takes, or the hidden recording control. Keep the old tutorial flow under the same switch.

## 2. Add a compact Share and Reset menu

- Fill the full face of the unnamed top-left rail button with muted red. Tapping it opens a centered dialog with a dark scrim and two text buttons in one row. **Share** is the filled primary button on the left and **Reset** is the quieter button on the right. A tap outside or system Back closes the dialog.
- Tapping **Share** closes the dialog and opens **Rendering audio…** with progress and Cancel, followed by **Preparing MP3…** and the native share sheet. The system sheet opens as soon as the file is ready and anchors to the top-left button on iPad. A cancellation or failure returns to the sequencer with retry available.
- Reuse the in-progress offline renderer and MP3 encoder in `sequencer_screen_v2.dart`, `offline_render_bindings.dart`, and the native renderer. Render the entire arrangement from section one using its configured `LOOPS`, including when the editor is in Loop mode. Render from the current in-memory edit state. Apply the section fades during rendering and pass zero for the legacy whole-file fade arguments in the new flow.
- If ordinary playback is running, stop it and wait for the native audio handoff automatically. Respect the existing guards for active microphone capture, edits that are committing, and concurrent renders. Keep the controller’s busy state through the share-sheet handoff so repeated taps cannot open multiple sheets.
- Share the finished temporary file as `audio/mpeg` with a track-based filename. Remove render scratch files promptly and keep the shared MP3 available long enough for the receiving app to read it. Skip the take checkpoint and Takes overlay in the Share flow. Legacy Render continues to use its existing options and save a take.
- Reuse the cached MP3 when the arrangement, repeat counts, effects and referenced samples match. Playback position and the editor's current Loop or Song mode do not affect the cache key.
- Tapping **Reset** closes the action dialog and shows a short confirmation. The title is **Reset track?** and the message is **This clears the track and restores default settings.** Offer **Cancel** and **Reset**. Apply the reset only after confirmation.
- Reuse the new-project initialization so a confirmed reset results in one empty 16-step section, 120 BPM, Loop mode, four Song repeats, zero fades, empty sample slots, and default mixer settings. Keep the project ID, title, saved takes, and source sample files.
- Stop ordinary playback and serialize Reset with the existing autosave queue and native audio operations. Capture the complete pre-reset snapshot and retain its referenced assets for an **Undo** action in the **Track reset** message. Save the reset state under the current project ID so a relaunch opens the blank workspace. If Reset fails, recover the previous draft and show a retry message.
- Remove the live mix Record button and its space from the floating playback bar. Preserve the live recording code and the sequencer’s separate microphone sample capture. Keep the section-chain and transport positions stable as the remaining controls fill the bar.

## 3. Add section fades to playback and export

| Control | Behavior |
| --- | --- |
| `LOOPS` | Existing section repeat count in Song playback and offline export. |
| `FADE IN` | Duration of the selected section’s rise from silence. Defaults to `0 ms`. |
| `FADE OUT` | Duration of the selected section’s fall to silence. Defaults to `0 ms`. |
| `VOL` | Whole-section output level from `0%` to `100%`. Defaults to `100%` for existing projects. |

- In Loop mode the rail counter cycles through the current section's `LOOPS` setting. With two repeats it shows `1/2`, `2/2`, then `1/2` while playback continues.

- Place `LOOPS`, `FADE IN`, and `FADE OUT` in the section settings header. Tapping a fade replaces the loop controls with the same horizontal wheel used by `KEY`. Offer 0, 10–100 in increments of 10, 250, and 500 ms, followed by 1–10 seconds. Use the existing smooth fade shape. The panel edits the section visible in the grid. Audio follows the section and repeat the engine is actually playing.
- Each fade applies once across the section’s full run of repeats in Song playback and MP3 render. In Loop playback, fade-in is confined to the first pass and fade-out to the last pass of each displayed cycle. When both fades share one pass, shorten them proportionally if their combined duration exceeds the pass. Preserve the requested values so a later tempo or length change can use the full durations again.
- Section tiles plot the configured output level and fades over one full cycle at the current BPM. Copying a selected section turns the gaps in the strip into insertion targets. Tapping Copy again cancels placement, and the regular Paste button still replaces the selected section.
- Store the two values with native section metadata and expose them through table bindings. Include them in the existing snapshot section records, with missing values interpreted as zero. Wire the same state through autosave, Undo/Redo, duplicate, insert/paste, reorder, delete, and prepared native restore, including sections with mic Sub-tracks. New empty sections start with both values at zero.
- Prototype the envelope against SunVox’s frame-offset section and repeat boundaries. Apply one gain calculation after the sequenced mix’s master effects, before it joins the dry preview path. This gives normal playback, iOS mic-owned output, and offline render the same gain, while keeping sample auditions independent. Feed mic echo cancellation the actual faded speaker signal. Preserve master volume and the playback-stop ramp as independent controls. Handle seeks, tempo changes, repeat changes, and project switches without carrying a stale envelope or creating clicks. Preserve natural end tails when no final fade-out is set and hold a completed final fade-out through post-roll so the tail does not return from silence. If the prototype needs a fork change, document the render-thread contract in `MODIFICATIONS.md` and rebuild the platform libraries.

## 4. Update the section cards and command cells

- In the panel opened by the bottom-left chain icon, draw a subtle light-gray fill under the fade curve inside each section square. Use the same timing and shape as the playback envelope. Derive the preview from section length, tempo and play mode so it updates with edits. Keep the section number readable above the fill. A square with both fades at zero uses its normal surface.
- Replace the section card’s selection outline with a brighter surface. Keep the playing section distinguishable through its section number and retain the existing tap, insert and clipboard actions.
- Render `OFF` and `FADE` on the normal grid surface with no dedicated gray fill. Cover the main grid, drag feedback, and the command labels drawn over mic lanes. Keep the labels legible on compact columns and retain the command semantics, selection feedback, native tags, and audio behavior.

## Verification before release

- Launch both UI modes on a clean install and on a copy of existing project data. Verify draft restore, upgrades with saved snapshots, the absence of legacy routes in the simplified flow, and restored access to older projects when the switch is flipped.
- On iOS and Android, verify the red button matches the size of its neighbors. Open and dismiss the centered dialog and verify the scrim and left-to-right action order. Share an MP3 from a multi-section track. Verify arrangement order and duration, progress, cancellation, retry, repeat taps, sharing while playing, and return from the system share sheet. Check the iPad share anchor and that mic sample capture still works.
- Open the Reset confirmation in a project with multiple sections, mixer edits, and recorded samples. Verify that Cancel and system Back dismiss the warning without clearing the track. Confirm Reset and verify the blank defaults, relaunch persistence, and restoration through Undo. Exercise Reset with an autosave pending and confirm that the existing takes and source sample files stay available.
- Compare fade timing in live playback and rendered PCM before MP3 encoding. Cover single and repeated sections, Loop mode wraps, short sections, tempo changes, section transitions, final tails, both fades off, and reopening a saved track. Exercise section edits and Undo/Redo so the curve and its audio stay with the same section.
- Check card selection and the two command labels on the smallest supported layout. Exercise the old drawer, export settings, Takes, and live recording with the same build switch disabled.

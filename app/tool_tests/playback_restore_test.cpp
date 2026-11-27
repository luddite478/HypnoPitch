// Device-free production playback restoration. On macOS compile as C++ with
// -Wl,-dead_strip -Wl,-undefined,dynamic_lookup. Unused device entry points may
// remain unresolved; every wrapper called by this test is implemented below.
#include "../native/playback.h"
#include "../native/sunvox_wrapper.h"
#include "../native/table.h"
#include "../native/sample_bank.h"
#include "../native/undo_redo.h"
#include "../native/native_state_guard.h"
#include "../native/miniaudio/miniaudio.h"
#include <atomic>
#include <cstring>
#include <cstdio>
#include <cstdlib>
#include <cmath>
#include <pthread.h>
#include <unistd.h>
#undef __APPLE__
#include "../native/playback_sunvox.mm"
#include <cassert>

static int bpm_updates = 0, region_updates = 0;
static int device_starts = 0;
static ma_result device_start_result = MA_SUCCESS;
extern "C" {
ma_result ma_device_start(ma_device*) {
    ++device_starts;
    return device_start_result;
}
void sunvox_wrapper_set_bpm(int) { ++bpm_updates; }
void sunvox_wrapper_set_region(int, int) { ++region_updates; }
void sunvox_wrapper_set_master_drive(float, float) {}
void sunvox_wrapper_apply_section_layer_drive(int) {}
void sunvox_wrapper_apply_section_layer_reverb(int) {}
void sunvox_wrapper_apply_section_layer_eq(int) {}
void sunvox_wrapper_apply_section_layer_volume(int) {}
void sunvox_wrapper_set_master_delay(DelaySettings) {}
void sunvox_wrapper_apply_section_layer_delay(int) {}
}

int main() {
    g_playback_state.bpm = 120;
    g_sequencer_playing = 1;
    g_current_step = 7;
    g_playback_state.current_section = 2;
    g_playback_state.current_section_loop = 3;
    PlaybackState snapshot{};
    snapshot.bpm = 120;
    snapshot.region_start = 0;
    snapshot.region_end = 16;
    snapshot.current_section = 0;
    playback_apply_state(&snapshot);
    assert(region_updates == 0 && bpm_updates == 0);
    assert(playback_get_mic_state().is_playing == 1);
    assert(playback_get_mic_state().current_step == 7);
    assert(playback_get_mic_state().current_section == 2);
    assert(g_playback_state.current_section_loop == 3);
    snapshot.bpm = 90;
    snapshot.region_start = 16;
    snapshot.region_end = 32;
    playback_apply_state(&snapshot);
    assert(region_updates == 0 && bpm_updates == 1);
    assert(playback_get_mic_state().bpm == 90);
    assert(g_playback_state.region_start == 16 && g_playback_state.region_end == 32);
    snapshot.song_mode = 1;
    playback_apply_prepared_state(&snapshot, 1, 18, 2);
    assert(playback_get_mic_state().current_section == 1);
    assert(playback_get_mic_state().current_step == 18);
    assert(g_playback_state.current_section_loop == 2);
    assert(region_updates == 0);
    // Foreground recovery restarts output independently of transport: it must
    // not rewind, start a stopped song, or discard its repeat/section state.
    const auto before_resume = playback_get_mic_state();
    assert(playback_resume_audio_device() == -1 && device_starts == 0);
    g_initialized = 1;
    g_audio_device_initialized = 1;
    assert(playback_resume_audio_device() == 0 && device_starts == 1);
    assert(playback_get_mic_state().current_step == before_resume.current_step);
    assert(playback_get_mic_state().current_section == before_resume.current_section);
    assert(g_playback_state.current_section_loop == 2);
    device_start_result = MA_ERROR;
    assert(playback_resume_audio_device() == -1 && device_starts == 2);
    assert(playback_get_mic_state().is_playing == before_resume.is_playing);
    puts("Playback restore: no global note-off, no redundant BPM command, transport retained");
}

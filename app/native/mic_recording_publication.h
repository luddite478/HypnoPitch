#pragma once
#include "table.h"
#include "sample_bank.h"
#include <atomic>
#include <vector>

// Worker-owned until phase 6; immutable while audio may read it. Vectors are
// allocated/reused on the worker and released only after callback acknowledgement.
struct MicPatternEvent {
    uint8_t note, velocity;
    uint16_t module, controller, value;
};
struct MicPreparedCell {
    int row;
    Cell value;
};
struct MicSampleDependency {
    int slot;
    Sample sample;
};
struct MicPreparedPublication {
    int section = -1, start = 0, rows = 0, cols = 0;
    int column = -1, destination = -1, slot = -1, pattern = -1;
    uint32_t engine_generation = 0;
    Sample sample{};
    std::vector<Cell> original, replacement;
    std::vector<MicPreparedCell> edits;
    std::vector<MicPatternEvent> events;
    std::vector<MicSampleDependency> dependencies;
};

bool mic_prepare_publication(MicPreparedPublication& prepared, int slot,
    int step, int column, const char* path, const char* id, const Cell& target,
    const Cell* original_column, const bool* erase, int original_rows, bool play_once);
bool mic_prepare_subtrack_anchor(MicPreparedPublication& prepared,
    int start_frame, int pass_count, int section_frames);
// 0 = contention/batch in progress: defer; -1 = conflict; 1 = complete.
int mic_commit_publication(const MicPreparedPublication& prepared,
    const std::atomic<uint32_t>& generation, uint32_t expected_generation);
// Validate every affected Song section before mutating any of them. All entries
// share one prepared sample slot and one continuous playback WAV.
int mic_commit_song_publication(const std::vector<MicPreparedPublication>& prepared,
    const std::atomic<uint32_t>& generation, uint32_t expected_generation);

// Wrapper helpers: preparation is off audio, validation requires the already
// acquired render guard. The returned pattern buffer stays valid under it.
bool sunvox_wrapper_prepare_mic_pattern(MicPreparedPublication& prepared);
void* sunvox_wrapper_validate_mic_pattern(const MicPreparedPublication& prepared);
void sunvox_wrapper_finish_mic_preview(const MicPreparedPublication& prepared);

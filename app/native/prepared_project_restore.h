#pragma once
#include "mic_recording_publication.h"
#include "playback.h"
#include "prepared_sample_restore.h"

// Transient events prepared by the undo command while native_state_mutex is
// held. No canonical state changes until every pattern has been validated.
struct PreparedProjectPatterns {
    std::vector<MicPreparedPublication> sections;
    bool layout_changed = false;
    bool identity_changed = false;
    bool transport_changed = false;
    bool committed = false;
    uint32_t engine_generation = 0;
    int previous_count = 0;
    int restored_section = -1, restored_step = -1, restored_repeat = 0;
    int previous_patterns[MAX_SECTIONS]{};
    uint64_t previous_ids[MAX_SECTIONS]{}, target_ids[MAX_SECTIONS]{};
    std::vector<int> created, retired;
    const PlaybackState* playback = nullptr;
    const PreparedSampleRestore* samples = nullptr;
    PreparedProjectPatterns() = default;
    ~PreparedProjectPatterns();
    void release_resources();
    PreparedProjectPatterns(const PreparedProjectPatterns&) = delete;
    PreparedProjectPatterns& operator=(const PreparedProjectPatterns&) = delete;
};
bool sunvox_wrapper_prepare_project_patterns(const TableState& table,
    const SampleBankState& bank, PreparedProjectPatterns& prepared);
// Caller owns native state and render exclusion. Validate all before copying.
bool sunvox_wrapper_validate_project_patterns(const PreparedProjectPatterns& prepared);
void sunvox_wrapper_commit_project_patterns(PreparedProjectPatterns& prepared);

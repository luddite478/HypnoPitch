#pragma once
#include "sample_bank.h"

// Physical sampler/decoder resources may be staged in a logically empty slot.
// This permutation is private preparation data, not a second logical bank.
struct PreparedSampleRestore {
    int source[MAX_SAMPLE_SLOTS];
    PreparedSampleRestore() {
        for (int slot = 0; slot < MAX_SAMPLE_SLOTS; ++slot) source[slot] = slot;
    }
};
// Command/worker owns native state throughout preparation and commit. A failed
// preparation may refresh unused cache resources, never live bank/table values.
bool sample_bank_prepare_restore(const SampleBankState& target, PreparedSampleRestore& prepared);
void sample_bank_commit_restore(const SampleBankState& target, const PreparedSampleRestore& prepared);

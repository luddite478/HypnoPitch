#include "../native/mic_recording_overwrite.h"
#include "../native/table.h"
#include <cassert>
#include <cstdio>

int main() {
    MicOverwriteCoverage<32> coverage;
    coverage.touch(12); coverage.touch(13); coverage.touch(14); coverage.touch(15);
    coverage.touch(0); coverage.touch(1);
    assert(coverage.overlaps(13, 0, 16, 1, true));
    assert(coverage.overlaps(0, 0, 16, 1, true));
    assert(!coverage.overlaps(6, 0, 16, 1, true));
    assert(!coverage.overlaps(16, 16, 16, 16, true)); // Other section untouched.
    assert(coverage.overlaps(6, 0, 16, 8, true)); // Old take tail reaches REC.
    assert(coverage.overlaps(10, 0, 16, 16, true)); // Full loop at a different anchor.
    assert(!coverage.overlaps(4, 0, 16, 4, true));
    coverage.reset(); coverage.touch(0);
    assert(coverage.overlaps(14, 0, 16, 4, true)); // Tail from previous loop.
    assert(!coverage.overlaps(14, 0, 16, 4, false)); // Song has no implicit wrap.
    coverage.touch(-1); coverage.touch(32);
    assert(!coverage.contains(-1) && !coverage.contains(32));

    Cell grid[16][2]{};
    Cell original[16]{};
    bool erase[16]{};
    for (int row = 0; row < 16; ++row) {
        grid[row][0].sample_slot = -1;
        grid[row][1].sample_slot = 7; // Same shared sample, another column.
    }
    grid[4][0].sample_slot = 7;
    grid[12][0].sample_slot = 8;
    grid[14][0].sample_slot = 9;
    for (int row = 0; row < 16; ++row) original[row] = grid[row][0];
    erase[12] = erase[14] = true;
    int transactions = 0, clears = 0;
    auto commit = [&] {
        return mic_apply_column_overwrite(original, erase, 16, 12,
            [&](int row) { return &grid[row][0]; },
            [&] { ++transactions; },
            [&](int row) { grid[row][0].sample_slot = -1; ++clears; },
            [&] { grid[12][0].sample_slot = 10; },
            [&] { --transactions; });
    };
    grid[14][0].settings.pan = .75f; // Concurrent edit: refuse the entire commit.
    assert(!commit());
    assert(clears == 0 && transactions == 0 && grid[12][0].sample_slot == 8);
    grid[14][0] = original[14];
    assert(commit());
    assert(clears == 1 && transactions == 0);
    assert(grid[12][0].sample_slot == 10 && grid[14][0].sample_slot == -1);
    assert(grid[4][0].sample_slot == 7);
    for (int row = 0; row < 16; ++row) assert(grid[row][1].sample_slot == 7);
    puts("Mic replacement: circular coverage, overlapping tails, other columns and all-or-nothing publication passed");
}

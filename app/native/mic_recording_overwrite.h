#pragma once
#include <array>
#include <algorithm>
#include <cmath>
#include <cstring>

// One render-thread writer; the cleanup worker reads only after capture ends.
// A cell is covered when its sequencer row actually renders during REC.
template<unsigned Capacity> struct MicOverwriteCoverage {
    std::array<bool, Capacity> rows{};
    void reset() { rows.fill(false); }
    void touch(int step) {
        if (step >= 0 && (unsigned)step < Capacity) rows[step] = true;
    }
    bool contains(int step) const {
        return step >= 0 && (unsigned)step < Capacity && rows[step];
    }
    bool overlaps(int trigger, int section_start, int steps, int duration_steps, bool loop) const {
        if (steps <= 0 || trigger < section_start || trigger >= section_start + steps) return false;
        duration_steps = std::max(1, std::min(duration_steps, steps));
        for (int i = 0; i < duration_steps; ++i) {
            int row = trigger + i;
            if (loop) row = section_start + (row - section_start) % steps;
            if (row >= section_start + steps) break;
            if (contains(row)) return true;
        }
        return false;
    }
};

// Validate the whole replacement before changing anything. The host supplies
// its existing table transaction so clearing old triggers and placing the new
// sample form one undoable publication, without touching shared audio assets.
template<class Cell, class Read, class Begin, class Clear, class Place, class End>
bool mic_apply_column_overwrite(const Cell* original, const bool* erase, int rows,
                               int destination, Read read, Begin begin,
                               Clear clear, Place place, End end) {
    for (int row = 0; row < rows; ++row) {
        if (!erase[row]) continue;
        const Cell* cell = read(row);
        if (!cell || std::memcmp(cell, &original[row], sizeof(Cell)) != 0) return false;
    }
    begin();
    for (int row = 0; row < rows; ++row)
        if (row != destination && erase[row]) clear(row);
    place();
    end();
    return true;
}

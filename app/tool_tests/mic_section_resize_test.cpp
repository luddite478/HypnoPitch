#include "../native/mic_section_resize.h"
#include <cassert>
#include <cstdio>
#include <vector>

static MicSubtrackPass part(int section, int repeat, int frames, int steps, int source) {
    MicSubtrackPass p{section, (uint32_t)repeat, (uint64_t)frames,
        {{(uint64_t)source, 0, (uint64_t)frames}}};
    p.steps = p.base_steps = steps;
    return p;
}
static std::vector<float> render(const std::vector<MicSubtrackPass>& parts) {
    std::vector<float> source(256), out;
    for (size_t i = 0; i < source.size(); ++i) source[i] = (float)(i + 1);
    assert(mic_subtrack_render_all(source.data(), source.size(), parts, out));
    return out;
}
int main() {
    assert(mic_take_color_identity("hello", "") == 0xa430d84680aabd0bULL);
    assert(mic_take_color_identity("project_mic_edit_100_take_a430d84680aabd0b", "") == 0xa430d84680aabd0bULL);
    assert(mic_take_color_identity("project_mic_edit_200_take_a430d84680aabd0b", "") == 0xa430d84680aabd0bULL);
    std::vector<MicSubtrackPass> original;
    for (int i = 0; i < 4; ++i) original.push_back(part(0, i, 16, 16, i*16));
    std::vector<MicSubtrackPass> joined, split;
    assert(mic_reflow_parts(original, {part(0,0,32,32,0)}, joined));
    assert(joined.size() == 2 && render(joined) == render(original));
    assert(mic_reflow_parts(joined, {part(0,0,16,16,0)}, split));
    assert(split.size() == 4 && render(split) == render(original));
    original.pop_back();
    assert(mic_reflow_parts(original, {part(0,0,32,32,0)}, joined));
    assert(joined.size() == 2 && joined.back().base_duration == 16);
    assert(render(joined).size() == 64 && render(joined)[48] == 0);
    assert(mic_reflow_parts(joined, {part(0,0,16,16,0)}, split));
    assert(split.size() == 3 && render(split) == render(original));
    // A partial punch-in's intentional silence remains at its real position.
    original[0].spans = {{0, 5, 11}};
    assert(mic_reflow_parts(original, {part(0,0,17,17,0)}, joined));
    assert(render(joined)[4] == 0 && render(joined)[5] == 1);
    assert(mic_reflow_parts(joined, {part(0,0,16,16,0)}, split));
    assert(render(split) == render(original));
    // A -> B -> C: growing B consumes C's audio without a new trigger.
    original = {part(0,0,16,16,0),part(1,0,16,16,16),part(2,0,16,16,32)};
    assert(mic_reflow_parts(original, {part(0,0,16,16,0),part(1,0,32,32,0),part(2,0,16,16,0)}, joined));
    assert(joined.size() == 2 && joined[1].section == 1 && render(joined) == render(original));
    // Shrinking B retains overflow as extra non-playing parts on the last section.
    assert(mic_reflow_parts(original, {part(0,0,16,16,0),part(1,0,8,8,0),part(2,0,16,16,0)}, joined));
    assert(joined.size() == 4 && joined.back().section == 2 && joined.back().repeat == 1);
    assert(joined.back().base_duration == 8);
    assert(mic_reflow_parts(joined, {part(0,0,16,16,0),part(1,0,16,16,0),part(2,0,16,16,0)}, split));
    assert(render(split) == render(original));
    auto end_edit = std::vector<MicSubtrackPass>{part(0,0,16,16,0)};
    assert(mic_subtrack_resize_section_end(end_edit,0,15));
    assert(render(end_edit).size()==15);
    assert(mic_reflow_parts(end_edit, {part(0,0,8,8,0)}, split));
    assert(split.size()==2 && render(split).size()==16 && render(split)[15]==16);
    assert(mic_subtrack_resize_section_end(end_edit,0,16));
    assert(render(end_edit)[15] == 16); // A removed row's audio remains recoverable.
    assert(mic_subtrack_resize_section_end(end_edit,0,32));
    assert(render(end_edit)[15] == 16 && render(end_edit)[16] == 0);
    // HPST v2 retains the short final part and source spans across disk reload.
    std::vector<float> source(256, .25f);
    const char* path = "/tmp/hp-resize-map-test.wav";
    assert(mic_subtrack_write_playback_wav(path, source, 48000, joined));
    std::vector<MicSubtrackPass> restored;
    assert(mic_subtrack_read_wav_map(path, restored));
    assert(mic_reflow_parts(restored, {part(0,0,16,16,0),part(1,0,16,16,0),part(2,0,16,16,0)}, split));
    assert(render(split) == render(original));
    remove(path);
    puts("Mic resize: join/split, odd parts, silence, section cuts, retained tails and map reopen passed");
}

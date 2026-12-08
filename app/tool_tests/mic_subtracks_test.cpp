#include "../native/mic_subtracks.h"
#include <cassert>
#include <cstdio>
#include <vector>

int main() {
    const float source[] = {1, 2, 3, 4, 5, 6, 7, 8};
    MicSubtrackBoundarySpool spool;
    spool.reset(2);
    FILE* markers = tmpfile();
    assert(markers);
    assert(spool.append({5, 0, 1, 8}));
    assert(spool.append({13, 0, 2, 8}));
    assert(!spool.append({21, 0, 3, 8}));
    assert(spool.flush(markers));
    assert(spool.append({21, 0, 3, 8}));
    assert(spool.flush(markers));
    rewind(markers);
    std::vector<MicSubtrackBoundary> reread;
    assert(mic_subtrack_read_boundaries(markers, reread));
    assert(reread.size() == 3 && reread[2].frame == 21);
    rewind(markers);
    MicSubtrackBoundary marker{};
    assert(fread(&marker, sizeof(marker), 1, markers) == 1 && marker.frame == 5);
    assert(fread(&marker, sizeof(marker), 1, markers) == 1 && marker.frame == 13);
    assert(fread(&marker, sizeof(marker), 1, markers) == 1 && marker.frame == 21);
    fclose(markers);
    std::vector<MicSubtrackPass> planned;
    assert(mic_subtrack_plan(100, 121, 2, 2, 8, 3,
        {{105, 2, 3, 8}, {113, 3, 0, 12}}, planned));
    assert(planned.size() == 3);
    assert(planned[0].section == 2 && planned[0].repeat == 2 &&
           planned[0].spans[0].destination == 3);
    assert(planned[1].repeat == 3 && planned[1].spans[0].source == 5);
    assert(planned[2].section == 3 && planned[2].spans[0].source == 13);
    assert(mic_subtrack_song_pass(planned, 2, 0) == -1);
    assert(mic_subtrack_song_pass(planned, 2, 2) == 0);
    assert(mic_subtrack_song_pass(planned, 3, 0) == 2);
    std::vector<MicSubtrackSongSection> layout;
    assert(!mic_subtrack_song_layout(planned, layout)); // A punch-in needs silent earlier repeats.
    const std::vector<MicSubtrackPass> song_passes{
        {2, 0, 8, {}}, {2, 1, 8, {}}, {2, 2, 8, {{0, 3, 5}}},
        {2, 3, 8, {{5, 0, 8}}}, {3, 0, 12, {{13, 0, 8}}}};
    assert(mic_subtrack_song_layout(song_passes, layout));
    assert(layout.size() == 2 && layout[0].pass_count == 4 &&
           layout[0].frame_count == 32 && layout[1].start_frame == 32 &&
           layout[1].pass_count == 1);
    std::vector<float> rendered;
    assert(mic_subtrack_render_all(source, 8, std::vector<MicSubtrackPass>{
        {0, 0, 4, {{0, 0, 2}}}, {0, 1, 4, {{2, 0, 2}}}}, rendered));
    assert(rendered.size() == 8 && rendered[0] == 1 && rendered[2] == 0 &&
           rendered[4] == 3 && rendered[6] == 0);
    assert(mic_subtrack_plan_from_clock(100, 121, 48000, 48000, 21, 2, 2,
        8, 0, {{105, 2, 3, 8}, {113, 3, 0, 12}}, planned));
    assert(planned[0].spans[0].destination == 3);
    assert(mic_subtrack_plan_from_clock(100, 121, 48000, 48000, 20, 2, 2,
        8, 0, {{105, 2, 3, 8}, {113, 3, 0, 12}}, planned));
    assert(planned.back().spans[0].length == 7);
    assert(!mic_subtrack_plan(100, 121, 2, 2, 8, 3,
        {{102, 2, 3, 8}}, planned));
    // Live punch-in: silence before the first captured frame and after REC-off.
    MicSubtrackPass first{2, 2, 8, {{0, 3, 5}}};
    float out[16]{};
    assert(mic_subtrack_render(source, 8, first, out));
    assert(out[0] == 0 && out[2] == 0 && out[3] == 1 && out[7] == 5);
    assert(mic_subtrack_insert_silence(first, 4, 2));
    assert(first.duration == 10 && mic_subtrack_render(source, 8, first, out));
    assert(out[3] == 1 && out[4] == 0 && out[5] == 0 && out[6] == 2);
    assert(mic_subtrack_delete_time(first, 6, 3));
    assert(first.duration == 7 && mic_subtrack_render(source, 8, first, out));
    assert(out[3] == 1 && out[4] == 0 && out[5] == 0 && out[6] == 5);
    assert(mic_subtrack_visible_start(4, 3) == 0);
    assert(mic_subtrack_visible_start(12, 9) == 4);

    // A playback WAV carries the non-destructive map through save/Undo.
    const char* wav = "/tmp/hypnopitch-subtrack-map-test.wav";
    FILE* file = fopen(wav, "wb");
    assert(file);
    const uint32_t riff_size = 52, data_size = 16, fmt_size = 16;
    const uint32_t rate = 48000, byte_rate = 96000;
    const uint16_t pcm = 1, channels = 1, align = 2, bits = 16;
    const int16_t tone[8]{1000, 2000, 3000, 4000, 5000, 6000, 7000, 8000};
    assert(fwrite("RIFF", 1, 4, file) == 4);
    assert(fwrite(&riff_size, 4, 1, file) == 1);
    assert(fwrite("WAVEfmt ", 1, 8, file) == 8);
    assert(fwrite(&fmt_size, 4, 1, file) == 1);
    assert(fwrite(&pcm, 2, 1, file) == 1);
    assert(fwrite(&channels, 2, 1, file) == 1);
    assert(fwrite(&rate, 4, 1, file) == 1);
    assert(fwrite(&byte_rate, 4, 1, file) == 1);
    assert(fwrite(&align, 2, 1, file) == 1);
    assert(fwrite(&bits, 2, 1, file) == 1);
    assert(fwrite("data", 1, 4, file) == 4);
    assert(fwrite(&data_size, 4, 1, file) == 1);
    assert(fwrite(tone, sizeof(int16_t), 8, file) == 8);
    assert(fclose(file) == 0);
    std::vector<MicSubtrackPass> saved{{0, 0, 8, {{0, 0, 8}}},
                                        {0, 1, 8, {{0, 0, 8}}}};
    for (auto& pass : saved) pass.steps = pass.base_steps = 4;
    assert(mic_subtrack_write_wav_map(wav, saved));
    std::vector<MicSubtrackPass> loaded;
    assert(mic_subtrack_read_wav_map(wav, loaded));
    assert(loaded.size() == 2 && loaded[1].base_duration == 8 &&
           loaded[1].base_steps == 4 && loaded[1].spans[0].length == 8);
    assert(mic_subtrack_resize_section_end(loaded, 0, 2));
    assert(loaded[0].duration == 4 && loaded[1].duration == 4);
    assert(mic_subtrack_render(source, 8, loaded[0], out));
    assert(out[3] == 4);
    assert(mic_subtrack_resize_section_end(loaded, 0, 4));
    assert(loaded[0].duration == 8 && mic_subtrack_render(source, 8, loaded[0], out));
    assert(out[7] == 8); // Original tail survives a trim and subsequent extension.
    assert(mic_subtrack_resize_section_end(loaded, 0, 6));
    assert(loaded[0].duration == 12 && mic_subtrack_render(source, 8, loaded[0], out));
    assert(out[8] == 0 && out[11] == 0);
    std::vector<MicSubtrackPass> original_groups{
        {0, 0, 8, {{0, 0, 8}}}, {0, 1, 8, {{0, 0, 8}}},
        {1, 0, 12, {{0, 0, 8}}}, {2, 0, 4, {{0, 0, 4}}}};
    for (auto& pass : original_groups) pass.steps = pass.base_steps = 4;
    std::vector<MicSubtrackPass> resequenced;
    // Delete original section 1, move section 2 first, then duplicate section 0.
    assert(mic_subtrack_resequence(original_groups,
        {{0, 28, 4}, {1, 0, 2}, {2, 0, 4}}, resequenced));
    assert(mic_subtrack_song_layout(resequenced, layout));
    assert(resequenced.size() == 5 && layout.size() == 3 &&
           layout[0].frame_count == 4 && layout[1].start_frame == 4 &&
           layout[1].frame_count == 8 && layout[2].start_frame == 12 &&
           layout[2].frame_count == 16);
    assert(resequenced[1].spans[0].length == 8 && resequenced[1].duration == 4);
    std::vector<float> seam(8, 1.f);
    mic_subtrack_smooth_edited_joins(seam,
        {{0, 0, 4, {{0, 0, 4}}}, {1, 0, 4, {{4, 0, 4}}}}, 48000);
    for (float value : seam) assert(value == 1.f); // Original handoff is untouched.
    mic_subtrack_smooth_edited_joins(seam,
        {{0, 0, 4, {{0, 0, 4}}}, {1, 0, 4, {{0, 0, 4}}}}, 48000);
    assert(seam[3] == 0.f && seam[4] > 0.f && seam[4] < 1.f);
    const char* edited = "/tmp/hypnopitch-subtrack-edited-test.wav";
    assert(mic_subtrack_render_edited_asset(wav, edited, resequenced));
    std::vector<float> edited_audio;
    uint32_t edited_rate = 0;
    assert(mic_subtrack_read_source_wav(edited, edited_audio, edited_rate));
    assert(edited_rate == 48000 && edited_audio.size() == 28 &&
           edited_audio[0] > 0 && edited_audio[27] > edited_audio[0]);
    std::vector<MicSubtrackPass> edited_map;
    assert(mic_subtrack_read_wav_map(edited, edited_map));
    assert(edited_map.size() == 5 && edited_map[1].duration == 4);
    remove(edited);
    remove(wav);
}

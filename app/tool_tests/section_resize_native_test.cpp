#define HP_RESIZE_REAL_UNDO
#define main baseline_song_regression_main
#include "mic_song_playback_test.cpp"
#undef main
#include "../native/mic_section_resize.h"
#include <sys/stat.h>
#include <fcntl.h>

static void prepare_slots() {
    NativeStateLock ownership(native_state_mutex());
    const int lock = sunvox_wrapper_lock_state();
    for (int slot = 2; slot < 20; ++slot) {
        const int module = sv_new_module(0, "Sampler", "Resize staging", 0, 0, 0);
        assert(module > 0 && sv_connect_module(0,module,0) == 0);
        for (auto& layer : g_sampler_modules) layer[slot] = module;
        g_preview_dry_sampler_modules[slot] = module;
    }
    sunvox_wrapper_unlock_state(lock);
}
static void configure(const char* path, bool song, int repeats = 1) {
    prepare_slots();
    playback_stop(); sunvox_wrapper_stop();
    table_clear_all_cells();
    std::vector<MicSubtrackPass> parts;
    const int section_count = song ? table_get_sections_count() : 1;
    uint64_t frame = 0;
    for (int section = 0; section < section_count; ++section) {
        for (int repeat = 0; repeat < repeats; ++repeat) {
            MicSubtrackPass p{section, (uint32_t)repeat, 48000, {{frame,0,48000}}};
            p.steps = p.base_steps = 8;
            parts.push_back(p); frame += 48000;
        }
        g_playback_state.sections_loops_num_storage[section] = repeats;
        const int start = table_get_section_start_step(section);
        table_set_cell_ex(start,0,0,.7f,1,.4f,0,1);
        assert(table_set_mic_cell_metadata(start,0, section*repeats*48000,repeats,repeats*48000) == 0);
    }
    assert(mic_subtrack_write_wav_map(path,parts));
    auto* sample = sample_bank_get_sample(0);
    snprintf(sample->mic_source_path,SAMPLE_MAX_PATH,"%s",path);
    sample->mic_total_frames = frame; sample->mic_pass_count = parts.size();
    sample->mic_period_frames = 48000;
    g_playback_state.song_mode = song;
    sunvox_wrapper_set_playback_mode(song,0,0);
    UndoRedoManager_init();
    UndoRedoManager_record();
}
static int resize(int section, int action, int policy = 0) {
    return table_resize_section(section, action, policy, table_resize_generation());
}
static void loop_resize(const char* first, const char* second) {
    Song engine(first,second,false,true,false,false,{8,8},false);
    configure(first,false,4);
    const int original_count = UndoRedoManager_get_state_ptr()->count;
    assert(resize(0,2) == 0);
    assert(table_get_section_step_count(0) == 16 && table_get_section_start_step(1) == 16);
    Cell cell = *table_get_cell(0,0);
    assert(cell.mic_pass_count == 2 && cell.mic_section_frames == 192000);
    assert(cell.settings.volume == .7f && cell.settings.pan == .4f && cell.settings.pitch == 1);
    assert(!playback_get_mic_state().is_playing);
    assert(UndoRedoManager_get_state_ptr()->count == original_count + 1);
    assert(UndoRedoManager_undo() == 1);
    assert(table_get_section_step_count(0) == 8 && table_get_cell(0,0)->sample_slot == 0);
    assert(UndoRedoManager_redo() == 1);
    assert(table_get_section_step_count(0) == 16 && table_get_cell(0,0)->mic_pass_count == 2);
    assert(resize(0,3) == 0);
    assert(table_get_cell(0,0)->mic_pass_count == 4);
    assert(table_get_cell(0,0)->mic_section_frames == 192000);
    // The reserved legacy policy argument no longer selects another behavior.
    assert(resize(0,2,1) == 0 && table_get_cell(0,0)->mic_pass_count == 2);
    assert(table_get_cell(0,0)->mic_section_frames == 192000);
    assert(resize(0,3,1) == 0 && table_get_cell(0,0)->mic_pass_count == 4);
    const auto epoch = table_get_state_ptr()->content_epoch;
    const auto generation = table_resize_generation();
    table_cancel_resize();
    assert(table_resize_section(0,2,0,generation) == 5);
    assert(table_get_state_ptr()->content_epoch == epoch);
}
static void song_resize(const char* first, const char* second) {
    Song engine(first,second,true,true,false,false,{8,8,8});
    configure(first,true);
    assert(resize(1,2) == 0);
    assert(table_get_cell(8,0)->mic_section_frames == 96000);
    assert(table_get_cell(24,0)->sample_slot == -1);
    assert(g_playback_state.sections_loops_num_storage[1] == 1);
    assert(UndoRedoManager_undo() == 1);
    assert(resize(1,3) == 0);
    const Cell last = *table_get_cell(12,0);
    assert(last.mic_pass_count == 2 && last.mic_section_frames == 96000);
    // Tail outside Song is in the persisted map; expanding C recovers it.
    std::vector<MicSubtrackPass> map;
    assert(mic_subtrack_read_wav_map(sample_bank_get_sample(last.sample_slot)->file_path,map));
    assert(map.size() == 4 && map.back().base_duration == 24000);
    assert(resize(2,2) == 0);
    assert(table_get_cell(12,0)->mic_pass_count == 1);
    assert(table_get_cell(12,0)->mic_section_frames == 96000);
}

static void normal_rows_and_first_undo(const char* first, const char* second, bool song) {
    Song engine(first,second,song,true,false,false,{8,8,8},song);
    configure(first,song,song?1:4);
    // Snapshot import clears previous history, then seeds the loaded state.
    UndoRedoManager_clear();
    assert(!UndoRedoManager_canUndo());
    UndoRedoManager_record();
    assert(UndoRedoManager_get_state_ptr()->count==1);
    const int section=song?1:0;
    const int source_slot=table_get_cell(table_get_section_start_step(section),0)->sample_slot;
    assert(resize(section,1,1)==0); // Normal minus: no rearrangement question.
    assert(table_get_section_step_count(section)==7);
    assert(UndoRedoManager_get_flags()&1);
    if (song) {
        const Cell c=*table_get_cell(15,0);
        assert(c.mic_start_frame==90000 && c.mic_pass_count==2);
    } else {
        const Cell c=*table_get_cell(0,0);
        assert(c.mic_pass_count==5 && c.mic_section_frames==210000);
        std::vector<MicSubtrackPass> map;
        assert(mic_subtrack_read_wav_map(sample_bank_get_sample(c.sample_slot)->file_path,map));
        assert(map.front().base_duration==42000 && map.front().spans.front().length==42000);
        assert(map.back().base_duration==24000);
    }
    assert(UndoRedoManager_undo()==1);
    assert(table_get_section_step_count(section)==8);
    assert(table_get_cell(table_get_section_start_step(section),0)->sample_slot==source_slot);
    assert(UndoRedoManager_redo()==1);
    assert(resize(section,0,1)==0);
    assert(table_get_section_step_count(section)==8);
    const Cell cell=*table_get_cell(table_get_section_start_step(section),0);
    if (song) assert(table_get_cell(16,0)->mic_start_frame==96000);
    else assert(cell.mic_section_frames==192000 && cell.mic_pass_count==4);
    assert(UndoRedoManager_undo()==1 && table_get_section_step_count(section)==7);
    assert(UndoRedoManager_redo()==1 && table_get_section_step_count(section)==8);
}
static std::vector<float> logical_audio(const Cell& cell) {
    const Sample* sample=sample_bank_get_sample(cell.sample_slot);
    std::vector<MicSubtrackPass> map;
    std::vector<float> source, audio;
    uint32_t rate=0;
    assert(mic_subtrack_read_wav_map(sample->file_path,map));
    assert(mic_subtrack_read_source_wav(sample->mic_source_path,source,rate));
    for (auto& p:map) p.duration=p.base_duration;
    assert(mic_subtrack_render_all(source.data(),source.size(),map,audio));
    return audio;
}
static void automatic_local_parts(const char* first, const char* second) {
    Song engine(first,second,false,true,false,false,{8,8},false);
    configure(first,false,4);
    const auto audio=logical_audio(*table_get_cell(0,0));
    // Grow using row taps: 8 x 4 -> 16 x 2, with no repeated/truncated audio.
    for (int n=9;n<=16;++n) {
        assert(resize(0,0)==0);
        const Cell cell=*table_get_cell(0,0);
        assert(cell.mic_pass_count==(32+n-1)/n);
        assert(logical_audio(cell)==audio);
    }
    assert(table_get_cell(0,0)->mic_pass_count==2);
    assert(resize(0,2)==0); // 32 x 1.
    assert(table_get_cell(0,0)->mic_pass_count==1);
    assert(resize(0,0)==0 && resize(0,0)==0); // One part + two empty rows.
    Cell cell=*table_get_cell(0,0);
    assert(cell.mic_pass_count==1 && logical_audio(cell)==audio);
    std::vector<MicSubtrackPass> map;
    assert(mic_subtrack_read_wav_map(sample_bank_get_sample(cell.sample_slot)->file_path,map));
    assert(map.size()==1 && map[0].base_duration==192000 && map[0].duration==204000);
    // Actual PCM after the take is silent, rather than stretching/repeating it.
    std::vector<float> padded; uint32_t rate=0;
    assert(mic_subtrack_read_source_wav(sample_bank_get_sample(cell.sample_slot)->file_path,padded,rate));
    assert(padded.size()==204000);
    assert(std::all_of(padded.begin()+192000,padded.end(),[](float x){return x==0;}));
    // Empty trailing space accepts ordinary samples; halving removes those rows.
    table_set_cell_ex(33,0,1,.6f,1,.5f,0,0);
    assert(resize(0,0)==0 && table_get_cell(33,0)->sample_slot==1);
    assert(resize(0,3)==0 && table_get_section_step_count(0)==18);
    assert(table_get_cell(0,0)->mic_pass_count==2);
    assert(logical_audio(*table_get_cell(0,0))==audio);
    assert(UndoRedoManager_undo()==1 && table_get_section_step_count(0)==35);
    assert(table_get_cell(33,0)->sample_slot==1);
    assert(UndoRedoManager_redo()==1 && table_get_section_step_count(0)==18);
    assert(resize(0,3)==0 && table_get_section_step_count(0)==9);
    assert(table_get_cell(0,0)->mic_pass_count==4);
    assert(logical_audio(*table_get_cell(0,0))==audio);
}
static void automatic_song_rows(const char* first, const char* second, int edited) {
    Song engine(first,second,true,true,false,false,{8,8,8});
    configure(first,true,2);
    const auto audio=logical_audio(*table_get_cell(0,0));
    assert(resize(edited,0)==0);
    assert(table_get_section_step_count(edited)==9);
    assert(logical_audio(*table_get_cell(0,0))==audio);
    for (int s=0;s<3;++s) assert(g_playback_state.sections_loops_num_storage[s]==2);
    assert(resize(edited,1)==0);
    assert(table_get_section_step_count(edited)==8);
    assert(logical_audio(*table_get_cell(0,0))==audio);
    assert(UndoRedoManager_undo()==1 && table_get_section_step_count(edited)==9);
    assert(UndoRedoManager_redo()==1 && table_get_section_step_count(edited)==8);
}
static void collapsed_song_take_recovers(const char* first, const char* second) {
    Song engine(first,second,true,true,false,false,{8,8,8});
    configure(first,true);
    const auto audio=logical_audio(*table_get_cell(0,0));
    assert(resize(0,2)==0 && resize(0,2)==0);
    assert(table_get_cell(0,0)->mic_pass_count==1);
    assert(table_get_cell(32,0)->sample_slot<0 && table_get_cell(40,0)->sample_slot<0);
    assert(resize(0,0)==0); // Grow beyond take end: still one part + empty rows.
    assert(logical_audio(*table_get_cell(0,0))==audio);
    assert(resize(0,3)==0 && table_get_section_step_count(0)==17);
    assert(table_get_cell(17,0)->mic_pass_count==1);
    assert(logical_audio(*table_get_cell(0,0))==audio);
    assert(resize(0,3)==0 && table_get_section_step_count(0)==9);
    assert(table_get_cell(9,0)->mic_pass_count==1);
    assert(table_get_cell(17,0)->mic_pass_count==1);
    assert(logical_audio(*table_get_cell(0,0))==audio);
}
static void other_mic_modes_keep_audio(const char* first, const char* second, int mode) {
    Song engine(first,second,false,true,false,false,{8,8},false);
    configure(first,false,4);
    sample_bank_get_sample(0)->mic_mode=mode;
    const Sample original=*sample_bank_get_sample(0);
    for (int action : {0,1,2,3}) {
        assert(resize(0,action)==0);
        assert(table_get_cell(0,0)->sample_slot==0);
        assert(!memcmp(sample_bank_get_sample(0),&original,sizeof(Sample)));
    }
}
static void ordinary_and_failure(const char* first, const char* second) {
    Song engine(first,second,false,true,false,true,{9,8});
    playback_stop(); sunvox_wrapper_stop(); table_clear_all_cells();
    table_set_cell_ex(2,3,1,.4f,1,.25f,0,0);
    table_set_cell_ex(9,2,1,.8f,1,.75f,0,0);
    UndoRedoManager_init(); UndoRedoManager_record();
    assert(resize(0,2,1) == 0);
    assert(table_get_cell(11,3)->sample_slot == 1 && table_get_cell(11,3)->settings.pan == .25f);
    assert(table_get_cell(18,2)->sample_slot == 1);
    assert(resize(0,3,1) == 0 && table_get_section_step_count(0) == 9);
    assert(resize(0,3,1) == 0 && table_get_section_step_count(0) == 5);
    assert(resize(0,3,1) == 1);
    assert(table_get_section_start_step(1) == 5 && table_get_cell(5,2)->sample_slot == 1);
    while (table_get_section_step_count(1)<1024) assert(resize(1,2,1)==0);
    const auto epoch=table_get_state_ptr()->content_epoch;
    assert(resize(1,2,1)==2 && table_get_state_ptr()->content_epoch==epoch);
}


static void pitch_and_repeats(const char* first, const char* second, bool song, int edited) {
    Song engine(first,second,true,true,false,false,{8,8,8},song);
    configure(first,song,song ? 2 : 4);
    if (!song) table_set_cell_settings(0,0,.7f,2,.4f,0);
    assert(resize(edited,2)==0);
    if (!song) {
        const Cell cell=*table_get_cell(0,0);
        assert(cell.mic_pass_count==1 && cell.mic_section_frames==192000);
        assert(cell.settings.pitch==2 && table_get_section_step_count(0)==16);
    } else {
        for (int s=0;s<3;s++) assert(g_playback_state.sections_loops_num_storage[s]==2);
        const Cell edited_cell=*table_get_cell(table_get_section_start_step(edited),0);
        assert(edited_cell.mic_pass_count==(edited==2 ? 1 : 2));
        assert(edited_cell.mic_section_frames==(edited==2 ? 96000 : 192000));
    }
}

static void copied_piece_resize(const char* first, const char* second) {
    Song engine(first,second,true,true,false,false,{8,8,8});
    configure(first,true);
    // A copy into B retains A's file-offset metadata and HPST source group.
    table_set_cell_ex(8,2,0,.9f,1,.6f,0,1);
    assert(table_set_mic_cell_metadata(8,2,0,1,48000)==0);
    assert(resize(1,2,1)==0);
    const Cell copy=*table_get_cell(8,2);
    assert(copy.mic_pass_count==1 && copy.mic_section_frames==96000);
    assert(copy.settings.volume==.9f && copy.settings.pan==.6f);
    const int undo_before = UndoRedoManager_get_state_ptr()->count;
    assert(table_insert_section_copy(1, 0, 1) == 1);
    assert(table_get_sections_count() == 4);
    const Cell inserted = *table_get_cell(0, 2);
    assert(inserted.mic_pass_count == 1 && inserted.mic_section_frames == 96000);
    assert(inserted.settings.volume == .9f);
    assert(UndoRedoManager_get_state_ptr()->count == undo_before + 1);
}
static void conflicts_and_resources(const char* first, const char* second) {
    Song engine(first,second,true,true,false,false,{8,8,8,8});
    configure(first,true);
    table_clear_cell(24,0,0);
    table_set_cell_ex(24,0,1,1,1,.5,0,0);
    UndoRedoManager_record();
    auto unchanged = [&](int expected, int action, int policy = 0) {
        const uint32_t epoch = table_get_state_ptr()->content_epoch;
        const int count = UndoRedoManager_get_state_ptr()->count;
        assert(resize(1,action,policy) == expected);
        assert(table_get_state_ptr()->content_epoch == epoch);
        assert(table_get_section_step_count(1) == 8);
        assert(UndoRedoManager_get_state_ptr()->count == count);
    };
    unchanged(3,3); // B's tail would enter an occupied D.
    // An independent use of this slot/column must not be relinked or released.
    table_set_cell_ex(16,1,0,.3,1,.2,0,1);
    assert(table_set_mic_cell_metadata(16,1,0,1,48000) == 0);
    const Cell independent = *table_get_cell(16,1);
    assert(resize(1,2) == 0);
    assert(memcmp(table_get_cell(24,1), &independent, sizeof(Cell)) == 0);
    assert(sample_bank_get_sample(0)->loaded);
    assert(UndoRedoManager_undo() == 1);
    // Missing immutable source must not publish a new slot or move any row.
    Sample* source = sample_bank_get_sample(0);
    std::string source_path = source->mic_source_path;
    snprintf(source->mic_source_path,SAMPLE_MAX_PATH,"/does-not-exist/hp-source.wav");
    unchanged(4,2);
    snprintf(source->mic_source_path,SAMPLE_MAX_PATH,"%s",source_path.c_str());
    // Reserved sample capacity is checked before any arrangement changes.
    std::vector<int> occupied;
    auto* bank = const_cast<SampleBankState*>(sample_bank_get_state_ptr());
    for (int slot=0;slot<MAX_SAMPLE_SLOTS-1;slot++) if (!bank->samples[slot].loaded) {
        bank->samples[slot].loaded=1; occupied.push_back(slot);
    }
    unchanged(4,2);
    for (int slot:occupied) bank->samples[slot].loaded=0;
    // Block the worker at source open. Cancellation is nonblocking and teardown
    // can await the entered preparation without allowing a late publication.
    const std::string fifo=source_path+".resize-fifo";
    assert(mkfifo(fifo.c_str(),0600)==0);
    snprintf(source->mic_source_path,SAMPLE_MAX_PATH,"%s",fifo.c_str());
    const uint32_t epoch=table_get_state_ptr()->content_epoch;
    const uint32_t generation=table_resize_generation();
    int result=-1;
    std::thread worker([&] { result=table_resize_section(1,2,0,generation); });
    // Opening the writer acknowledges that preparation entered source open.
    int writer=open(fifo.c_str(),O_WRONLY); assert(writer>=0);
    table_cancel_resize();
    const char invalid[]="cancelled source";
    assert(write(writer,invalid,sizeof(invalid))>0); close(writer);
    worker.join(); unlink(fifo.c_str());
    assert(result==5 && table_get_state_ptr()->content_epoch==epoch);
    snprintf(source->mic_source_path,SAMPLE_MAX_PATH,"%s",source_path.c_str());
}
int main() {
    MicRecordingNativeState initial_mic{};
    assert(initial_mic.loop_mode_choice.load()==2);
    char directory[] = "/tmp/hp-resize-native.XXXXXX"; assert(mkdtemp(directory));
    std::string first = std::string(directory)+"/first.wav", second=std::string(directory)+"/second.wav";
    // Each scenario has a fresh immutable fixture (HPST appended once).
    wav(first.c_str(),192000,440); wav(second.c_str(),192000,660);
    loop_resize(first.c_str(),second.c_str());
    wav(first.c_str(),192000,440);
    automatic_local_parts(first.c_str(),second.c_str());
    for (int mode : {0,1}) {
        wav(first.c_str(),192000,440);
        other_mic_modes_keep_audio(first.c_str(),second.c_str(),mode);
    }
    wav(first.c_str(),192000,440);
    song_resize(first.c_str(),second.c_str());
    wav(first.c_str(),192000,440);
    collapsed_song_take_recovers(first.c_str(),second.c_str());
    for (int section=0;section<3;++section) {
        wav(first.c_str(),384000,440);
        automatic_song_rows(first.c_str(),second.c_str(),section);
    }
    wav(first.c_str(),192000,440);
    ordinary_and_failure(first.c_str(),second.c_str());
    for (bool song : {false,true}) {
        wav(first.c_str(),192000,440);
        normal_rows_and_first_undo(first.c_str(),second.c_str(),song);
    }
    wav(first.c_str(),192000,440);
    conflicts_and_resources(first.c_str(),second.c_str());
    wav(first.c_str(),192000,440);
    copied_piece_resize(first.c_str(),second.c_str());
    wav(first.c_str(),384000,440);
    pitch_and_repeats(first.c_str(),second.c_str(),false,0);
    for (int section=0;section<3;section++) {
        wav(first.c_str(),384000,440);
        pitch_and_repeats(first.c_str(),second.c_str(),true,section);
    }
    puts("Native resize: production engine, section cuts/tails, ordinary cells, cancellation and real Undo/Redo passed");
}

// Check the vendored engine's actual edit/render exclusion, including the
// legacy Android flag that bypasses sv_lock_slot(). Link a current host archive.
#define SUNVOX_STATIC_LIB
#include "../native/sunvox_lib/sunvox_lib/headers/sunvox.h"
#include <atomic>
#include <cassert>
#include <chrono>
#include <cstdio>
#include <thread>

extern "C" int hypnopitch_mic_overwrite_column() { return -1; }
extern "C" int hypnopitch_cell_should_trigger(int, int, int, int, int) { return 1; }
extern "C" int hypnopitch_cell_should_sustain(int, int, int, int) { return 1; }

template<class Predicate> static bool wait_for(Predicate ready, int milliseconds) {
    const auto deadline = std::chrono::steady_clock::now() +
        std::chrono::milliseconds(milliseconds);
    while (!ready()) {
        if (std::chrono::steady_clock::now() >= deadline) return false;
        std::this_thread::yield();
    }
    return true;
}

static void check_lock(bool one_thread) {
    const int flags = SV_INIT_FLAG_USER_AUDIO_CALLBACK | SV_INIT_FLAG_AUDIO_FLOAT32 |
        SV_INIT_FLAG_NO_DEBUG_OUTPUT | (one_thread ? SV_INIT_FLAG_ONE_THREAD : 0);
    assert(sv_init(nullptr, 48000, 2, flags) > 0);
    assert(sv_open_slot(0) == 0);
    // Initialize the render path before testing edit contention.
    float warm[960]{};
    assert(sv_audio_callback(warm, 480, 0, sv_get_ticks()) >= 0);

    assert(sv_lock_slot(0) == 0);
    assert(sv_lock_slot(0) == 0); // Existing wrapper calls rely on recursion.
    std::atomic<bool> entered{false}, finished{false};
    std::thread renderer([&] {
        float output[960]{};
        if (!one_thread) assert(sv_try_lock_slot(0) != 0);
        entered.store(true, std::memory_order_release);
        assert(sv_audio_callback(output, 480, 0, sv_get_ticks()) >= 0);
        finished.store(true, std::memory_order_release);
    });
    assert(wait_for([&] { return entered.load(std::memory_order_acquire); }, 2000));
    const bool rendered_while_locked = wait_for(
        [&] { return finished.load(std::memory_order_acquire); }, one_thread ? 2000 : 50);
    assert(rendered_while_locked == one_thread);
    assert(sv_unlock_slot(0) == 0);
    if (!one_thread) {
        // One recursive lock is still held: render must remain excluded.
        assert(!wait_for([&] { return finished.load(std::memory_order_acquire); }, 50));
    }
    assert(sv_unlock_slot(0) == 0);
    assert(wait_for([&] { return finished.load(std::memory_order_acquire); }, 2000));
    renderer.join();
    if (!one_thread) {
        assert(sv_try_lock_slot(0) == 0);
        assert(sv_unlock_slot(0) == 0);
    }
    assert(sv_close_slot(0) == 0);
    assert(sv_deinit() == 0);
}

int main() {
    check_lock(true);  // Reproduces the old Android exclusion gap.
    check_lock(false); // Required for the app's FFI/worker/render threads.
    puts("SunVox: ONE_THREAD bypass reproduced; normal recursive slot lock excludes rendering");
}

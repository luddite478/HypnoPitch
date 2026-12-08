#pragma once
#include <mutex>
#include "sunvox_wrapper.h"

// Serializes native control/worker access to authoritative project data. This
// mutex is independent of SunVox rendering: disk/model preparation must never
// hold the engine's render lock. Audio publication only attempts this mutex.
inline std::recursive_mutex& native_state_mutex() {
    static std::recursive_mutex mutex;
    return mutex;
}
using NativeStateLock = std::lock_guard<std::recursive_mutex>;
using NativeStateTryLock = std::unique_lock<std::recursive_mutex>;

// Control-side only. Acquire native ownership first if both locks are needed.
class SunVoxRenderLock {
    const int locked = sunvox_wrapper_lock_state();
public:
    SunVoxRenderLock() = default;
    SunVoxRenderLock(const SunVoxRenderLock&) = delete;
    SunVoxRenderLock& operator=(const SunVoxRenderLock&) = delete;
    ~SunVoxRenderLock() { sunvox_wrapper_unlock_state(locked); }
};

class NativeAudioEditLock {
    NativeStateTryLock state_lock;
    int render_lock = -1;
public:
    NativeAudioEditLock() : state_lock(native_state_mutex(), std::try_to_lock) {
        if (state_lock.owns_lock()) render_lock = sunvox_wrapper_try_lock_state();
    }
    ~NativeAudioEditLock() { sunvox_wrapper_unlock_state(render_lock); }
    explicit operator bool() const { return render_lock >= 0; }
};

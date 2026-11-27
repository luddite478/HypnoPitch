#pragma once
#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <memory>
#include <new>
#include <sys/mman.h>
#include <unistd.h>
#include <vector>

// Worker-only scratch audio. Long arrays are backed by unlinked files, so their
// pages can be reclaimed instead of pinning every processing stage in RAM.
// Model tensors and recurrent state keep their existing bounded heap storage.
inline char* mic_audio_scratch_directory() {
    static thread_local char directory[1100] = "/tmp";
    return directory;
}
struct MicAudioScratchScope {
    char previous[1100];
    explicit MicAudioScratchScope(const char* take_path) {
        char* directory = mic_audio_scratch_directory();
        snprintf(previous, sizeof(previous), "%s", directory);
        snprintf(directory, 1100, "%s", take_path);
        char* slash = strrchr(directory, '/');
        if (slash) *slash = 0;
        else snprintf(directory, 1100, ".");
    }
    ~MicAudioScratchScope() {
        snprintf(mic_audio_scratch_directory(), 1100, "%s", previous);
    }
};

template<class T> struct MicAudioAllocator {
    using value_type = T;
    template<class U> struct rebind { using other = MicAudioAllocator<U>; };
    MicAudioAllocator() noexcept = default;
    template<class U> MicAudioAllocator(const MicAudioAllocator<U>&) noexcept {}
    T* allocate(size_t n) {
        if (n > std::numeric_limits<size_t>::max() / sizeof(T)) throw std::bad_alloc();
        const size_t bytes = n * sizeof(T);
        if (bytes < 65536) return std::allocator<T>().allocate(n);
        char path[1200];
        snprintf(path, sizeof(path), "%s/.mic-scratch-XXXXXX", mic_audio_scratch_directory());
        const int fd = mkstemp(path);
        if (fd < 0) throw std::bad_alloc();
        unlink(path);
        // Reserve real disk space before mapping: a sparse ftruncate alone can
        // turn a full disk into SIGBUS rather than a recoverable processing error.
        char zero[32768]{};
        size_t left = bytes;
        while (left) {
            const size_t count = std::min(left, sizeof(zero));
            const ssize_t written = write(fd, zero, count);
            if (written < 0 && errno == EINTR) continue;
            if (written <= 0) { close(fd); throw std::bad_alloc(); }
            left -= (size_t)written;
        }
        void* data = mmap(nullptr, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        close(fd);
        if (data == MAP_FAILED) throw std::bad_alloc();
        return static_cast<T*>(data);
    }
    void deallocate(T* data, size_t n) noexcept {
        if (n * sizeof(T) < 65536) std::allocator<T>().deallocate(data, n);
        else munmap(data, n * sizeof(T));
    }
};
template<class T, class U> inline bool operator==(const MicAudioAllocator<T>&, const MicAudioAllocator<U>&) { return true; }
template<class T, class U> inline bool operator!=(const MicAudioAllocator<T>&, const MicAudioAllocator<U>&) { return false; }
using MicAudioBuffer = std::vector<float, MicAudioAllocator<float>>;

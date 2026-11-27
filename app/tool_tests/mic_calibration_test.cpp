#include "../native/mic_calibration.h"
#include <cassert>
#include <cstdio>
#include <limits>
static bool running(uint32_t) { return false; }
static bool cancelled(uint32_t) { return true; }
static int checks;
static bool cancel_later(uint32_t) { return ++checks > 120; }
int main() {
    constexpr uint32_t period = 48000, quiet_end = period + 6000, end = quiet_end + period;
    constexpr int lag = 17;
    constexpr float gain = 1.03f;
    std::vector<float> backing(period), acoustic(period), voice(period), ref(end + 4800), mic(ref.size());
    uint32_t random = 7;
    for (uint32_t i = 0; i < period; ++i) {
        random = random * 1664525u + 1013904223u;
        backing[i] = (float)((int32_t)random / 2147483648.0) * .05f + .1f * std::sin(i * .081);
        // Strong nonlinear echo; subtraction must not require a linear speaker.
        acoustic[i] = .2f * std::tanh(9 * backing[i]);
        // Quiet sustained note tail AND a voice correlated with the backing.
        voice[i] = .07f * std::exp(-6.0 * i / period) * std::sin(i * .029) + .05f * backing[i];
        ref[6000 + i] = backing[i]; mic[6000 + i] = acoustic[i];
    }
    for (uint32_t i = 0; quiet_end + i < ref.size(); ++i) {
        const uint32_t source = (i + lag) % period;
        ref[quiet_end + i] = backing[source] * gain;
        mic[quiet_end + i] = acoustic[source] * gain + (i < period ? voice[i] : 0);
    }
    std::vector<float> out;
    MicCalibrationDiagnostics d;
    assert(mic_calibration_subtract(mic, ref, quiet_end, period, end, out, d, 0, running) == 0);
    assert(d.active && d.shift == lag && d.correlation > .99999 && std::abs(d.gain - gain) < .00001);
    assert(out.size() == mic.size());
    for (uint32_t i = 0; i < period; ++i) assert(std::abs(out[quiet_end + i] - voice[i]) < .000001);
    for (uint32_t i = 0; i < quiet_end; ++i) assert(out[i] == mic[i]);
    for (size_t i = end; i < mic.size(); ++i) assert(out[i] == mic[i]);
    // Partial voice take remains valid; tail context never reads live voice as template.
    assert(mic_calibration_subtract(mic, ref, quiet_end, period, quiet_end + 11003, out, d, 0, running) == 0);
    assert(d.shift == lag);
    assert(mic_calibration_subtract(mic, ref, quiet_end, period, end, out, d, 0, cancelled) == -2);
    assert(mic_calibration_subtract(mic, ref, quiet_end, period, end, out, d, 0, cancel_later) == -2);
    auto changed = ref;
    for (uint32_t i = quiet_end; i < end; ++i) changed[i] = .1f * std::sin(i * .313);
    assert(mic_calibration_subtract(mic, changed, quiet_end, period, end, out, d, 0, running) == -3);
    std::vector<float> empty(ref.size(), 0);
    assert(mic_calibration_subtract(mic, empty, quiet_end, period, end, out, d, 0, running) == 0);
    assert(!d.active && out == mic);
    auto invalid = mic; invalid[3] = std::numeric_limits<float>::quiet_NaN();
    assert(mic_calibration_subtract(invalid, ref, quiet_end, period, end, out, d, 0, running) == -1);
    assert(mic_calibration_subtract(mic, ref, 100, period, end, out, d, 0, running) == -1);
    assert(mic_calibration_subtract(mic, ref, quiet_end, period, quiet_end, out, d, 0, running) == -1);
    puts("Calibration: nonlinear echo subtraction, voice/tails, alignment, partial stop, changed backing, silence, cancellation and invalid input passed.");
}

#pragma once
#include "TS6Engine.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <cstdint>
#include <vector>

namespace ts6 {
constexpr size_t N = TS6_FRAMES, FFT = 4096, HOP = FFT / 4, FREQ = FFT / 2,
                 FRAMES = (N + HOP - 1) / HOP, PAD = 3 * HOP / 2;
constexpr float PI = 3.14159265358979323846f;
constexpr size_t specCount = TS6_CHANNELS * FREQ * FRAMES * 2;
constexpr size_t freqCount = TS6_STEMS * specCount;
constexpr size_t waveCount = TS6_STEMS * TS6_CHANNELS * N;

// Equivalent to Meta Demucs _spec/_ispec (MIT): periodic Hann, reflect padding,
// unitary FFT, omit Nyquist and two boundary frames at each end.
class DSP {
    using Complex = std::complex<float>;
    std::array<float, FFT> window{};
    std::array<Complex, FFT / 2> roots{};
    std::array<unsigned, FFT> reverse{};
    std::array<Complex, FFT> buffer{};
    std::vector<float> denominator;
    void fft(bool inverse) {
        for (unsigned i = 0; i < FFT; ++i)
            if (i < reverse[i]) std::swap(buffer[i], buffer[reverse[i]]);
        for (unsigned len = 2; len <= FFT; len *= 2) {
            unsigned half = len / 2;
            for (unsigned i = 0; i < FFT; i += len)
                for (unsigned j = 0; j < half; ++j) {
                    Complex v = buffer[i+j+half] * (inverse ? std::conj(roots[j*(FFT/len)]) : roots[j*(FFT/len)]);
                    Complex u = buffer[i+j];
                    buffer[i+j] = u+v;
                    buffer[i+j+half] = u-v;
                }
        }
        // The reference transform is orthonormal both directions.
        for (auto &x : buffer) x /= float(std::sqrt(double(FFT)));
    }

    static size_t reflect(long idx) {
        if (idx < 0) idx = -idx;
        if (idx >= long(N)) idx = 2 * long(N) - 2 - idx;
        return size_t(idx);
    }

public:
    DSP(): denominator(N, 0) {
        for (unsigned i = 0; i < FFT; ++i) {
            window[i] = 0.5f - 0.5f * std::cos(2 * PI * i / FFT);
            unsigned n = i, r = 0;
            for (unsigned bits = FFT; bits > 1; bits >>= 1) { r = (r << 1) | (n & 1); n >>= 1; }
            reverse[i] = r;
        }
        for (unsigned i = 0; i < FFT/2; ++i) roots[i] = std::polar(1.0f, -2 * PI * i / FFT);
        // The reference inverse zero-pads two frames before/after the predicted
        // frames; they contribute to the normalization although not to the sum.
        for (long t = -2; t < long(FRAMES)+2; ++t)
            for (unsigned i = 0; i < FFT; ++i) {
                long p = t * long(HOP) + i - long(PAD);
                if (p >= 0 && p < long(N)) denominator[p] += window[i] * window[i];
            }
    }

    void forward(const float *mix, float *spec) {
        for (size_t c = 0; c < TS6_CHANNELS; ++c)
            for (size_t t = 0; t < FRAMES; ++t) {
                for (size_t i = 0; i < FFT; ++i)
                    buffer[i] = mix[c*N + reflect(long(t*HOP+i)-long(PAD))] * window[i];
                fft(false);
                for (size_t f = 0; f < FREQ; ++f) {
                    const size_t idx = ((c * FREQ + f) * FRAMES + t) * 2;
                    spec[idx] = buffer[f].real();
                    spec[idx + 1] = buffer[f].imag();
                }
            }
    }

    // One stereo stem, channel-packed complex frequency output.
    void inverse(const float *freq, const float *time, float *out) {
        std::fill(out, out + TS6_CHANNELS*N, 0.0f);
        for (size_t c = 0; c < TS6_CHANNELS; ++c) {
            for (size_t t = 0; t < FRAMES; ++t) {
                const float *re = freq + (c*2)*FREQ*FRAMES + t;
                const float *im = re + FREQ*FRAMES;
                buffer[0] = {re[0], 0};
                buffer[FREQ] = {};
                for (size_t f = 1; f < FREQ; ++f) {
                    buffer[f] = {re[f*FRAMES], im[f*FRAMES]};
                    buffer[FFT-f] = std::conj(buffer[f]);
                }
                fft(true);
                for (size_t i = 0; i < FFT; ++i) {
                    long p = long(t*HOP+i)-long(PAD);
                    if (p >= 0 && p < long(N)) out[c*N+p] += window[i] * buffer[i].real();
                }
            }
            for (size_t p = 0; p < N; ++p) out[c*N+p] = out[c*N+p] / denominator[p] + time[c*N+p];
        }
    }
};
}

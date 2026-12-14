#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <complex>
#include <cstdint>
#include <iostream>
#include <numeric>
#include <vector>

namespace {
constexpr size_t kN = 1024;
constexpr size_t kHop = 256;
constexpr size_t kBins = kN / 2 + 1;
constexpr double kPi = 3.14159265358979323846;
using Spectrum = std::array<std::complex<double>, kN>;

void fft(Spectrum& a, bool inverse) {
  for (size_t i = 1, j = 0; i < kN; ++i) {
    size_t bit = kN >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) std::swap(a[i], a[j]);
  }
  for (size_t len = 2; len <= kN; len <<= 1) {
    const double angle = (inverse ? 2.0 : -2.0) * kPi / len;
    const std::complex<double> root(std::cos(angle), std::sin(angle));
    for (size_t i = 0; i < kN; i += len) {
      std::complex<double> w(1.0, 0.0);
      for (size_t j = 0; j < len / 2; ++j) {
        const auto u = a[i + j];
        const auto v = a[i + j + len / 2] * w;
        a[i + j] = u + v;
        a[i + j + len / 2] = u - v;
        w *= root;
      }
    }
  }
  if (inverse) for (auto& x : a) x /= static_cast<double>(kN);
}

double median3(double a, double b, double c) {
  return a + b + c - std::min({a, b, c}) - std::max({a, b, c});
}

struct HpssProbe {
  std::array<double, kN> window{};
  std::array<std::array<double, kBins>, 2> previousMagnitudes{};
  std::array<std::array<double, kBins>, 2> previousPreviousMagnitudes{};
  std::array<std::vector<double>, 2> harmonicOla, percussiveOla;
  uint64_t frameCount{0};
  double maxReconstructionError{0.0};
  double inputEnergy{0.0}, outputEnergy{0.0};
  HpssProbe() {
    for (size_t i = 0; i < kN; ++i)
      window[i] = std::sqrt(0.5 - 0.5 * std::cos(2.0 * kPi * i / kN));
    for (int ch = 0; ch < 2; ++ch) {
      harmonicOla[ch].assign(kN * 3, 0.0);
      percussiveOla[ch].assign(kN * 3, 0.0);
    }
  }
  void frame(const std::array<std::vector<double>, 2>& input, size_t start) {
    for (int ch = 0; ch < 2; ++ch) {
      Spectrum x{};
      for (size_t n = 0; n < kN; ++n) x[n] = input[ch][start + n] * window[n];
      fft(x, false);
      std::array<double, kBins> mag{};
      for (size_t k = 0; k < kBins; ++k) mag[k] = std::abs(x[k]);
      Spectrum h{}, p{};
      for (size_t k = 0; k < kBins; ++k) {
        const double temporal = median3(previousPreviousMagnitudes[ch][k],
                                        previousMagnitudes[ch][k], mag[k]);
        const double f0 = std::abs(x[k == 0 ? 0 : k - 1]);
        const double f1 = mag[k];
        const double f2 = std::abs(x[k + 1 < kBins ? k + 1 : k]);
        const double spectral = median3(f0, f1, f2);
        const double h2 = temporal * temporal;
        const double p2 = spectral * spectral;
        const double denom = h2 + p2 + 1.0e-24;
        const double hm = h2 / denom;
        h[k] = x[k] * hm;
        p[k] = x[k] * (1.0 - hm);
        previousPreviousMagnitudes[ch][k] = previousMagnitudes[ch][k];
        previousMagnitudes[ch][k] = mag[k];
      }
      // Restore conjugate bins before inverse transform.
      for (size_t k = 1; k < kN / 2; ++k) {
        h[kN-k] = std::conj(h[k]);
        p[kN-k] = std::conj(p[k]);
      }
      fft(h, true); fft(p, true);
      for (size_t n = 0; n < kN; ++n) {
        const double reconstructed = h[n].real() + p[n].real();
        const double expected = input[ch][start + n] * window[n];
        maxReconstructionError = std::max(
            maxReconstructionError, std::abs(reconstructed - expected));
        const size_t pos = start + n;
        const size_t slot = pos % harmonicOla[ch].size();
        const double w = window[n];
        harmonicOla[ch][slot] += h[n].real() * w;
        percussiveOla[ch][slot] += p[n].real() * w;
      }
    }
    ++frameCount;
  }
};
} // namespace

int main() {
  constexpr double rate = 48000.0;
  constexpr double seconds = 30.0;
  const size_t total = static_cast<size_t>(rate * seconds);
  std::array<std::vector<double>, 2> input;
  for (auto& c : input) c.resize(total + kN);
  // A deterministic mixture: sustained harmonics plus broadband-like impulses.
  for (size_t i = 0; i < total; ++i) {
    const double t = static_cast<double>(i) / rate;
    const double tone = 0.35 * std::sin(2*kPi*220*t) +
                        0.20 * std::sin(2*kPi*440*t) +
                        0.12 * std::sin(2*kPi*880*t);
    const double beat = (i % 12000 < 24) ? 0.65 * (1.0 - (i % 12000) / 24.0) : 0.0;
    input[0][i] = tone + beat;
    input[1][i] = tone * 0.97 + beat * 0.83;
  }
  HpssProbe probe;
  const auto begin = std::chrono::steady_clock::now();
  size_t frames = 0;
  for (size_t start = 0; start + kN <= total; start += kHop) {
    probe.frame(input, start);
    ++frames;
  }
  const auto elapsed = std::chrono::duration<double>(
      std::chrono::steady_clock::now() - begin).count();
  const double rtf = elapsed / seconds;
  std::cout << "sample_rate_hz=" << rate << "\n"
            << "fft_size=" << kN << "\n"
            << "hop_size=" << kHop << "\n"
            << "algorithmic_window_ms=" << (1000.0 * kN / rate) << "\n"
            << "audio_seconds=" << seconds << "\n"
            << "wall_seconds=" << elapsed << "\n"
            << "rtf=" << rtf << "\n"
            << "frames=" << frames << "\n"
            << "max_harmonic_plus_percussive_error="
            << probe.maxReconstructionError << "\n"
            << "qualification=synthetic signal, scalar FFT, offline benchmark only\n";
  return (rtf < 1.0 && probe.maxReconstructionError < 1.0e-9) ? 0 : 2;
}

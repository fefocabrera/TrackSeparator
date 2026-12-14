#include "StereoRing.h"

#include <algorithm>
#include <atomic>
#include <memory>
#include <vector>

namespace {
struct Ring {
  explicit Ring(std::size_t frames) : capacity(frames), samples(frames * 2U, 0.0f) {}
  std::size_t capacity;
  std::vector<float> samples;
  alignas(64) std::atomic<std::uint64_t> write{0};
  alignas(64) std::atomic<std::uint64_t> read{0};
  std::atomic<std::uint64_t> dropped{0};
};

template <typename SampleAt>
std::size_t push(Ring& ring, std::size_t frames, SampleAt&& sampleAt) {
  const auto read = ring.read.load(std::memory_order_acquire);
  const auto write = ring.write.load(std::memory_order_relaxed);
  if (frames > ring.capacity || write - read + frames > ring.capacity) {
    ring.dropped.fetch_add(frames, std::memory_order_relaxed);
    return 0;
  }
  for (std::size_t frame = 0; frame < frames; ++frame) {
    const auto position = static_cast<std::size_t>((write + frame) % ring.capacity);
    ring.samples[position * 2U] = sampleAt(frame, 0U);
    ring.samples[position * 2U + 1U] = sampleAt(frame, 1U);
  }
  ring.write.store(write + frames, std::memory_order_release);
  return frames;
}
}  // namespace

extern "C" {
void* ts_ring_create(std::size_t capacity_frames) {
  if (capacity_frames == 0U) return nullptr;
  return new Ring(capacity_frames);
}

void ts_ring_destroy(void* ring) { delete static_cast<Ring*>(ring); }

std::size_t ts_ring_push_interleaved(void* handle, const float* input,
                                     std::size_t frames) {
  if (handle == nullptr || input == nullptr) return 0;
  auto& ring = *static_cast<Ring*>(handle);
  return push(ring, frames, [input](std::size_t frame, std::size_t channel) {
    return input[frame * 2U + channel];
  });
}

std::size_t ts_ring_push_planar(void* handle, const float* left,
                                const float* right, std::size_t frames) {
  if (handle == nullptr || left == nullptr || right == nullptr) return 0;
  auto& ring = *static_cast<Ring*>(handle);
  return push(ring, frames, [left, right](std::size_t frame, std::size_t channel) {
    return channel == 0U ? left[frame] : right[frame];
  });
}

std::size_t ts_ring_pop_interleaved(void* handle, float* output,
                                    std::size_t frames) {
  if (handle == nullptr || output == nullptr) return 0;
  auto& ring = *static_cast<Ring*>(handle);
  const auto read = ring.read.load(std::memory_order_relaxed);
  const auto write = ring.write.load(std::memory_order_acquire);
  const auto count = static_cast<std::size_t>(std::min<std::uint64_t>(
      write - read, static_cast<std::uint64_t>(frames)));
  for (std::size_t frame = 0; frame < count; ++frame) {
    const auto position = static_cast<std::size_t>((read + frame) % ring.capacity);
    output[frame * 2U] = ring.samples[position * 2U];
    output[frame * 2U + 1U] = ring.samples[position * 2U + 1U];
  }
  ring.read.store(read + count, std::memory_order_release);
  return count;
}

std::size_t ts_ring_available(const void* handle) {
  if (handle == nullptr) return 0;
  const auto& ring = *static_cast<const Ring*>(handle);
  return static_cast<std::size_t>(ring.write.load(std::memory_order_acquire) -
                                  ring.read.load(std::memory_order_acquire));
}

std::uint64_t ts_ring_dropped(const void* handle) {
  if (handle == nullptr) return 0;
  return static_cast<const Ring*>(handle)->dropped.load(std::memory_order_relaxed);
}
}

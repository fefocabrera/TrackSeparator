#pragma once

#include <cstddef>
#include <cstdint>

extern "C" {
void* ts_ring_create(std::size_t capacity_frames);
void ts_ring_destroy(void* ring);
std::size_t ts_ring_push_interleaved(void* ring, const float* input,
                                     std::size_t frames);
std::size_t ts_ring_push_planar(void* ring, const float* left,
                                const float* right, std::size_t frames);
std::size_t ts_ring_pop_interleaved(void* ring, float* output,
                                    std::size_t frames);
std::size_t ts_ring_available(const void* ring);
std::uint64_t ts_ring_dropped(const void* ring);
}

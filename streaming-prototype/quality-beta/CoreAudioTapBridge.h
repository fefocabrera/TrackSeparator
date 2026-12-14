#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

void* ts_tap_create(void);
int32_t ts_tap_start(void* handle, char* error, size_t error_capacity);
void ts_tap_stop(void* handle);
void ts_tap_destroy(void* handle);
size_t ts_tap_available(void* handle);
size_t ts_tap_read(void* handle, float* output, size_t frames);
uint64_t ts_tap_dropped(void* handle);
const char* ts_tap_included_processes(void* handle);
void* ts_capture_ring_create(void);
void ts_capture_ring_destroy(void* ring);
size_t ts_capture_ring_push_planar(void* ring, const float* left, const float* right, size_t frames);
size_t ts_capture_ring_push_interleaved(void* ring, const float* input, size_t frames);
size_t ts_capture_ring_available(const void* ring);
size_t ts_capture_ring_pop(void* ring, float* output, size_t frames);
uint64_t ts_capture_ring_dropped(const void* ring);
size_t ts_audio_output_device_count(void);
uint32_t ts_audio_output_device_id(size_t index);
int32_t ts_audio_output_device_name(uint32_t device, char* name, size_t capacity);
uint32_t ts_audio_default_output(void);

#ifdef __cplusplus
}
#endif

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
size_t ts_audio_output_device_count(void);
uint32_t ts_audio_output_device_id(size_t index);
int32_t ts_audio_output_device_name(uint32_t device, char* name, size_t capacity);
uint32_t ts_audio_default_output(void);

#ifdef __cplusplus
}
#endif

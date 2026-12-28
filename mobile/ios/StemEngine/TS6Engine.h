#ifndef TS6_ENGINE_H
#define TS6_ENGINE_H
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

/* Independent offline/authorized-PCM engine, not a screen capture or audio route. */
enum { TS6_FRAMES = 171990, TS6_SAMPLE_RATE = 44100, TS6_CHANNELS = 2, TS6_STEMS = 6 };
typedef enum {
    TS6_DRUMS = 0, TS6_BASS, TS6_OTHER, TS6_VOCALS, TS6_GUITAR, TS6_PIANO
} TS6Stem;
typedef struct TS6Engine TS6Engine;

/* Caller explicitly opens the optional model; no implicit downloads.
 * Verify the documented SHA-256 before passing a model path.
 * All calls must be made on a serial background queue (NOT the audio thread). */
TS6Engine *TS6Create(const char *modelPath, char *error, size_t errorCapacity);
/* A full 3.9-second planar stereo segment (L then R), Float32 at 44.1 kHz.
 * Output is [stem][channel][frame], in TS6Stem order. Input/output are distinct.
 * Caller manages any overlap/crossfades, and must discard output on failure. */
int TS6Separate(TS6Engine *engine, const float *input, size_t inputCount,
                float *output, size_t outputCount, char *error, size_t errorCapacity);
void TS6Destroy(TS6Engine *engine);
#ifdef __cplusplus
}
#endif
#endif

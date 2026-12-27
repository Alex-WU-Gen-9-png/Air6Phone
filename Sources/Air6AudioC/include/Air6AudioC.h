#pragma once
#include <stdint.h>
#include <stdbool.h>
#include <CoreAudioTypes/CoreAudioTypes.h>

// One PCM writer and one PCM reader per direction. No audio is persisted.
typedef struct A6Ring A6Ring;
A6Ring *a6_new(uint32_t rate, bool playout);
void a6_free(A6Ring *p);
void a6_enable(A6Ring *p, bool enabled);
void a6_flush(A6Ring *p);
void a6_gain(A6Ring *p, float gain);
void a6_write(A6Ring *p, const float *samples, uint32_t n, uint32_t stride);
uint32_t a6_read(A6Ring *p, float *out, uint32_t n);
uint32_t a6_play(A6Ring *p, float *out, uint32_t n);
void a6_capture(A6Ring *p,const AudioBufferList *input,uint32_t n);
bool a6_render(A6Ring *p,AudioBufferList *output,uint32_t n);
typedef struct {
    uint64_t produced, dropped, starvation, rendered, silent, renderedSignal;
    uint32_t queued, prime;
} A6Counters;
A6Counters a6_counters(A6Ring *p);

// 20 ms frames, 640 PCM bytes and 60 Opus bytes. Callers check sizes.
typedef struct A6Codec A6Codec;
A6Codec *a6_codec_new(void);
void a6_codec_free(A6Codec *);
bool a6_opus_send(A6Codec *,const uint8_t *raw,uint8_t *out);
bool a6_opus_recv(A6Codec *,const uint8_t *packet,uint8_t *raw);

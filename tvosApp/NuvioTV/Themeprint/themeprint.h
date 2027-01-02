// SPDX-License-Identifier: GPL-3.0-or-later
// The fingerprint of a sound: its loudest places, each by its time and its pitch.
//
// Format 1, little-endian: "TPR" and the number 1, the count of the words that follow (4 bytes), then 2 bytes for each point
// in the order of the time: how many steps of 8 ms after the one before (the upper 4 bits) and its pitch in quarters of
// 7.8125 Hz above 250 Hz (the lower 12). THEMEPRINT_PAUSE is no point: 15 steps pass without one.
#ifndef THEMEPRINT_H
#define THEMEPRINT_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

enum {
    /// The rate the sound has to come in, in one channel.
    THEMEPRINT_RATE = 16000,
    /// Samples in a step.
    THEMEPRINT_STEP = 128,
    THEMEPRINT_PAUSE = 0xffff,
};

typedef struct {
    /// In steps from the beginning.
    int32_t time;
    /// In quarters of 7.8125 Hz above 250 Hz.
    uint16_t pitch;
    /// The loudest one far around as well. Only these are written; the rest helps to find them.
    bool isMain;
} Themeprint_Point;

typedef struct Themeprint Themeprint;

/// NULL when there is no memory for it.
Themeprint *themeprint_new(void);
void themeprint_free(Themeprint *print);
/// The next samples, however many. False when it can't go on; what it has is still good.
bool themeprint_hear(Themeprint *print, const float *samples, size_t count);
/// The points told so far, in the order of the time. A point is told a moment after it was heard.
const Themeprint_Point *themeprint_points(const Themeprint *print, size_t *count);
/// The fingerprint of `seconds` from `from` on, for the caller to free(). NULL when nothing is there.
uint8_t *themeprint_cut(const Themeprint *print, double from, double seconds, size_t *bytes);

/// Reads a fingerprint, for the caller to free(). NULL when it is none.
Themeprint_Point *themeprint_read(const uint8_t *print, size_t bytes, size_t *count);

#ifdef __cplusplus
}
#endif
#endif

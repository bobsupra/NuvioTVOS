// SPDX-License-Identifier: GPL-3.0-or-later
#include "shazam_file.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

enum {
    FRONT = 12,
    HEAD = 48,
    /// A step's number is later there than its middle is.
    DELAY = 7,
    /// Of the pitches in themeprint.h: where they begin in 64ths of a bin, how many of those a quarter is, and how many quarters there are.
    LOWEST = 32 * 64,
    QUARTER = 16,
    PITCHES = 672 * 4,
    LONGEST = 1 << 24,
};

static uint32_t get(const uint8_t *at) { return at[0] | (uint32_t)at[1] << 8 | (uint32_t)at[2] << 16 | (uint32_t)at[3] << 24; }

static int by_time(const void *a, const void *b) {
    const Themeprint_Point *x = a, *y = b;
    return x->time != y->time ? (x->time > y->time) - (x->time < y->time) : (x->pitch > y->pitch) - (x->pitch < y->pitch);
}

Themeprint_Point *shazam_file_read(const uint8_t *file, size_t bytes, size_t *count) {
    if (bytes < FRONT + HEAD + 8 || get(file) != 0x25802580 || get(file + FRONT) != 0xcafe2580) return NULL;
    // Each point is five bytes.
    Themeprint_Point *points = malloc((bytes / 5) * sizeof *points);
    if (!points) return NULL;
    *count = 0;
    size_t at = FRONT + HEAD + 8;
    while (at + 8 <= bytes) {
        size_t length = get(file + at + 4), end = at + 8 + length;
        if (length > bytes - at - 8) goto wrong;
        int64_t time = 0;
        for (at += 8; at + 5 <= end; at += 5) {
            if (file[at] == 255) {
                time = get(file + at + 1);
                continue;
            }
            time += file[at];
            if (time > LONGEST) goto wrong;
            int pitch = ((file[at + 3] | file[at + 4] << 8) - LOWEST + QUARTER / 2) >> 4;
            if (pitch >= 0 && pitch < PITCHES && time >= DELAY) points[(*count)++] = (Themeprint_Point){ (int32_t)time - DELAY, (uint16_t)pitch, true };
        }
        at = end + (-length & 3);
    }
    if (*count) {
        qsort(points, *count, sizeof *points, by_time);
        return points;
    }
wrong:
    free(points);
    return NULL;
}

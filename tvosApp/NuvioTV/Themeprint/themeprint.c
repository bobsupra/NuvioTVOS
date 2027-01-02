// SPDX-License-Identifier: GPL-3.0-or-later
#include "themeprint.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "pffft/pffft.h"

enum {
    BLOCK = 2048,
    STEP = THEMEPRINT_STEP,
    /// 250 to 5500 Hz: what every release and every speaker has.
    FIRST = 32,
    BINS = 672,
    /// A point is the loudest place within these many bins and steps to each side…
    PITCH = 12,
    TIME = 5,
    /// …and a main one within these. They are close to each other in time, which tells more in noise than the loudest places of a
    /// whole second.
    MAIN_PITCH = 24,
    MAIN_TIME = 5,
    ROWS = 2 * MAIN_TIME + 1,
    HEAD = 8,
    LONGEST_GAP = 15,
};

/// Below this there is only the noise of a codec.
static const float SILENCE = 1e-9f;

typedef struct {
    Themeprint_Point *all;
    size_t count, room;
} Points;

struct Themeprint {
    PFFFT_Setup *fft;
    float *windowed, *spectrum;
    float window[BLOCK], sound[BLOCK];
    size_t filled;
    /// The last ROWS steps: how loud each bin is, and the loudest one near it and far around.
    float power[ROWS][BINS + 2], near[ROWS][BINS], far[ROWS][BINS];
    int32_t steps;
    Points points;
};

static bool add(Points *points, Themeprint_Point point) {
    if (points->count == points->room) {
        size_t room = points->room ? points->room * 2 : 2048;
        Themeprint_Point *all = realloc(points->all, room * sizeof *all);
        if (!all) return false;
        points->all = all;
        points->room = room;
    }
    points->all[points->count++] = point;
    return true;
}

Themeprint *themeprint_new(void) {
    Themeprint *print = calloc(1, sizeof *print);
    if (!print) return NULL;
    print->fft = pffft_new_setup(BLOCK, PFFFT_REAL);
    print->windowed = pffft_aligned_malloc(BLOCK * sizeof(float));
    print->spectrum = pffft_aligned_malloc(BLOCK * sizeof(float));
    if (!print->fft || !print->windowed || !print->spectrum) {
        themeprint_free(print);
        return NULL;
    }
    for (int i = 0; i < BLOCK; i++) print->window[i] = (float)((0.5 - 0.5 * cos(2 * M_PI * i / BLOCK)) * 2 / BLOCK);
    // The first step's middle is the first sample.
    print->filled = BLOCK / 2;
    return print;
}

void themeprint_free(Themeprint *print) {
    if (!print) return;
    if (print->fft) pffft_destroy_setup(print->fft);
    pffft_aligned_free(print->windowed);
    pffft_aligned_free(print->spectrum);
    free(print->points.all);
    free(print);
}

/// The loudest one within `reach` to each side, for every bin: of 2, 4, 8… next to each other, then of two such that overlap.
static void loudest(const float *row, float *out, int reach) {
    float best[BINS + 2 * MAIN_PITCH] = { 0 };
    memcpy(best + reach, row, BINS * sizeof(float));
    int width = 1, count = BINS + 2 * reach, full = 2 * reach + 1;
    for (; 2 * width <= full; width *= 2) {
        count -= width;
        for (int i = 0; i < count; i++) best[i] = best[i] > best[i + width] ? best[i] : best[i + width];
    }
    for (int i = 0; i < BINS; i++) out[i] = best[i] > best[i + full - width] ? best[i] : best[i + full - width];
}

/// The points of the step MAIN_TIME ago.
static bool tell(Themeprint *print) {
    int32_t time = print->steps - 1 - MAIN_TIME;
    if (time < 0) return true;
    const float *row = print->power[time % ROWS] + 1, *near = print->near[time % ROWS];
    for (int bin = 0; bin < BINS; bin++) {
        float power = row[bin];
        // At the edges, what is next to them can be louder.
        if (power < near[bin] || power < SILENCE || power < row[bin - 1] || power < row[bin + 1]) continue;
        bool isPoint = true, isMain = power >= print->far[time % ROWS][bin];
        for (int away = 1; isPoint && away <= MAIN_TIME; away++) {
            int before = time - away, after = time + away;
            if (away <= TIME) isPoint = power > (before < 0 ? 0 : print->near[before % ROWS][bin]) && power >= print->near[after % ROWS][bin];
            isMain = isMain && power > (before < 0 ? 0 : print->far[before % ROWS][bin]) && power >= print->far[after % ROWS][bin];
        }
        if (!isPoint) continue;
        // Between the bins, by the ones next to it.
        float low = logf(row[bin - 1] + 1e-20f), high = logf(row[bin + 1] + 1e-20f), curve = 2 * logf(power) - low - high;
        int pitch = 4 * bin + (int)roundf(curve > 0 ? 2 * (high - low) / curve : 0);
        pitch = pitch < 0 ? 0 : pitch >= 4 * BINS ? 4 * BINS - 1 : pitch;
        if (!add(&print->points, (Themeprint_Point){ time, (uint16_t)pitch, isMain })) return false;
    }
    return true;
}

static bool step(Themeprint *print) {
    for (int i = 0; i < BLOCK; i++) print->windowed[i] = print->sound[i] * print->window[i];
    pffft_transform_ordered(print->fft, print->windowed, print->spectrum, NULL, PFFFT_FORWARD);
    int at = print->steps++ % ROWS;
    for (int i = 0; i < BINS + 2; i++) {
        float real = print->spectrum[2 * (FIRST - 1 + i)], imaginary = print->spectrum[2 * (FIRST - 1 + i) + 1];
        print->power[at][i] = real * real + imaginary * imaginary;
    }
    loudest(print->power[at] + 1, print->near[at], PITCH);
    loudest(print->power[at] + 1, print->far[at], MAIN_PITCH);
    return tell(print);
}

bool themeprint_hear(Themeprint *print, const float *samples, size_t count) {
    while (count) {
        size_t some = BLOCK - print->filled < count ? BLOCK - print->filled : count;
        memcpy(print->sound + print->filled, samples, some * sizeof(float));
        print->filled += some;
        samples += some;
        count -= some;
        if (print->filled < BLOCK) break;
        if (!step(print)) return false;
        memmove(print->sound, print->sound + STEP, (BLOCK - STEP) * sizeof(float));
        print->filled = BLOCK - STEP;
    }
    return true;
}

const Themeprint_Point *themeprint_points(const Themeprint *print, size_t *count) {
    *count = print->points.count;
    return print->points.all;
}

static void put(uint8_t *at, uint16_t word) {
    at[0] = (uint8_t)word;
    at[1] = (uint8_t)(word >> 8);
}

static uint8_t *pack(const Points *points, size_t *bytes) {
    if (!points->count) return NULL;
    size_t words = points->count + (size_t)points->all[points->count - 1].time / LONGEST_GAP, at = HEAD;
    uint8_t *print = malloc(HEAD + 2 * words);
    if (!print) return NULL;
    int32_t time = 0;
    for (size_t i = 0; i < points->count; i++) {
        for (; points->all[i].time - time >= LONGEST_GAP; time += LONGEST_GAP, at += 2) put(print + at, THEMEPRINT_PAUSE);
        put(print + at, (uint16_t)((points->all[i].time - time) << 12 | points->all[i].pitch));
        time = points->all[i].time;
        at += 2;
    }
    memcpy(print, "TPR\1", 4);
    for (int i = 0; i < 4; i++) print[4 + i] = (uint8_t)((at - HEAD) / 2 >> 8 * i);
    *bytes = at;
    return print;
}

Themeprint_Point *themeprint_read(const uint8_t *print, size_t bytes, size_t *count) {
    if (bytes < HEAD + 2 || memcmp(print, "TPR\1", 4)) return NULL;
    size_t words = 0;
    for (int i = 0; i < 4; i++) words |= (size_t)print[4 + i] << 8 * i;
    if (words != (bytes - HEAD) / 2 || bytes % 2) return NULL;
    Themeprint_Point *points = malloc(words * sizeof *points);
    if (!points) return NULL;
    int32_t time = 0;
    *count = 0;
    for (size_t i = 0; i < words; i++) {
        uint16_t word = (uint16_t)(print[HEAD + 2 * i] | print[HEAD + 2 * i + 1] << 8);
        time += word >> 12;
        if (word == THEMEPRINT_PAUSE) continue;
        if ((word & 4095) >= 4 * BINS || word >> 12 == LONGEST_GAP) {
            free(points);
            return NULL;
        }
        points[(*count)++] = (Themeprint_Point){ time, word & 4095, true };
    }
    return points;
}

uint8_t *themeprint_cut(const Themeprint *print, double from, double seconds, size_t *bytes) {
    if (!isfinite(from) || !isfinite(seconds)) return NULL;
    const double each = (double)STEP / THEMEPRINT_RATE;
    Points points = { 0 };
    uint8_t *part = NULL;
    for (size_t i = 0; i < print->points.count; i++) {
        Themeprint_Point point = print->points.all[i];
        double time = round(point.time - from / each);
        if (!point.isMain || time < 0 || time * each >= seconds) continue;
        point.time = (int32_t)time;
        if (!add(&points, point)) goto done;
    }
    part = pack(&points, bytes);
done:
    free(points.all);
    return part;
}

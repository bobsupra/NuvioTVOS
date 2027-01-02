// SPDX-License-Identifier: GPL-3.0-or-later
// Tells where a few seconds sound like the sounds it knows, by their fingerprints (themeprint.h).
#ifndef THEMEPRINT_FIND_H
#define THEMEPRINT_FIND_H
#include "themeprint.h"
#ifdef __cplusplus
extern "C" {
#endif

typedef struct Themeprint_Finder Themeprint_Finder;

typedef struct {
    /// The number the sound was added under.
    int sound;
    /// The time in it that sounds like the first moment of what was looked for, in seconds. It can be below zero.
    double time;
    /// How many points agree on that.
    int votes;
    /// How much faster it plays here than there: 1, or about 4 % more or less.
    double speed;
    /// The part of what was heard that agrees, up to 1.
    double share;
} Themeprint_Hit;

/// NULL when there is no memory for it.
Themeprint_Finder *themeprint_finder_new(void);
void themeprint_finder_free(Themeprint_Finder *finder);
/// A piece of the sound with this number, which begins `start` seconds into it. It can be in the format of
/// shazam_file.h as well. False when it is no fingerprint.
bool themeprint_finder_add(Themeprint_Finder *finder, int sound, double start, const uint8_t *print, size_t bytes);
/// Looks for `seconds` from `from` on of what `heard` has. Writes at most `room` hits: the best of each sound, others at least
/// half as good, and the places of the last seconds, which go on with fewer points. So the calls have to come in the order of
/// the time, or themeprint_finder_jump() in between.
/// What isn't there as it was made is looked for at the speed of 25 frames a second instead of 23.976 (PAL) as well, and back, as
/// high as it is then or with the pitch put right.
size_t themeprint_finder_look(Themeprint_Finder *finder, const Themeprint *heard, double from, double seconds, Themeprint_Hit *hits, size_t room);
void themeprint_finder_jump(Themeprint_Finder *finder);

#ifdef __cplusplus
}
#endif
#endif

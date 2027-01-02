// SPDX-License-Identifier: GPL-3.0-or-later
#include "themeprint_find.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "shazam_file.h"

enum {
    SECOND = THEMEPRINT_RATE / THEMEPRINT_STEP,
    PITCHES = 4096,
    /// The pitch of 0: 250 Hz, in quarters of a bin.
    LOWEST = 128,
    /// What a pitch may be off, in quarters of a bin…
    NEAR = 2,
    /// …and a time, in steps.
    SAME = 1,
    /// Points alike by chance agree on no place. At least these many have to, over this much of the sound…
    VOTES = 5,
    SPREAD = SECOND / 2,
    /// …and only these many at a place they agreed on in the last seconds, if it is still at least a quarter of what it had there, and
    /// of the best place now: music of the same beat agrees a little anywhere.
    MORE_VOTES = 2,
    LEFT = 4,
    PATIENCE = 6 * SECOND,
    MOST_PLACES = 32,
    MOST_HITS = 64,
};

/// How seldom so many points may agree by chance, in a place nobody knew and in one that goes on.
static const double CHANCE = 1e-5, CHANCE_ON = 1e-1;

/// A place where a smaller part agrees may be one of another speed.
static const double WEAK = 0.25;

typedef struct {
    double time, pitch;
} Speed;

#define PAL (25 * 1001 / 24000.0)
/// How much faster than the known sound it may play, and how much higher: as it is, and from 23.976 to 25 frames a second (PAL)
/// or back. Some who change the speed put the pitch right again.
static const Speed SPEEDS[] = { { 1, 1 }, { PAL, PAL }, { 1 / PAL, 1 / PAL }, { PAL, 1 }, { 1 / PAL, 1 } };

typedef struct {
    int32_t time;
    uint16_t pitch, sound;
} Known;

/// One of the sounds, how many points a moment of it has, and where its places are among all of them.
typedef struct {
    int number;
    int32_t first, last;
    double points, moments;
    size_t begin, count, votes;
} Sound;

typedef struct {
    int32_t place, at;
} Vote;

/// Where the sound was the same in the last seconds: its time less the one here, when, and with how many votes.
typedef struct {
    int number;
    int32_t shift, at;
    int votes;
} Place;

struct Themeprint_Finder {
    Known *known;
    size_t known_count;
    Sound *sounds;
    size_t sound_count;
    /// Where the points of each pitch begin, once they are sorted.
    uint32_t first[PITCHES + 1];
    bool isSorted;
    Vote *votes;
    size_t count, room;
    /// How many votes each place got.
    uint16_t *places;
    size_t places_room;
    Place last[MOST_PLACES];
    size_t last_count;
};

Themeprint_Finder *themeprint_finder_new(void) { return calloc(1, sizeof(Themeprint_Finder)); }

void themeprint_finder_free(Themeprint_Finder *finder) {
    if (!finder) return;
    free(finder->known);
    free(finder->sounds);
    free(finder->votes);
    free(finder->places);
    free(finder);
}

static Sound *sound_of(Themeprint_Finder *finder, int number) {
    for (size_t i = 0; i < finder->sound_count; i++) {
        if (finder->sounds[i].number == number) return &finder->sounds[i];
    }
    if (finder->sound_count > UINT16_MAX) return NULL;
    Sound *sounds = realloc(finder->sounds, (finder->sound_count + 1) * sizeof *sounds);
    if (!sounds) return NULL;
    finder->sounds = sounds;
    sounds[finder->sound_count] = (Sound){ .number = number, .first = INT32_MAX, .last = INT32_MIN };
    return &sounds[finder->sound_count++];
}

bool themeprint_finder_add(Themeprint_Finder *finder, int number, double start, const uint8_t *print, size_t bytes) {
    if (!isfinite(start) || fabs(start) > 1e5) return false;
    size_t count;
    Themeprint_Point *points = themeprint_read(print, bytes, &count);
    if (!points) points = shazam_file_read(print, bytes, &count);
    if (!points) return false;
    Known *known = realloc(finder->known, (finder->known_count + count + 1) * sizeof *known);
    if (known) finder->known = known;
    Sound *sound = known ? sound_of(finder, number) : NULL;
    if (sound) {
        int32_t offset = (int32_t)round(start * SECOND), first = INT32_MAX, last = INT32_MIN;
        for (size_t i = 0; i < count; i++) {
            int32_t time = offset + points[i].time;
            known[finder->known_count++] = (Known){ time, points[i].pitch, (uint16_t)(sound - finder->sounds) };
            if (time < first) first = time;
            if (time > last) last = time;
        }
        if (count) {
            if (first < sound->first) sound->first = first;
            if (last > sound->last) sound->last = last;
            sound->points += (double)count;
            sound->moments += last - first + 1;
        }
        finder->isSorted = false;
    }
    free(points);
    return sound != NULL;
}

static int by_pitch(const void *a, const void *b) {
    const Known *x = a, *y = b;
    return (x->pitch > y->pitch) - (x->pitch < y->pitch);
}

static void sort(Themeprint_Finder *finder) {
    if (finder->isSorted) return;
    qsort(finder->known, finder->known_count, sizeof *finder->known, by_pitch);
    for (uint32_t pitch = 0, at = 0; pitch <= PITCHES; pitch++) {
        while (at < finder->known_count && finder->known[at].pitch < pitch) at++;
        finder->first[pitch] = at;
    }
    finder->isSorted = true;
}

/// How long this much of the heard sound is in the known ones.
static int32_t stretched(int32_t length, double speed) { return (int32_t)ceil(length * speed); }

/// The points of the heard sound in `length` after `from` vote for every known one alike. A place is where in the sound `from` is.
static bool ask(Themeprint_Finder *finder, const Themeprint *heard, int32_t from, int32_t length, Speed speed) {
    int32_t span = stretched(length, speed.time);
    size_t all = 0;
    for (size_t i = 0; i < finder->sound_count; i++) {
        Sound *sound = &finder->sounds[i];
        sound->begin = all;
        // One more at each end, for the places next to it.
        sound->count = sound->first > sound->last ? 0 : (size_t)(sound->last - sound->first + span) + 2;
        sound->votes = 0;
        all += sound->count;
    }
    if (all > finder->places_room) {
        uint16_t *places = realloc(finder->places, all * sizeof *places);
        if (!places) return false;
        finder->places = places;
        finder->places_room = all;
    }
    memset(finder->places, 0, all * sizeof *finder->places);
    finder->count = 0;
    sort(finder);
    size_t count;
    const Themeprint_Point *points = themeprint_points(heard, &count);
    // The last ones are mostly what is asked for.
    size_t begin = count;
    while (begin > 0 && points[begin - 1].time >= from) begin--;
    for (size_t i = begin; i < count && points[i].time < from + length; i++) {
        int pitch = (int)lround((points[i].pitch + LOWEST) / speed.pitch) - LOWEST;
        if (pitch < 0 || pitch >= PITCHES) continue;
        int low = pitch - NEAR, high = pitch + NEAR + 1;
        uint32_t at = finder->first[low < 0 ? 0 : low], end = finder->first[high > PITCHES ? PITCHES : high];
        if (finder->count + (end - at) > finder->room) {
            size_t room = (finder->count + (end - at)) * 2;
            Vote *votes = realloc(finder->votes, room * sizeof *votes);
            if (!votes) return false;
            finder->votes = votes;
            finder->room = room;
        }
        int32_t since = (int32_t)((points[i].time - from) * speed.time);
        for (; at < end; at++) {
            Sound *sound = &finder->sounds[finder->known[at].sound];
            size_t place = sound->begin + (size_t)(finder->known[at].time - sound->first + span - since);
            sound->votes++;
            if (finder->places[place] < UINT16_MAX) finder->places[place]++;
            finder->votes[finder->count++] = (Vote){ (int32_t)place, since };
        }
    }
    return true;
}

/// The fewest votes for one place that come by chance less often than `chance`, when `mean` of them do anyway.
static int fewest(double mean, double chance) {
    double one = exp(-mean);
    int votes = 1;
    // Past the mean each is less than half as likely as the one before, soon enough for this.
    while (votes < 1000 && (votes <= 2 * mean || one * mean / votes * 2 > chance)) {
        one *= mean / votes++;
    }
    return votes;
}

/// The votes next to each other at this place.
static int around(const uint16_t *places, size_t at) { return places[at - 1] + places[at] + places[at + 1]; }

/// Whether the votes for a place come from more than one moment. `middle` gets where they are on average.
static bool isSpread(const Themeprint_Finder *finder, size_t place, double *middle) {
    int32_t earliest = INT32_MAX, latest = INT32_MIN;
    double sum = 0;
    int count = 0;
    for (size_t i = 0; i < finder->count; i++) {
        Vote vote = finder->votes[i];
        if ((size_t)vote.place + SAME < place || (size_t)vote.place > place + SAME) continue;
        if (vote.at < earliest) earliest = vote.at;
        if (vote.at > latest) latest = vote.at;
        sum += vote.place;
        count++;
    }
    *middle = count ? sum / count : (double)place;
    return latest - earliest >= SPREAD;
}

static int by_votes(const void *a, const void *b) {
    const Themeprint_Hit *x = a, *y = b;
    return (y->votes > x->votes) - (y->votes < x->votes);
}

static void follow(Themeprint_Finder *finder, Place place) {
    size_t at = 0;
    while (at < finder->last_count && !(finder->last[at].number == place.number && abs(finder->last[at].shift - place.shift) <= 2 * SAME)) at++;
    if (at == MOST_PLACES) return;
    if (at == finder->last_count) finder->last_count++;
    // The best ones are forgotten slowly.
    else if (place.votes < finder->last[at].votes * 7 / 8) place.votes = finder->last[at].votes * 7 / 8;
    finder->last[at] = place;
}

static size_t look(Themeprint_Finder *finder, const Themeprint *heard, int32_t begin, int32_t length, Speed speed, Themeprint_Hit *hits, size_t room) {
    size_t kept = 0;
    if (!ask(finder, heard, begin, length, speed)) return 0;
    for (size_t i = 0; i < finder->sound_count && kept < room; i++) {
        const Sound *sound = &finder->sounds[i];
        if (!sound->votes) continue;
        const uint16_t *places = finder->places + sound->begin;
        // The place at 0 is the one where `from` is this much before the sound's first point.
        int32_t zero = sound->first - stretched(length, speed.time);
        double range = (double)sound->count, mean = (double)sound->votes * (2 * SAME + 1) / range;
        int least = fewest(mean, CHANCE / range);
        if (least < VOTES) least = VOTES;
        size_t before = kept;
        for (size_t at = 1; at + 1 < sound->count && kept < room; at++) {
            int votes = around(places, at);
            // The best one of those next to each other.
            if (votes < least || (at > 1 && around(places, at - 1) >= votes) || (at + 2 < sound->count && around(places, at + 1) > votes)) continue;
            double middle;
            if (!isSpread(finder, sound->begin + at, &middle)) continue;
            hits[kept++] = (Themeprint_Hit){ sound->number, (middle - (double)sound->begin + zero) / SECOND, votes, speed.time, 0 };
        }
        // The first one is its best.
        size_t found = kept - before;
        qsort(hits + before, found, sizeof *hits, by_votes);
        kept = before;
        for (size_t k = 0; k < found; k++) {
            if (2 * hits[before + k].votes >= hits[before].votes) hits[kept++] = hits[before + k];
        }
        // At another speed it is a little further on each time.
        if (speed.time != 1) continue;
        least = fewest(mean, CHANCE_ON);
        if (least < MORE_VOTES) least = MORE_VOTES;
        for (size_t at = 0; at < finder->last_count && kept < room; at++) {
            const Place *place = &finder->last[at];
            int64_t here = (int64_t)begin - place->shift - zero;
            if (place->number != sound->number || here < 1 || here + 1 >= (int64_t)sound->count) continue;
            bool isThere = false;
            for (size_t k = before; k < kept; k++) isThere |= fabs(begin - place->shift - hits[k].time * SECOND) <= 2 * SAME;
            int votes = around(places, (size_t)here);
            bool isLeft = votes * LEFT >= place->votes && (kept == before || votes * LEFT >= hits[before].votes);
            if (!isThere && votes >= least && isLeft) hits[kept++] = (Themeprint_Hit){ sound->number, (double)(begin - place->shift) / SECOND, votes, 1, 0 };
        }
    }
    return kept;
}

/// How many of the points are main ones: as many agree at most, where the sound is the same.
static int mains(const Themeprint *heard, int32_t from, int32_t length) {
    int all = 0;
    size_t count;
    const Themeprint_Point *points = themeprint_points(heard, &count);
    for (size_t i = count; i > 0 && points[i - 1].time >= from; i--) all += points[i - 1].time < from + length && points[i - 1].isMain;
    return all;
}

/// The part of what could agree that does. A fingerprint of another program keeps fewer points.
static double share(const Themeprint_Finder *finder, const Themeprint_Hit *hit, int all, int32_t length) {
    double most = all;
    for (size_t i = 0; i < finder->sound_count; i++) {
        const Sound *sound = &finder->sounds[i];
        if (sound->number == hit->sound) most = fmin(most, sound->points / sound->moments * length);
    }
    return most > hit->votes ? hit->votes / most : 1;
}

/// Whether every sound was found well enough as it was made.
static bool isClear(const Themeprint_Finder *finder, const Themeprint_Hit *hits, size_t count, int all, int32_t length) {
    for (size_t i = 0; i < finder->sound_count; i++) {
        bool isFound = false;
        for (size_t k = 0; k < count; k++) isFound |= hits[k].sound == finder->sounds[i].number && share(finder, &hits[k], all, length) >= WEAK;
        if (!isFound) return false;
    }
    return true;
}

/// What is the same but plays at another speed agrees a little as it is, and much more at its own.
static size_t look_at(Themeprint_Finder *finder, const Themeprint *heard, int32_t begin, int32_t length, Speed speed, Themeprint_Hit *hits, size_t kept, size_t room) {
    Themeprint_Hit others[MOST_HITS];
    size_t found = look(finder, heard, begin, length, speed, others, MOST_HITS);
    for (size_t from = 0, to; from < found; from = to) {
        // The ones of a sound follow each other, the best one first.
        for (to = from; to < found && others[to].sound == others[from].sound; to++) { }
        int most = 0;
        for (size_t k = 0; k < kept; k++) if (hits[k].sound == others[from].sound && hits[k].votes > most) most = hits[k].votes;
        if (2 * others[from].votes < 3 * most) continue;
        size_t left = 0;
        for (size_t k = 0; k < kept; k++) if (hits[k].sound != others[from].sound) hits[left++] = hits[k];
        for (size_t k = from; k < to && left < room; k++) hits[left++] = others[k];
        kept = left;
    }
    return kept;
}

size_t themeprint_finder_look(Themeprint_Finder *finder, const Themeprint *heard, double from, double seconds, Themeprint_Hit *hits, size_t room) {
    if (!isfinite(from) || !(seconds > 0 && seconds < 1000)) return 0;
    int32_t begin = (int32_t)round(from * SECOND), length = (int32_t)round(seconds * SECOND);
    size_t known = 0;
    for (size_t at = 0; at < finder->last_count; at++) {
        if (finder->last[at].at >= begin - PATIENCE) finder->last[known++] = finder->last[at];
    }
    finder->last_count = known;
    if (!finder->known_count) return 0;
    size_t kept = look(finder, heard, begin, length, SPEEDS[0], hits, room);
    for (size_t i = 0; i < kept; i++) follow(finder, (Place){ hits[i].sound, begin - (int32_t)round(hits[i].time * SECOND), begin, hits[i].votes });
    int all = mains(heard, begin, length);
    if (!isClear(finder, hits, kept, all, length)) {
        for (size_t i = 1; i < sizeof SPEEDS / sizeof *SPEEDS; i++) kept = look_at(finder, heard, begin, length, SPEEDS[i], hits, kept, room);
    }
    for (size_t i = 0; i < kept; i++) hits[i].share = share(finder, &hits[i], all, length);
    return kept;
}

void themeprint_finder_jump(Themeprint_Finder *finder) { finder->last_count = 0; }

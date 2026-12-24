/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* What photos looked like before and after many were changed in one step. Kept in memory
 * until the program ends, so that undo does not have to load a single photo. */

#ifndef TIMOR_LOOKS_H
#define TIMOR_LOOKS_H

#include "common/image.h"

/* Remember all that the library has about a photo's adjustments, for this step. */
gboolean looks_keep(int step, gboolean after, dt_imgid_t id);
/* Put it back for all photos of the step but one, at once or not at all. */
gboolean looks_restore(int step, gboolean after, dt_imgid_t but);
void looks_forget(int step);

/* The photos of a step; g_free() them. */
dt_imgid_t *looks_photos(int step, gboolean after, int *count);
/* What had been changed in one of them, "" for nothing, or NULL if it is not in the step.
 * g_free() it. */
char *looks_kept(int step, gboolean after, dt_imgid_t id);

/* Whether the photo's adjustments are more than what the engine does by itself. */
gboolean looks_edited(dt_imgid_t id);

/* Once for each library: photos that were opened before there was lens correction, and
 * never changed, get it as new ones do. Before any photo is loaded. */
void looks_correct_unchanged(void);

/* Once for each library, before the others: photos that have lost a part of their history, because an
 * earlier version was forced to quit while it loaded them (see the patch 0006 for darktable). The
 * engine's own entries are made again, and the user's come from the text that is kept beside them. */
void looks_correct_half(void);

/* Once for each library: photos with areas or spots, but without anything changed in Adjust, had no
 * note of where the user's part of their history begins. Before any photo is loaded. */
void looks_correct_areas(void);
/* Once for each library, after that: photos whose own tone mapping or turn was overwritten by the first
 * change, so that it could not be taken back later. */
void looks_correct_first(void);
/* Once for each library, after that: photos whose Highlights, Shadows, Whites and Blacks are from the
 * first version, and those with a film and the other grain. What is stored for darktable has to be as
 * the view shows them now. */
void looks_correct_light(void);
/* All these photos: they have to be stored again, as their history may also have areas that were
 * switched off or taken away. g_free() them. */
dt_imgid_t *looks_again(int *count);
void looks_stored_again(dt_imgid_t id);

#endif

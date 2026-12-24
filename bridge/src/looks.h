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

#endif

/*
    What haze removal goes by, found piece by piece.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

#pragma once

#include "develop/develop.h"

/* Haze removal looks for the haziest part of the whole photo: the color there is the color of
 * the haze, and tells how far one can see. darktable does that in one go, which at full size
 * can take two seconds, and nothing can be shown meanwhile. Here the photo is looked through
 * in pieces that take a few hundredths of a second each. */
typedef struct haze_search_t haze_search_t;

/* For this haze removal, in what is kept of the photo, as in an export. The longer side of
 * that is taken with this many pixels, or as many as there are. One module can be left out.
 * NULL if there is nothing to search. */
haze_search_t *haze_begin(dt_develop_t *dev, dt_iop_module_t *haze, int size, const dt_iop_module_t *without);

/* The next piece. FALSE if it was interrupted, then the same one is next. */
gboolean haze_step(haze_search_t *s);
gboolean haze_is_done(const haze_search_t *s);
float haze_part_done(const haze_search_t *s); // 0 to 1

/* the color, and how far one can see, as our patch 0004 wants them; FALSE if not all is done */
gboolean haze_found(haze_search_t *s, float found[4]);

void haze_end(haze_search_t *s); // can be NULL

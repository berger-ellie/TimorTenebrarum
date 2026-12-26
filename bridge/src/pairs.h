/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * A camera can write two files with one press of the shutter: a raw file, and a HEIF with the
 * same name. For the user they are one photo, which is the raw file. The library knows the HEIF
 * too, so that it follows a new name, but the program doesn't show it.
 *
 * The table main.timor_pairs has the HEIFs that belong to a raw file. library.c decides which.
 */

#ifndef TIMOR_PAIRS_H
#define TIMOR_PAIRS_H

#include "common/image.h"

/* By their names. */
gboolean pairs_is_raw(const char *name);
gboolean pairs_is_heif(const char *name);
/* Whether both names are the same but for the ending. */
gboolean pairs_same_name(const char *a, const char *b);

/* The table; false if it can't be made. */
gboolean pairs_begin(void);
/* All HEIFs in the library. */
GArray *pairs_heifs(void);
/* The raw files that were taken with a HEIF, or the HEIFs that were taken with a raw file: the same
 * folder, name and time. All versions, the first one first. Removed ones only if they are wanted. */
GArray *pairs_others(dt_imgid_t id, gboolean removed);
/* Whether the user has changed how the photo looks. */
gboolean pairs_is_edited(dt_imgid_t id);

gboolean pairs_has(dt_imgid_t heif);
gboolean pairs_set(dt_imgid_t heif, gboolean paired);

#endif

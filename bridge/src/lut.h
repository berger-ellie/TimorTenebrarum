/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* Looks from files of the user's, of which the engine keeps copies. */

#ifndef TIMOR_LUT_H
#define TIMOR_LUT_H

#include "timor_bridge.h"

#include <glib.h>

/* Check a file and put a copy into the folder; see tt_add_lut(). */
const char *lut_add(const char *folder, const char *path, char name[TT_NAME]);
/* Whether the copy is still there. */
gboolean lut_exists(const char *folder, const char *name);
/* The copies there are, by their own names from 0 on. */
gboolean lut_at(const char *folder, const int number, char name[TT_NAME]);
/* A name that lut_add() can't have given becomes "". */
void lut_valid(char name[TT_NAME]);

#endif

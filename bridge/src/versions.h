/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* Several versions of a photo: entries in the library with the same file. */

#ifndef TIMOR_VERSIONS_H
#define TIMOR_VERSIONS_H

#include "common/image.h"

/* This photo and all others with its file, also removed ones, the first version first.
 * dt_imgid_t; g_array_free() it. */
GArray *versions_of(dt_imgid_t id);
GArray *versions_of_file(const char *path);

#endif

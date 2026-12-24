/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* Between the bridge's own files; see timor_bridge.h for the interface. */

#ifndef TIMOR_BORDER_H
#define TIMOR_BORDER_H

#include "timor_bridge.h"

#include <stddef.h>

/* The photo in the middle of a picture of this color, to be freed with free(), or NULL if
 * there is not enough memory. bytes: of one pixel. The layout is widened if the photo is
 * larger than it. */
void *border_around(const void *pixels, int width, int height, size_t bytes, const void *color, tt_layout *layout);

#endif

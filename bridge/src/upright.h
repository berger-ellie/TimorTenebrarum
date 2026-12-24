/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* Straightening a photo by the lines in it. */

#ifndef TIMOR_UPRIGHT_H
#define TIMOR_UPRIGHT_H

#include "timor_bridge.h"

#include <glib.h>

/* What TT_STRAIGHTEN, TT_VERTICAL and TT_HORIZONTAL have to be for the lines in the photo to
 * be upright and level. The picture has 4 numbers a pixel and is as the file lies, before
 * anything is straightened. FALSE if there are not enough lines to go by. */
gboolean upright_find(const tt_sheet *sheet, const tt_adjust *values, const float *pixels, int width, int height,
                      float *straighten, float *vertical, float *horizontal);

#endif

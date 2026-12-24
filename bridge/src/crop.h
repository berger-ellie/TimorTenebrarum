/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* Crop, straighten, perspective and turning, as numbers only. */

#ifndef TIMOR_CROP_H
#define TIMOR_CROP_H

#include "timor_bridge.h"

#include <glib.h>

/* What two turns do one after the other, in darktable's bits. */
int crop_turned(int first, int then);

/* The three as darktable's module for them wants them, which works on the photo as it
 * lies in its file. */
void crop_straighten(const tt_sheet *sheet, const tt_adjust *values, double *rotation, double *vertical, double *horizontal);

/* Where places in the file's picture are in the whole, as it is with these values. */
void crop_to_whole(const tt_sheet *sheet, const tt_adjust *values, double (*places)[2], int count);

#endif

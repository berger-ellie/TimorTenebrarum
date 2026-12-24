/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* Brushes, gradients and shapes as pictures, which darktable gets instead of forms of
 * its own (our patch 0005): then a mask costs the same however much was painted, and
 * its edge is as soft in the export as in the view. */

#ifndef TIMOR_MASKS_H
#define TIMOR_MASKS_H

#include "timor_bridge.h"

#include <glib.h>

/* what a picture is made from: some of an area's masks, one after the other */
typedef struct masks_of_t
{
  const tt_mask *masks;
  int count;
  float feather;
  float width, height; // of the photo, where the longer one is 1
} masks_of_t;

/* 0 to 65535 for each pixel, over the whole photo as the camera recorded it */
typedef struct masks_picture_t { const uint16_t *pixels; int width, height; } masks_picture_t;

/* Whether it is selected by where it is, and not by its color. */
gboolean masks_is_drawn(const tt_mask *mask);

/* The same masks have the same name, and others another. coarse is for a drag. */
#define MASKS_NAME 64
void masks_name(const masks_of_t *of, gboolean coarse, char name[MASKS_NAME]);

/* The picture with this name, to be given back with masks_release(); it is made if of is not NULL
 * and it is not there. Any thread. */
masks_picture_t masks_get(const char *name, const masks_of_t *of);
void masks_release(const uint16_t *pixels);

/* Without numbers that make no sense. Those of strokes and shapes have to be the caller's
 * own copy. */
void masks_valid(tt_mask *mask, float *numbers);

void masks_end(void); // what is kept for the next one

#endif

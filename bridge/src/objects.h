/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* Selecting things by clicking on them, with darktable's part for that and the model
 * "Segment Anything 2.1" (see object-data.sh). What was found is kept as a picture, so that
 * a photo looks the same later, and in an export, without asking the model again. */

#ifndef TIMOR_OBJECTS_H
#define TIMOR_OBJECTS_H

#include "timor_bridge.h"

#include <glib.h>

#define OBJECTS_SIZE 2048 // the longer side of the picture for the model

/* folder: where the models are. The answers go to callbacks->object, on a thread of their own. */
void objects_begin(const char *folder, const tt_callbacks *callbacks, void *context);
void objects_end(void);
void objects_wait(void); // until everything is answered

/* ---- finding */

/* The photo as the model should see it. */
typedef struct objects_photo_t
{
  int32_t id;
  float *pixels;       // 4 for each, linear Rec. 2020; for g_free()
  int width, height;
  float place[4];      // which part of the whole it is, from x, y to x, y, as masks count
  int turned;          // how it has to be turned, a dt_image_orientation_t
} objects_photo_t;

/* clicks: as tt_find_object(). Returns FALSE if the photo is not known (any more) and has
 * to be given to objects_look(), which owns its pixels from then on. */
gboolean objects_find(int32_t photo, const float *clicks, int count);
void objects_look(const objects_photo_t *photo, const float *clicks, int count);

/* ---- what was found */

/* Into a picture that many pixels large, where scale of them are 1; nothing if there is no
 * such object. Any thread, as all of these. */
void objects_draw(const char *name, int width, int height, float scale, float *out);

/* As a line of text, after a new line, and from one: whether it was one. */
void objects_as_text(const char *name, GString *text);
gboolean objects_from_line(const char *line);

#endif

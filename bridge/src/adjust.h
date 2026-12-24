/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* From the controls the user sees to the settings of darktable's modules. */

#ifndef TIMOR_ADJUST_H
#define TIMOR_ADJUST_H

#include "timor_bridge.h"

#include "develop/develop.h"
#include "develop/imageop.h"

typedef struct adjust_t adjust_t; // one photo's

/* For a photo that was just loaded: adds the user's changes from the library to
 * darktable's modules. Only once for each dev. */
adjust_t *adjust_begin(dt_develop_t *dev);
void adjust_end(adjust_t *a);

const tt_adjust *adjust_start(const adjust_t *a);  // changes nothing
const tt_adjust *adjust_stored(const adjust_t *a); // as the library has it

/* Write the values into the modules; returns whether that changed anything. */
gboolean adjust_apply(adjust_t *a, const tt_adjust *values);

/* Everything into the library, in one step: the values and the photo's history,
 * without what only the view uses. Returns what went wrong, or NULL. */
const char *adjust_store(adjust_t *a, const tt_adjust *values, gboolean *edited);

/* The module a control changes. */
const char *adjust_module(const adjust_t *a, const tt_adjust *values, tt_control control);

/* What a slider in darktable's own darkroom does with a new value. basis is how
 * many entries at the beginning of the history have to stay as they are. */
void adjust_commit(dt_develop_t *dev, dt_iop_module_t *m, int basis);
int adjust_basis(const adjust_t *a);

/* The light in which a pixel, or a sum of pixels, would be neutral. rgb is linear,
 * with BT.2020 primaries. */
gboolean adjust_light_of(dt_develop_t *dev, const float rgb[3], float *x, float *y);
/* The light in a picture of 4 floats a pixel, from its brighter parts. */
gboolean adjust_find_light(dt_develop_t *dev, const float *rgb, int width, int height, float *x, float *y);

dt_iop_module_t *bridge_module(dt_develop_t *dev, const char *name);
/* The place of a parameter in params, or in the module's own if that is NULL. */
void *bridge_parameter(dt_iop_module_t *m, void *params, const char *name,
                       dt_introspection_type_t *type);
gboolean bridge_write(void *p, dt_introspection_type_t type, double value);

static inline void *bridge_copy(const void *memory, const size_t length)
{
  return memcpy(g_malloc(length), memory, length);
}

#endif

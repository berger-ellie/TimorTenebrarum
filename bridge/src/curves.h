/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/


/* The curves: what they look like, and what darktable's modules need to know. */

#ifndef TIMOR_CURVES_H
#define TIMOR_CURVES_H

#include "timor_bridge.h"

#include "develop/develop.h"

#define NODES 20 // as many as each of darktable's curves can have

/* Colors with less chroma (in CIE Lab) than the first are as good as gray and have no
 * hue; from the second on the hue curves have all of their effect. */
#define CURVES_GRAY 2.0f
#define CURVES_COLORFUL 12.0f
float curves_hue_counts(float chroma);

typedef struct nodes_t { int count; float x[NODES], y[NODES]; } nodes_t;

/* whether the curve changes anything */
gboolean curves_active(tt_curve which, const tt_shape *shape);
/* the same without what would not work: numbers that are none, or out of order */
void curves_valid(tt_curve which, tt_shape *shape);

/* The points for darktable's rgb curve, whose axes are light and end at 1, which is
 * scale times white here. The first function tells how large that must be for HDR. */
float curves_tone_scale(const tt_shape *shape);
void curves_tone_nodes(const tt_shape *shape, float scale, nodes_t *nodes);
/* The same for the curve that Whites and Blacks are, both from -100 to 100. */
float curves_ends_scale(float whites, float blacks);
void curves_ends_nodes(float whites, float blacks, float scale, nodes_t *nodes);
/* For its saturation curve and color zones: 0.5 changes nothing. */
void curves_color_nodes(tt_curve which, const tt_shape *shape, float softness, nodes_t *nodes);

/* Where the pixels of a picture lie on a curve's axis, and how often each place
 * is used. rgb has 4 floats a pixel, linear and BT.2020; white is 1 / scale. mask is
 * how much each pixel counts for that, or NULL if all of them do. */
void curves_find_places(dt_develop_t *dev, tt_curve which, int preserve, const float *rgb, size_t count, const uint8_t *mask,
                        float scale, float top, float *places, float *histogram);

/* a picked color in the terms of darktable's parametric masks */
gboolean curves_find_color(dt_develop_t *dev, const float rgb[3], float *hue, float *chroma, float *lightness);

#endif

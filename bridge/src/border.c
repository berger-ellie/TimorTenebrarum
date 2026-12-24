/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * The size of an exported picture, and the border around it. darktable has a module for
 * borders, but its size is a part of the picture's, so that no edge comes out as asked for,
 * and its color goes through the rest of the photo's edits.
 */

#include "border.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define SAME 1e-6 // of a pixel
#define WIDEST 10.0 // times as long as high

static double _least(const double a, const double b) { return a < b ? a : b; }
static double _most(const double a, const double b) { return a > b ? a : b; }

/* darktable drops what is left of a pixel, and 2048 / width * width may be a hair less than
 * 2048. Only then the scale gets larger, and by as little as there is: where the photo's
 * size is a simple multiple of the picture's, places lie right between two pixels, and any
 * more would take the other one there than darktable-cli does. */
static double _whole(double scale, const double side)
{
  const double pixels = round(scale * side);
  if(fabs(scale * side - pixels) < SAME)
    while(floor(scale * side) < pixels) scale = nextafter(scale, INFINITY);
  return scale;
}

tt_layout tt_lay_out(const tt_recipe *r, const int32_t width, const int32_t height)
{
  const double w = _most(width, 1), h = _most(height, 1);
  const double around = r->border == TT_NO_BORDER ? 0.0 : _least(_most(r->border_width, 0.0), 100.0) / 100.0 * _least(w, h);
  double box_w = _most(r->width, 1), box_h = _most(r->height, 1), shape = 0.0;
  if(r->border == TT_SHAPED_BORDER && r->shape_width > 0.0f && r->shape_height > 0.0f)
  {
    shape = _least(_most((double)r->shape_width / r->shape_height, 1.0 / WIDEST), WIDEST);
    if(r->turn && w != h && shape != 1.0 && (w > h) != (shape > 1.0))
    {
      shape = 1.0 / shape;
      const double old = box_w;
      box_w = box_h;
      box_h = old;
    }
  }

  // the whole picture around a photo in full size, and how much smaller it has to be
  double whole_w = w + 2.0 * around, whole_h = h + 2.0 * around, scale = 1.0;
  if(shape > 0.0)
  {
    if(whole_w < whole_h * shape) whole_w = whole_h * shape;
    else whole_h = whole_w / shape;
  }
  switch(r->size)
  {
    case TT_LONG_EDGE:  scale = _most(r->width, 1) / _most(whole_w, whole_h); break;
    case TT_SHORT_EDGE: scale = _most(r->width, 1) / _least(whole_w, whole_h); break;
    case TT_FIT_WITHIN: scale = _least(box_w / whole_w, box_h / whole_h); break;
    case TT_PERCENT:    scale = r->percent / 100.0; break;
    default: break;
  }
  // or it has this size already
  if(scale > 1.0 && (!r->enlarge || (scale - 1.0) * _most(w, h) < 1.0)) scale = 1.0;

  // whole pixels from here on; the photo gets what the border leaves
  tt_layout l = { .border = (int32_t)(around * scale + 1e-6), .scale = scale };
  const double both = 2.0 * l.border;
  if(shape > 0.0)
  {
    l.width = (int32_t)_most(round(whole_w * scale), both + 1.0);
    l.height = (int32_t)_most(round(whole_h * scale), both + 1.0);
  }
  if(scale != 1.0)
  {
    if(shape > 0.0) l.scale = _least((l.width - both) / w, (l.height - both) / h);
    else switch(r->size)
    {
      case TT_LONG_EDGE:  l.scale = _most(r->width - both, 1.0) / _most(w, h); break;
      case TT_SHORT_EDGE: l.scale = _most(r->width - both, 1.0) / _least(w, h); break;
      case TT_FIT_WITHIN: l.scale = _least(_most(box_w - both, 1.0) / w, _most(box_h - both, 1.0) / h); break;
      default: l.scale = scale; break;
    }
    l.scale = _most(l.scale, 1.0 / _least(w, h)); // at least a pixel
    l.scale = _whole(_whole(l.scale, w), h);
    if(scale < 1.0) l.scale = _least(l.scale, 1.0);
  }
  if(shape <= 0.0)
  {
    l.width = (int32_t)(floor(l.scale * w) + both);
    l.height = (int32_t)(floor(l.scale * h) + both);
  }
  return l;
}

void *border_around(const void *pixels, const int width, const int height, const size_t bytes, const void *color,
                    tt_layout *l)
{
  if(l->width < width) l->width = width;
  if(l->height < height) l->height = height;
  const size_t length = l->width * bytes, inner = width * bytes;
  const int left = (l->width - width) / 2, top = (l->height - height) / 2;
  void *whole = NULL;
  if(posix_memalign(&whole, 64, length * l->height)) return NULL;

  // Without a border the photo may miss the shape by a pixel, because edges are whole
  // pixels. A line of the border's color would look like a mistake: repeat the photo's edge.
  const bool nearly = !l->border && l->width - width <= 2 && l->height - height <= 2;
  char *row = whole;
  for(int y = 0; y < l->height; y++, row += length)
  {
    int from = y - top;
    if(nearly) from = from < 0 ? 0 : from >= height ? height - 1 : from;
    const bool inside = from >= 0 && from < height;
    const char *photo = inside ? (const char *)pixels + inner * from : NULL;
    for(int x = 0; x < l->width; x++)
    {
      if(inside && x == left) x += width;
      if(x >= l->width) break;
      const void *one = nearly ? photo + (x < left ? 0 : inner - bytes) : color;
      memcpy(row + x * bytes, one, bytes);
    }
    if(inside) memcpy(row + left * bytes, photo, inner);
  }
  return whole;
}

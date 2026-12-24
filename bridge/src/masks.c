/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * Every mask is a layer with a number from 0 to 1 for each pixel, and an area's layers
 * become one picture: adding is 1 - (1 - a)(1 - b), so that soft edges that meet leave no
 * crease, intersecting is a b, and subtracting a (1 - b).
 *
 * A picture has as many pixels as its sharpest edge needs. The largest are half as
 * wide as the photo of a 46 megapixel camera, whose edges are not sharper than
 * that at the borders of things.
 */

#include "masks.h"
#include "objects.h"

#include "common/darktable.h"
#include "common/math.h"

#include <math.h>
#include <pthread.h>

#define LARGEST 4096
#define LARGEST_COARSE 2048 // in a drag, as wide as the view about
#define SMALLEST 512
#define PIXELS_FOR_AN_EDGE 48.0f
// how much memory pictures may take that nobody uses at the moment
#define KEPT_BYTES ((size_t)160 << 20)
// the softest edge that Feather makes, as the sigma of a blur
#define SOFTEST 0.03f

gboolean masks_is_drawn(const tt_mask *mask)
{
  return mask->kind >= TT_BRUSH && mask->kind <= TT_OBJECT;
}

static float _finite(const float v, const float low, const float high, const float otherwise)
{
  return isfinite(v) ? CLAMP(v, low, high) : otherwise;
}

void masks_valid(tt_mask *m, float *numbers)
{
  // a gradient may begin far outside the photo, but not where numbers lose their precision
  for(int k = 0; k < 8; k++) m->values[k] = _finite(m->values[k], -1000.0f, 1000.0f, 0.0f);
  m->use = CLAMP(m->use, TT_ADD, TT_INTERSECT);
  m->object[TT_NAME - 1] = '\0';
  if(m->kind == TT_RADIAL)
    for(int k = 2; k < 4; k++) m->values[k] = CLAMP(m->values[k], 1e-4f, 100.0f);
  if(m->kind != TT_BRUSH && m->kind != TT_SHAPE && m->kind != TT_OBJECT) m->count = 0;
  m->count = numbers ? MAX(m->count, 0) : 0;
  for(int k = 0; k < m->count; k++) numbers[k] = _finite(numbers[k], -1e7f, 1e7f, 0.0f);
  int end = 0;
  while(m->kind == TT_BRUSH && end + TT_STROKE <= m->count)
  {
    float *stroke = numbers + end;
    const int points = CLAMP((int)stroke[4], 0, (m->count - end - TT_STROKE) / 2);
    stroke[0] = stroke[0] != 0.0f;
    stroke[1] = CLAMP(stroke[1], 1e-4f, 1.0f);
    stroke[2] = CLAMP(stroke[2], 0.0f, 1.0f);
    stroke[3] = CLAMP(stroke[3], 0.0f, 1.0f);
    stroke[4] = points;
    end += TT_STROKE + 2 * points;
  }
  if(m->kind == TT_BRUSH) m->count = end;
  if(m->kind == TT_SHAPE) m->count &= ~1;
  if(m->kind == TT_OBJECT) m->count -= m->count % 3;
  m->numbers = m->count ? numbers : NULL;
}

/* ------------------------------------------------------------- one layer */

static float _smooth(const float t)
{
  const float x = CLAMP(t, 0.0f, 1.0f);
  return x * x * (3.0f - 2.0f * x);
}

static float _sigma(const float feather)
{
  return SOFTEST * (feather / 100.0f) * (feather / 100.0f);
}

/* scale: how many pixels 1 is */
static void _linear(const float *v, const int width, const int height, const float scale, float *out)
{
  const float dx = v[2] - v[0], dy = v[3] - v[1], length = hypotf(dx, dy);
  // never sharper than a pixel
  const float reach = fmaxf(length, 1.0f / scale), nx = length > 0.0f ? dx / length : 1.0f, ny = length > 0.0f ? dy / length : 0.0f;
  DT_OMP_FOR()
  for(int y = 0; y < height; y++)
    for(int x = 0; x < width; x++)
    {
      const float along = ((x + 0.5f) / scale - v[0]) * nx + ((y + 0.5f) / scale - v[1]) * ny;
      out[(size_t)y * width + x] = 1.0f - _smooth(along / reach);
    }
}

static void _radial(const float *v, const float feather, const int width, const int height, const float scale, float *out)
{
  const float turned = v[4] * M_PI_F / 180.0f, c = cosf(turned), s = sinf(turned);
  const float fade = fmaxf(feather / 100.0f, 1.0f / (scale * fminf(v[2], v[3])));
  DT_OMP_FOR()
  for(int y = 0; y < height; y++)
    for(int x = 0; x < width; x++)
    {
      const float dx = (x + 0.5f) / scale - v[0], dy = (y + 0.5f) / scale - v[1];
      const float a = (dx * c + dy * s) / v[2], b = (dy * c - dx * s) / v[3];
      out[(size_t)y * width + x] = _smooth((1.0f - sqrtf(a * a + b * b)) / fade);
    }
}

/* The brush as it moves along the points, on what was painted before. */
static void _stroke(const float *stroke, const int width, const int height, const float scale, float *out)
{
  const float *at = stroke + TT_STROKE, radius = stroke[1] * scale, strength = stroke[3];
  const int points = stroke[4];
  if(points < 1 || strength <= 0.0f) return;
  float *way = g_malloc(sizeof(float) * 2 * points);
  int count = 0;
  float left = FLT_MAX, right = -FLT_MAX, top = FLT_MAX, bottom = -FLT_MAX;
  for(int k = 0; k < points; k++)
  {
    const float x = at[2 * k] * scale, y = at[2 * k + 1] * scale;
    // the mouse tells more places than the shape of the stroke needs
    if(count && k + 1 < points && hypotf(x - way[2 * count - 2], y - way[2 * count - 1]) < fmaxf(0.5f, 0.08f * radius)) continue;
    way[2 * count] = x;
    way[2 * count + 1] = y;
    count++;
    left = fminf(left, x);
    right = fmaxf(right, x);
    top = fminf(top, y);
    bottom = fmaxf(bottom, y);
  }
  // the edge is never sharper than a pixel
  const float outer = fmaxf(radius, 0.5f) + (stroke[2] * radius < 1.0f ? 0.5f : 0.0f);
  const float inner = fminf(radius * (1.0f - stroke[2]), outer - 1.0f), fade = 1.0f / (outer - inner);
  const int x0 = CLAMP(floorf(left - outer), 0, width), x1 = CLAMP(ceilf(right + outer), 0, width);
  const int y0 = CLAMP(floorf(top - outer), 0, height), y1 = CLAMP(ceilf(bottom + outer), 0, height);

  if(x1 > x0 && y1 > y0)
  {
    DT_OMP_PRAGMA(parallel default(firstprivate))
    {
      // the square of how far away the stroke is from each pixel of a row
      float *far = g_malloc(sizeof(float) * (x1 - x0));
      DT_OMP_PRAGMA(for schedule(dynamic, 16))
      for(int y = y0; y < y1; y++)
      {
        const float py = y + 0.5f;
        for(int x = 0; x < x1 - x0; x++) far[x] = FLT_MAX;
        gboolean any = FALSE;
        for(int k = 0; k < MAX(count - 1, 1); k++)
        {
          const float *a = way + 2 * k, *b = count > 1 ? a + 2 : a;
          if(fminf(a[1], b[1]) - outer > py || fmaxf(a[1], b[1]) + outer < py) continue;
          const float bx = b[0] - a[0], by = b[1] - a[1], square = bx * bx + by * by;
          const float per = square > 0.0f ? 1.0f / square : 0.0f, ay = py - a[1];
          const int from = MAX(floorf(fminf(a[0], b[0]) - outer), x0), to = MIN(ceilf(fmaxf(a[0], b[0]) + outer), x1);
          any |= to > from;
          DT_OMP_SIMD()
          for(int x = from; x < to; x++)
          {
            const float ax = x + 0.5f - a[0];
            const float t = CLAMP((ax * bx + ay * by) * per, 0.0f, 1.0f);
            const float ex = ax - t * bx, ey = ay - t * by;
            far[x - x0] = fminf(far[x - x0], ex * ex + ey * ey);
          }
        }
        float *row = out + (size_t)y * width;
        for(int x = x0; any && x < x1; x++)
        {
          if(far[x - x0] >= outer * outer) continue;
          const float covers = strength * _smooth((outer - sqrtf(far[x - x0])) * fade);
          row[x] = stroke[0] ? row[x] * (1.0f - covers) : row[x] + covers - row[x] * covers;
        }
      }
      g_free(far);
    }
  }
  g_free(way);
}

/* While somebody paints, only the last stroke is new each time. */
static struct { pthread_mutex_t lock; dt_hash_t of; int width, height; uint16_t *pixels; } painted = { PTHREAD_MUTEX_INITIALIZER };

static void _forget_painted(void)
{
  g_free(painted.pixels);
  painted.pixels = NULL;
  painted.of = 0;
}

static void _brush(const tt_mask *m, const int width, const int height, const float scale, float *out)
{
  const size_t size = (size_t)width * height;
  int last = -1, before = -1;
  for(int k = 0; k < m->count; k += TT_STROKE + 2 * (int)m->numbers[k + 4])
  {
    before = last;
    last = k;
  }
  if(last < 0) return;
  // a picture of up to 22 MB for it does not pay for little
  const dt_hash_t of = before < 0 ? 0 : dt_hash(DT_INITHASH, m->numbers, sizeof(float) * last);
  pthread_mutex_lock(&painted.lock);
  const gboolean known = of && painted.pixels && painted.of == of && painted.width == width && painted.height == height;
  if(known)
  {
    const uint16_t *before_it = painted.pixels;
    DT_OMP_FOR()
    for(size_t k = 0; k < size; k++) out[k] = before_it[k] / 65535.0f;
  }
  pthread_mutex_unlock(&painted.lock);
  for(int k = 0; !known && k < last; k += TT_STROKE + 2 * (int)m->numbers[k + 4]) _stroke(m->numbers + k, width, height, scale, out);
  if(!known && of)
  {
    pthread_mutex_lock(&painted.lock);
    if(!painted.pixels || painted.width != width || painted.height != height)
    {
      _forget_painted();
      painted.pixels = g_malloc(sizeof(uint16_t) * size);
      painted.width = width;
      painted.height = height;
    }
    painted.of = of;
    uint16_t *keep = painted.pixels;
    DT_OMP_FOR()
    for(size_t k = 0; k < size; k++) keep[k] = out[k] * 65535.0f + 0.5f;
    pthread_mutex_unlock(&painted.lock);
  }
  _stroke(m->numbers + last, width, height, scale, out);
}

/* What is inside a line that ends where it began. Each piece of it writes how much of a
 * pixel lies to its right; added up along a row that is the inside. */
static void _shape(const tt_mask *m, const int width, const int height, const float scale, float *out)
{
  const int points = m->count / 2;
  if(points < 3) return;
  const size_t stride = width + 2;
  float *turns = g_malloc0(sizeof(float) * stride * height);
  for(int k = 0; k < points; k++)
  {
    const float *a = m->numbers + 2 * k, *b = m->numbers + 2 * ((k + 1) % points);
    float ax = a[0] * scale, ay = a[1] * scale, bx = b[0] * scale, by = b[1] * scale;
    if(ay == by) continue;
    const float sign = ay < by ? 1.0f : -1.0f;
    if(ay > by)
    {
      const float x = ax, y = ay;
      ax = bx; ay = by; bx = x; by = y;
    }
    const float slope = (bx - ax) / (by - ay);
    const int from = CLAMP(floorf(ay), 0, height), to = CLAMP(ceilf(by), 0, height);
    for(int y = from; y < to; y++)
    {
      const float upper = fmaxf(ay, y), lower = fminf(by, y + 1.0f), high = sign * (lower - upper);
      if(lower <= upper) continue;
      // outside to the left everything in the row is on its right
      const float x0 = CLAMP(ax + (upper - ay) * slope, 0.0f, (float)width), x1 = CLAMP(ax + (lower - ay) * slope, 0.0f, (float)width);
      const float left = fminf(x0, x1), right = fmaxf(x0, x1);
      float *row = turns + stride * y;
      const int first = left, last = MIN((int)ceilf(right), width);
      if(last <= first + 1)
      {
        const float middle = 0.5f * (left + right) - first;
        row[first] += high * (1.0f - middle);
        row[first + 1] += high * middle;
        continue;
      }
      // how much of each pixel is to the right of the line, as a difference to the one before it
      float covered = 0.0f;
      for(int x = first; x < last; x++)
      {
        const float in = fmaxf(left, x), end = fminf(right, x + 1.0f), part = (end - in) / (right - left);
        // the part of the line in this pixel, and what the pieces before it cover fully
        const float before = (in - left) / (right - left);
        const float now = before + part * (x + 1.0f - 0.5f * (in + end));
        row[x] += high * (now - covered);
        covered = now;
      }
      row[last] += high * (1.0f - covered);
    }
  }
  DT_OMP_FOR()
  for(int y = 0; y < height; y++)
  {
    float inside = 0.0f;
    for(int x = 0; x < width; x++)
    {
      inside += turns[stride * y + x];
      out[(size_t)y * width + x] = fminf(fabsf(inside), 1.0f);
    }
  }
  g_free(turns);
}

/* ---------------------------------------------------------------- feather */

#define LANES 16

/* one line of a box blur; what is beyond its ends is as the ends are */
static void _box(const float *in, float *out, const int length, const int radius)
{
  float sum[LANES];
  const float per = 1.0f / (2 * radius + 1);
  for(int l = 0; l < LANES; l++) sum[l] = in[l] * (radius + 1);
  for(int k = 1; k <= radius; k++)
    for(int l = 0; l < LANES; l++) sum[l] += in[LANES * MIN(k, length - 1) + l];
  for(int k = 0; k < length; k++)
  {
    const float *enters = in + LANES * MIN(k + radius + 1, length - 1), *leaves = in + LANES * MAX(k - radius, 0);
    for(int l = 0; l < LANES; l++)
    {
      out[LANES * k + l] = sum[l] * per;
      sum[l] += enters[l] - leaves[l];
    }
  }
}

/* Three of them are as good as a Gaussian. step and next: from one pixel of a line to the
 * next, and from one line to the next. */
static void _blur_lines(float *p, const int length, const int lines, const size_t step, const size_t next, const int radius)
{
  DT_OMP_PRAGMA(parallel default(firstprivate))
  {
    float *a = dt_alloc_align_float((size_t)LANES * length), *b = dt_alloc_align_float((size_t)LANES * length);
    DT_OMP_PRAGMA(for schedule(static))
    for(int line = 0; line < lines; line += LANES)
    {
      const int lanes = MIN(LANES, lines - line);
      memset(a, 0, sizeof(float) * LANES * length);
      for(int k = 0; k < length; k++)
        for(int l = 0; l < lanes; l++) a[LANES * k + l] = p[(line + l) * next + k * step];
      _box(a, b, length, radius);
      _box(b, a, length, radius);
      _box(a, b, length, radius);
      for(int k = 0; k < length; k++)
        for(int l = 0; l < lanes; l++) p[(line + l) * next + k * step] = CLAMP(b[LANES * k + l], 0.0f, 1.0f);
    }
    dt_free_align(a);
    dt_free_align(b);
  }
}

static void _blur(float *p, const int width, const int height, const float sigma)
{
  // a box has the variance r (r + 1) / 3
  const int radius = roundf((sqrtf(1.0f + 4.0f * sigma * sigma) - 1.0f) / 2.0f);
  if(radius < 1) return;
  _blur_lines(p, width, height, 1, width, radius);
  _blur_lines(p, height, width, width, 1, radius);
}

/* ------------------------------------------------------------- the picture */

/* how wide the narrowest edge is */
static float _sharpest(const masks_of_t *of)
{
  float least = 1.0f;
  const float blur = 3.0f * _sigma(of->feather);
  for(int k = 0; k < of->count; k++)
  {
    const tt_mask *m = &of->masks[k];
    const float *v = m->values;
    float edge = blur;
    if(m->kind == TT_LINEAR) edge = hypotf(v[2] - v[0], v[3] - v[1]);
    // more pixels than it has do not make it sharper
    if(m->kind == TT_OBJECT) edge = fmaxf(blur, PIXELS_FOR_AN_EDGE / OBJECTS_SIZE);
    if(m->kind == TT_RADIAL) edge = of->feather / 100.0f * fminf(v[2], v[3]);
    if(m->kind == TT_BRUSH)
      for(int s = 0; s < m->count; s += TT_STROKE + 2 * (int)m->numbers[s + 4])
        least = fminf(least, fmaxf(blur, m->numbers[s + 1] * m->numbers[s + 2]));
    else
      least = fminf(least, edge);
  }
  return least;
}

static int _size(const masks_of_t *of, const gboolean coarse)
{
  int size = SMALLEST;
  const float needs = PIXELS_FOR_AN_EDGE / fmaxf(_sharpest(of), 1e-4f);
  const int most = coarse ? LARGEST_COARSE : LARGEST;
  while(size < needs && size < most) size *= 2;
  return size;
}

void masks_name(const masks_of_t *of, const gboolean coarse, char name[MASKS_NAME])
{
  dt_hash_t hash = DT_INITHASH;
  hash = dt_hash(hash, &of->feather, sizeof(float));
  hash = dt_hash(hash, &of->width, sizeof(float));
  hash = dt_hash(hash, &of->height, sizeof(float));
  for(int k = 0; k < of->count; k++)
  {
    const tt_mask *m = &of->masks[k];
    const int32_t numbers[4] = { m->kind, k ? m->use : TT_ADD, m->inverted, m->count };
    hash = dt_hash(hash, numbers, sizeof(numbers));
    hash = dt_hash(hash, m->values, sizeof(m->values));
    hash = dt_hash(hash, m->numbers, sizeof(float) * m->count);
    hash = dt_hash(hash, m->object, strlen(m->object));
  }
  // the first number is for when they are drawn in another way one day
  snprintf(name, MASKS_NAME, "timor-1-%d-%016" G_GINT64_MODIFIER "x", _size(of, coarse), (guint64)hash);
}

static int _size_in(const char *name)
{
  const int size = g_str_has_prefix(name, "timor-1-") ? atoi(name + strlen("timor-1-")) : 0;
  return size >= SMALLEST && size <= LARGEST ? size : 0;
}

static masks_picture_t _picture(const masks_of_t *of, const int longest)
{
  const int width = CLAMP(roundf(longest * of->width), 1, longest), height = CLAMP(roundf(longest * of->height), 1, longest);
  const size_t size = (size_t)width * height;
  float *all = dt_alloc_align_float(size), *layer = of->count > 1 ? dt_alloc_align_float(size) : NULL;
  uint16_t *pixels = g_try_malloc(sizeof(uint16_t) * size);
  for(int k = 0; all && (layer || of->count == 1) && k < of->count; k++)
  {
    const tt_mask *m = &of->masks[k];
    float *out = k ? layer : all;
    memset(out, 0, sizeof(float) * size);
    switch(m->kind)
    {
      case TT_LINEAR: _linear(m->values, width, height, longest, out); break;
      case TT_RADIAL: _radial(m->values, of->feather, width, height, longest, out); break;
      case TT_BRUSH: _brush(m, width, height, longest, out); break;
      case TT_SHAPE: _shape(m, width, height, longest, out); break;
      case TT_OBJECT: objects_draw(m->object, width, height, longest, out); break;
      default: break;
    }
    if(m->kind != TT_LINEAR && m->kind != TT_RADIAL) _blur(out, width, height, _sigma(of->feather) * longest);
    const float from = m->inverted ? 1.0f : 0.0f, times = m->inverted ? -1.0f : 1.0f;
    const int use = k ? m->use : TT_ADD;
    if(!k && !m->inverted) continue;
    DT_OMP_FOR()
    for(size_t p = 0; p < size; p++)
    {
      const float b = from + times * out[p];
      if(!k) all[p] = b;
      else if(use == TT_ADD) all[p] += b - all[p] * b;
      else all[p] *= use == TT_SUBTRACT ? 1.0f - b : b;
    }
  }
  if(all && pixels)
  {
    DT_OMP_FOR()
    for(size_t p = 0; p < size; p++) pixels[p] = CLAMP(all[p], 0.0f, 1.0f) * 65535.0f + 0.5f;
  }
  else
    g_clear_pointer(&pixels, g_free);
  dt_free_align(all);
  dt_free_align(layer);
  return (masks_picture_t){ pixels, width, height };
}

/* ------------------------------------------------------------- those kept */

typedef struct _kept_t { char name[MASKS_NAME]; masks_picture_t picture; int users; } _kept_t;
static GQueue kept = G_QUEUE_INIT; // the last one used first
static pthread_mutex_t kept_lock = PTHREAD_MUTEX_INITIALIZER;

static size_t _bytes(const _kept_t *k)
{
  return sizeof(uint16_t) * k->picture.width * k->picture.height;
}

/* called with the lock held, as the next one */
static void _drop(const size_t most)
{
  size_t bytes = 0;
  for(GList *l = kept.head; l;)
  {
    GList *next = l->next;
    _kept_t *k = l->data;
    bytes += _bytes(k);
    if(bytes > most && !k->users)
    {
      bytes -= _bytes(k);
      g_free((void *)k->picture.pixels);
      g_free(k);
      g_queue_delete_link(&kept, l);
    }
    l = next;
  }
}

static masks_picture_t _find(const char *name)
{
  for(GList *l = kept.head; l; l = l->next)
  {
    _kept_t *k = l->data;
    if(strcmp(k->name, name)) continue;
    k->users++;
    g_queue_unlink(&kept, l);
    g_queue_push_head_link(&kept, l);
    return k->picture;
  }
  return (masks_picture_t){ NULL };
}

masks_picture_t masks_get(const char *name, const masks_of_t *of)
{
  pthread_mutex_lock(&kept_lock);
  masks_picture_t picture = _find(name);
  pthread_mutex_unlock(&kept_lock);
  const int size = _size_in(name);
  if(picture.pixels || !of || !size) return picture;
  masks_picture_t made = _picture(of, size);
  if(!made.pixels) return made;
  pthread_mutex_lock(&kept_lock);
  picture = _find(name); // somebody else may have been faster
  if(!picture.pixels)
  {
    _kept_t *k = g_malloc0(sizeof(_kept_t));
    g_strlcpy(k->name, name, sizeof(k->name));
    picture = k->picture = made;
    made.pixels = NULL;
    k->users = 1;
    g_queue_push_head(&kept, k);
    _drop(KEPT_BYTES);
  }
  pthread_mutex_unlock(&kept_lock);
  g_free((void *)made.pixels);
  return picture;
}

void masks_release(const uint16_t *pixels)
{
  if(!pixels) return;
  pthread_mutex_lock(&kept_lock);
  for(GList *l = kept.head; l; l = l->next)
    if(((_kept_t *)l->data)->picture.pixels == pixels) ((_kept_t *)l->data)->users--;
  pthread_mutex_unlock(&kept_lock);
}

void masks_end(void)
{
  pthread_mutex_lock(&kept_lock);
  _drop(0);
  pthread_mutex_unlock(&kept_lock);
  pthread_mutex_lock(&painted.lock);
  _forget_painted();
  pthread_mutex_unlock(&painted.lock);
}

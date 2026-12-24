/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/


#include "curves.h"

#include "common/chromatic_adaptation.h"
#include "common/colorspaces_inline_conversions.h"
#include "common/curve_tools.h"
#include "common/darktable_ucs_22_helpers.h"
#include "common/iop_profile.h"
#include "common/splines.h"

/* All curves are darktable's monotone splines: they have no bumps that the points do
 * not have. */
#define SPLINE 2 // MONOTONE_HERMITE

static gboolean _is_tone(const tt_curve which) { return which <= TT_CURVE_BLUE; }
static gboolean _is_hue(const tt_curve which) { return which >= TT_HUE_HUE && which <= TT_HUE_LUM; }
static float _top(const tt_curve which) { return _is_tone(which) ? TT_CURVE_TOP : 1.0f; }

/* between a value in an sRGB file and light, both beyond 1 as well */
float tt_curve_to_light(const float v)
{
  return v <= 0.04045f ? v / 12.92f : powf((v + 0.055f) / 1.055f, 2.4f);
}

float tt_curve_from_light(const float l)
{
  return l <= 0.0031308f ? l * 12.92f : 1.055f * powf(l, 1.0f / 2.4f) - 0.055f;
}

gboolean curves_active(const tt_curve which, const tt_shape *s)
{
  for(int k = 0; k < s->count; k++)
    if(s->y[k] != (which <= TT_CURVE_CHROMA ? s->x[k] : 0.0f)) return TRUE;
  // points that change nothing, but the outer ones cut something off
  return which <= TT_CURVE_BLUE && s->count > 0 && s->x[0] > 0.0f;
}

#define APART 0.002f

void curves_valid(const tt_curve which, tt_shape *s)
{
  const float low = which <= TT_CURVE_CHROMA ? 0.0f : -1.0f, high = _top(which);
  tt_shape good = { 0 };
  for(int k = 0; k < CLAMP(s->count, 0, TT_CURVE_POINTS); k++)
  {
    if(!isfinite(s->x[k]) || !isfinite(s->y[k])) continue;
    const float x = CLAMP(s->x[k], 0.0f, high);
    if(good.count && x < good.x[good.count - 1] + APART) continue;
    // the ends of the hue axis are one place
    if(_is_hue(which) && good.count && x > good.x[0] + 1.0f - APART) continue;
    good.x[good.count] = x;
    good.y[good.count++] = CLAMP(s->y[k], low, high);
  }
  *s = good;
}

/* ------------------------------------------------------------ as drawn */

static float _spline(const nodes_t *n, float *slopes, const float x)
{
  if(n->count == 1 || x <= n->x[0]) return n->y[0];
  if(x >= n->x[n->count - 1]) return n->y[n->count - 1];
  return interpolate_val(n->count, (float *)n->x, x, (float *)n->y, slopes, SPLINE);
}

static float _ring(const nodes_t *n, const float x)
{
  if(n->count == 1) return n->y[0];
  CurveAnchorPoint points[NODES];
  for(int k = 0; k < n->count; k++) points[k] = (CurveAnchorPoint){ .x = n->x[k], .y = n->y[k] };
  return interpolate_val_V2_periodic(n->count, points, x, SPLINE, 1.0f);
}

/* values of what goes through the points, at any places */
static void _through(const nodes_t *n, const gboolean ring, const float *x, const int count, float *y)
{
  if(ring)
  {
    for(int k = 0; k < count; k++) y[k] = _ring(n, x[k]);
    return;
  }
  float *slopes = n->count > 1 ? interpolate_set(n->count, (float *)n->x, (float *)n->y, SPLINE) : NULL;
  for(int k = 0; k < count; k++) y[k] = _spline(n, slopes, x[k]);
  free(slopes);
}

static nodes_t _as_nodes(const tt_shape *s)
{
  nodes_t n = { .count = s->count };
  memcpy(n.x, s->x, s->count * sizeof(float));
  memcpy(n.y, s->y, s->count * sizeof(float));
  return n;
}

/* Softness makes every bump wider without making it lower: a blur, then as high as
 * it was. */
#define FINE 512
static void _soft(const tt_curve which, const tt_shape *s, const float softness, float *values)
{
  const nodes_t n = _as_nodes(s);
  const gboolean ring = _is_hue(which);
  float x[FINE], sharp[FINE], before = 0.0f, after = 0.0f;
  for(int k = 0; k < FINE; k++) x[k] = k / (float)(ring ? FINE : FINE - 1);
  _through(&n, ring, x, FINE, sharp);
  const float width = CLAMP(softness, 0.0f, 100.0f) / 100.0f * 0.09f * FINE; // 32 degrees at 100
  const int reach = ceilf(3.0f * width);
  if(reach < 1)
  {
    memcpy(values, sharp, sizeof(sharp));
    return;
  }
  for(int k = 0; k < FINE; k++)
  {
    float sum = 0.0f, weights = 0.0f;
    for(int d = -reach; d <= reach; d++)
    {
      const float w = expf(-0.5f * d * d / (width * width));
      const int at = ring ? (k + d + 4 * FINE) % FINE : CLAMP(k + d, 0, FINE - 1);
      sum += w * sharp[at];
      weights += w;
    }
    values[k] = sum / weights;
    before = fmaxf(before, fabsf(sharp[k]));
    after = fmaxf(after, fabsf(values[k]));
  }
  const float higher = after > 1e-6f ? fminf(before / after, 4.0f) : 1.0f;
  for(int k = 0; k < FINE; k++) values[k] = CLAMP(values[k] * higher, -1.0f, 1.0f);
}

static float _of_table(const float *values, const gboolean ring, const float x)
{
  const float at = ring ? (x - floorf(x)) * FINE : CLAMP(x, 0.0f, 1.0f) * (FINE - 1);
  const int k = MIN((int)at, FINE - 1), next = ring ? (k + 1) % FINE : MIN(k + 1, FINE - 1);
  return values[k] + (at - k) * (values[next] - values[k]);
}

static void _tone(const tt_shape *s, const float *x, const int count, float *y)
{
  const nodes_t n = _as_nodes(s);
  _through(&n, FALSE, x, count, y);
  // above the last point: as much brighter as that is
  const float last = s->x[s->count - 1];
  const float more = tt_curve_to_light(s->y[s->count - 1]) / fmaxf(tt_curve_to_light(last), 1e-6f);
  for(int k = 0; k < count; k++)
    if(x[k] > last) y[k] = tt_curve_from_light(more * tt_curve_to_light(x[k]));
}

void tt_curve_values(const tt_curve which, const tt_shape *shape, const float softness,
                     const float from, const float to, const int32_t count, float *y)
{
  tt_shape s = *shape;
  curves_valid(which, &s);
  float *x = g_malloc(count * sizeof(float));
  for(int k = 0; k < count; k++) x[k] = from + (to - from) * k / MAX(count - 1, 1);
  if(!s.count)
    for(int k = 0; k < count; k++) y[k] = which <= TT_CURVE_CHROMA ? x[k] : 0.0f;
  else if(_is_tone(which))
    _tone(&s, x, count, y);
  else if(which == TT_CURVE_CHROMA)
  {
    const nodes_t n = _as_nodes(&s);
    _through(&n, FALSE, x, count, y);
    // darktable goes up to twice as colorful
    for(int k = 0; k < count; k++) y[k] = fminf(y[k], 2.0f * x[k]);
  }
  else
  {
    float table[FINE];
    _soft(which, &s, softness, table);
    for(int k = 0; k < count; k++) y[k] = _of_table(table, _is_hue(which), x[k]);
  }
  g_free(x);
}

/* -------------------------------------------------------- for darktable */

/* Points for a spline that comes as close as possible to the values wanted at many
 * places. nodes holds the first ones; then follows the place where it is most wrong,
 * and so on. wrong() says how much a difference counts there. */
static void _fit(nodes_t *n, const gboolean ring, const float *x, const float *wanted, const float *counts,
                 const int count, const float enough)
{
  float *y = g_malloc(count * sizeof(float));
  while(n->count < NODES)
  {
    _through(n, ring, x, count, y);
    int at = -1;
    float most = enough;
    for(int k = 0; k < count; k++)
    {
      const float wrong = fabsf(y[k] - wanted[k]) * counts[k];
      if(wrong <= most) continue;
      gboolean room = TRUE;
      for(int i = 0; i < n->count && room; i++) room = fabsf(n->x[i] - x[k]) > 1e-5f;
      if(!room) continue;
      most = wrong;
      at = k;
    }
    if(at < 0) break;
    int i = n->count++;
    for(; i > 0 && n->x[i - 1] > x[at]; i--)
    {
      n->x[i] = n->x[i - 1];
      n->y[i] = n->y[i - 1];
    }
    n->x[i] = x[at];
    n->y[i] = wanted[at];
  }
  g_free(y);
}

#define PLACES 700

/* Above its last point darktable goes on with a power function through the last three
 * tenths. From the drawn curve's last point on everything gets brighter by the same
 * factor, so that is right as long as all of these three tenths are above it. */
float curves_tone_scale(const tt_shape *shape)
{
  const int last = shape->count - 1;
  float most = fmaxf(tt_curve_to_light(shape->x[last]), tt_curve_to_light(shape->y[last])) / 0.7f;
  for(int k = 0; k < last; k++) most = fmaxf(most, tt_curve_to_light(shape->y[k]));
  return exp2f(ceilf(log2f(fmaxf(most, 1.0f))));
}

/* a curve as it is drawn, and where it has corners; from the last one on everything
 * gets brighter by the same factor */
typedef struct drawn_t
{
  void (*values)(const void *of, const float *x, int count, float *y);
  const void *of;
  int count;
  float corners[4];
} drawn_t;

static void _nodes_of(const drawn_t *d, const float scale, nodes_t *n)
{
  // even steps as the eye sees them, and light for darktable
  float at[PLACES], value[PLACES], x[PLACES], y[PLACES], counts[PLACES];
  // it can't go above scale, so it ends where it gets there
  float at_last;
  d->values(d->of, &d->corners[d->count - 1], 1, &at_last);
  const float last = tt_curve_to_light(d->corners[d->count - 1]);
  const float more = tt_curve_to_light(at_last) / fmaxf(last, 1e-6f);
  const float end = scale > 1.0f ? scale / fmaxf(more, 1.0f) : 1.0f;
  const float top = tt_curve_from_light(end);
  for(int k = 0; k < PLACES; k++) at[k] = top * k / (PLACES - 1);
  d->values(d->of, at, PLACES, value);
  for(int k = 0; k < PLACES; k++)
  {
    x[k] = tt_curve_to_light(at[k]) / scale;
    y[k] = CLAMP(tt_curve_to_light(value[k]) / scale, 0.0f, 1.0f);
    // a step of light is seen better in the dark
    const float light = fmaxf(y[k] * scale, 1e-4f);
    counts[k] = scale * (tt_curve_from_light(light * 1.01f) - tt_curve_from_light(light)) / (light * 0.01f);
  }
  x[PLACES - 1] = end / scale;
  *n = (nodes_t){ .count = 2, .x = { 0.0f, x[PLACES - 1] }, .y = { y[0], y[PLACES - 1] } };
  // where the curve has a corner it needs a point
  for(int c = 0; c < d->count; c++)
  {
    const float l = tt_curve_to_light(d->corners[c]) / scale;
    if(l <= n->x[n->count - 2] + 1e-5f || l >= n->x[n->count - 1] - 1e-5f) continue;
    float v;
    d->values(d->of, &d->corners[c], 1, &v);
    n->x[n->count] = n->x[n->count - 1];
    n->y[n->count] = n->y[n->count - 1];
    n->x[n->count - 1] = l;
    n->y[n->count - 1] = CLAMP(tt_curve_to_light(v) / scale, 0.0f, 1.0f);
    n->count++;
  }
  _fit(n, FALSE, x, y, counts, PLACES, 0.0002f);
}

static void _tone_values(const void *of, const float *x, const int count, float *y)
{
  _tone(of, x, count, y);
}

void curves_tone_nodes(const tt_shape *shape, const float scale, nodes_t *n)
{
  _nodes_of(&(drawn_t){ _tone_values, shape, 2, { shape->x[0], shape->x[shape->count - 1] } }, scale, n);
}

/* ------------------------------------------------------ whites and blacks */

/* Both move an end of the finished picture, from 0 for black to 1 for white in even
 * steps as the eye sees them, and leave middle gray alone:
 *
 *   Whites  from 0.5 on, and most at white. At 100 white is where 0.86 was, at
 *           -100 white is a gray of 0.82. What is brighter than white in HDR gets
 *           brighter or darker by the same factor as white.
 *   Blacks  up to 0.5. At -100 all below 0.11 is black. At 100 the most is at
 *           0.125, which becomes 0.265, but black stays black.
 *
 * In stops, as Highlights and Shadows are, the same change could hardly be seen:
 * a tone mapping has already pressed the ends together. */
#define MIDDLE 0.5f
#define WHITER 0.22f
#define LESS_WHITE 0.18f
#define BLACKER 0.16f
#define LESS_BLACK 0.14f

static float _end_of(const float whites, const float blacks, const float x)
{
  const float dark = fmaxf(1.0f - x / MIDDLE, 0.0f), bright = CLAMP(x / MIDDLE - 1.0f, 0.0f, 1.0f);
  // x * dark ^ 3 is largest at a quarter of the way
  const float lifted = x * dark * dark * dark / (0.25f * MIDDLE * 0.421875f);
  const float y = x + (blacks > 0.0f ? blacks * LESS_BLACK * lifted : blacks * BLACKER * dark * sqrtf(dark))
    + whites * (whites > 0.0f ? WHITER : LESS_WHITE) * bright * sqrtf(bright);
  return fmaxf(y, 0.0f);
}

static void _ends_values(const void *of, const float *x, const int count, float *y)
{
  const float whites = ((const float *)of)[0] / 100.0f, blacks = ((const float *)of)[1] / 100.0f;
  const float more = tt_curve_to_light(_end_of(whites, blacks, 1.0f));
  for(int k = 0; k < count; k++)
    y[k] = x[k] > 1.0f ? tt_curve_from_light(more * tt_curve_to_light(x[k])) : _end_of(whites, blacks, x[k]);
}

float curves_ends_scale(const float whites, const float blacks)
{
  // see curves_tone_scale()
  const float most = fmaxf(1.0f, tt_curve_to_light(_end_of(whites / 100.0f, blacks / 100.0f, 1.0f))) / 0.7f;
  return exp2f(ceilf(log2f(most)));
}

void curves_ends_nodes(const float whites, const float blacks, const float scale, nodes_t *n)
{
  const float of[2] = { whites, blacks };
  drawn_t d = { _ends_values, of, 0, { 0.0f } };
  // where black ends, and where white begins without HDR
  float low = 0.0f, high = 1.0f;
  for(int k = 0; k < 20 && blacks < 0.0f; k++)
  {
    const float x = 0.5f * (low + high);
    if(_end_of(0.0f, blacks / 100.0f, x) > 0.0f) high = x; else low = x;
  }
  if(blacks < 0.0f) d.corners[d.count++] = high;
  low = MIDDLE;
  high = 1.0f;
  for(int k = 0; k < 20 && whites > 0.0f; k++)
  {
    const float x = 0.5f * (low + high);
    if(_end_of(whites / 100.0f, 0.0f, x) < 1.0f) low = x; else high = x;
  }
  if(whites > 0.0f && scale <= 1.0f) d.corners[d.count++] = high;
  d.corners[d.count++] = 1.0f;
  _nodes_of(&d, scale, n);
}

/* what a value from -1 to 1 is for the module */
static float _amount(const tt_curve which, const float y)
{
  switch(which)
  {
    case TT_HUE_HUE: case TT_HUE_LUM: return 0.5f + 0.25f * y; // of a turn, of 4 stops
    case TT_SAT_LUM: return 0.5f + 0.35f * y;
    default: return 0.5f + 0.5f * y;
  }
}

void curves_color_nodes(const tt_curve which, const tt_shape *shape, const float softness, nodes_t *n)
{
  float x[FINE], y[FINE], counts[FINE];
  const gboolean ring = _is_hue(which);
  if(which == TT_CURVE_CHROMA)
  {
    for(int k = 0; k < FINE; k++) x[k] = fmaxf(k / (FINE - 1.0f), 1e-3f);
    const nodes_t drawn = _as_nodes(shape);
    _through(&drawn, FALSE, x, FINE, y);
    x[0] = 0.0f;
    for(int k = 0; k < FINE; k++)
    {
      y[k] = CLAMP(0.5f * y[k] / fmaxf(x[k], 1e-3f), 0.0f, 1.0f);
      counts[k] = fmaxf(x[k], 0.02f); // what is hardly colorful does not matter much
    }
    *n = (nodes_t){ .count = 2, .x = { 0.0f, 1.0f }, .y = { y[0], y[FINE - 1] } };
    _fit(n, FALSE, x, y, counts, FINE, 0.0003f);
    return;
  }
  if(softness <= 0.0f)
  {
    *n = _as_nodes(shape);
    for(int k = 0; k < n->count; k++) n->y[k] = _amount(which, n->y[k]);
  }
  else
  {
    _soft(which, shape, softness, y);
    for(int k = 0; k < FINE; k++)
    {
      x[k] = k / (float)(ring ? FINE : FINE - 1);
      y[k] = _amount(which, y[k]);
      counts[k] = 1.0f;
    }
    n->count = ring ? 4 : 2;
    for(int k = 0; k < n->count; k++)
    {
      const int at = ring ? k * FINE / 4 : k * (FINE - 1);
      n->x[k] = x[at];
      n->y[k] = y[at];
    }
    _fit(n, ring, x, y, counts, FINE, 0.0005f);
  }
  // darktable wants at least two
  if(n->count == 1)
  {
    n->count = 2;
    n->x[1] = n->x[0] < 0.5f ? n->x[0] + 0.5f : n->x[0];
    n->x[0] = n->x[1] - 0.5f;
    n->y[1] = n->y[0];
  }
  // the first and last of these are where the axis ends
  if(!ring && n->x[0] > 0.0f && n->count < NODES)
  {
    memmove(n->x + 1, n->x, n->count * sizeof(float));
    memmove(n->y + 1, n->y, n->count * sizeof(float));
    n->x[0] = 0.0f;
    n->count++;
  }
  if(!ring && n->x[n->count - 1] < 1.0f && n->count < NODES)
  {
    n->x[n->count] = 1.0f;
    n->y[n->count] = n->y[n->count - 1];
    n->count++;
  }
}

/* ------------------------------------------------------------- places */

/* how much of the hue curves a color gets, as _hue_mask() in adjust.c */
float curves_hue_counts(const float chroma)
{
  return CLAMP((chroma - CURVES_GRAY) / (CURVES_COLORFUL - CURVES_GRAY), 0.0f, 1.0f);
}

/* the strongest color for each hue, as darktable's saturation curve finds it */
static dt_colormatrix_t to_d65;
static const float *_gamut(const dt_iop_order_iccprofile_info_t *work)
{
  static float *gamut = NULL;
  static GMutex lock;
  g_mutex_lock(&lock);
  if(!gamut)
  {
    dt_colormatrix_mul(to_d65, XYZ_D50_to_D65_CAT16, work->matrix_in);
    gamut = dt_alloc_align_float(LUT_ELEM);
    dt_UCS_22_build_gamut_LUT(to_d65, gamut);
  }
  g_mutex_unlock(&lock);
  return gamut;
}

static float _colorfulness(const float *gamut, const float *rgb)
{
  dt_aligned_pixel_t in = { fmaxf(rgb[0], 0.0f), fmaxf(rgb[1], 0.0f), fmaxf(rgb[2], 0.0f), 0.0f };
  dt_aligned_pixel_t XYZ, xyY, JCH, HCB, HSB;
  dot_product(in, to_d65, XYZ);
  dt_D65_XYZ_to_xyY(XYZ, xyY);
  const float white = Y_to_dt_UCS_L_star(1.0f);
  xyY_to_dt_UCS_JCH(xyY, white, JCH);
  dt_UCS_JCH_to_HCB(JCH, HCB);
  if(!(HCB[2] > 0.0f)) return 0.0f;
  const float strongest = fmaxf(lookup_gamut(gamut, JCH[2]), FLT_MIN);
  const float chroma = 15.932993652962535f * powf(JCH[0] / white, 0.6523997524738018f)
                     * powf(strongest, 0.6007557017508491f) / white;
  dt_UCS_JCH_to_HSB((dt_aligned_pixel_t){ JCH[0], chroma, JCH[2], 0.0f }, HSB);
  return CLAMP(HCB[1] / HCB[2] / fmaxf(HSB[1], FLT_MIN), 0.0f, 1.0f);
}

void curves_find_places(dt_develop_t *dev, const tt_curve which, const int preserve, const float *rgb,
                        const size_t count, const uint8_t *mask, const float scale, const float top, float *places, float *histogram)
{
  const dt_iop_order_iccprofile_info_t *work =
    dt_ioppr_add_profile_info_to_list(dev, DT_COLORSPACE_LIN_REC2020, "", DT_INTENT_RELATIVE_COLORIMETRIC);
  const gboolean colorful = which == TT_CURVE_CHROMA || which == TT_SAT_SAT || which == TT_SAT_LUM;
  const float *gamut = colorful ? _gamut(work) : NULL;
  float *weights = _is_hue(which) ? g_malloc(count * sizeof(float)) : NULL;
  memset(histogram, 0, TT_CURVE_STEPS * sizeof(float));
  DT_OMP_FOR()
  for(size_t k = 0; k < count; k++)
  {
    const float *p = rgb + 4 * k;
    dt_aligned_pixel_t XYZ, Lab;
    float x;
    if(which == TT_CURVE_RGB)
      x = tt_curve_from_light(scale * fmaxf(preserve == TT_PRESERVE_BY_BRIGHTEST ? max3f(p)
                                : preserve ? dt_ioppr_get_rgb_matrix_luminance
                                (p, work->matrix_in, work->lut_in, work->unbounded_coeffs_in, work->lutsize,
                                 work->nonlinearlut) : (p[0] + p[1] + p[2]) / 3.0f, 0.0f));
    else if(_is_tone(which))
      x = tt_curve_from_light(scale * fmaxf(p[which - TT_CURVE_RED], 0.0f));
    else if(colorful)
      x = _colorfulness(gamut, p);
    else
    {
      dot_product(p, work->matrix_in, XYZ);
      dt_XYZ_to_Lab(XYZ, Lab);
      const float hue = atan2f(Lab[2], Lab[1]) / DT_2PI_F, weight = curves_hue_counts(dt_fast_hypotf(Lab[1], Lab[2]));
      if(weights) weights[k] = weight;
      x = which == TT_LUM_SAT ? CLAMP(Lab[0] / 100.0f, 0.0f, 1.0f) : weight <= 0.0f ? -1.0f : hue < 0.0f ? hue + 1.0f : hue;
    }
    places[k] = x;
  }
  for(size_t k = 0; k < count; k++)
    if(places[k] >= 0.0f)
      histogram[MIN((int)(places[k] / top * (TT_CURVE_STEPS - 1) + 0.5f), TT_CURVE_STEPS - 1)]
        += (_is_hue(which) ? weights[k] : 1.0f) * (mask ? mask[k] / 255.0f : 1.0f);
  if(weights) g_free(weights);
}

/* ------------------------------------------------------- colors to show */

void tt_hue_color(const float hue, const float lightness, const float chroma, float rgb[3])
{
  // less of the color if the screen has not that much
  for(float c = chroma; ; c -= 2.0f)
  {
    dt_aligned_pixel_t Lab = { lightness, c * cosf(hue * DT_2PI_F), c * sinf(hue * DT_2PI_F), 0.0f }, XYZ, out;
    dt_Lab_to_XYZ(Lab, XYZ);
    dt_XYZ_to_sRGB(XYZ, out);
    const float low = fminf(out[0], fminf(out[1], out[2])), high = fmaxf(out[0], fmaxf(out[1], out[2]));
    if(c > 2.0f && (low < -0.002f || high > 1.002f)) continue;
    for(int i = 0; i < 3; i++) rgb[i] = CLAMP(out[i], 0.0f, 1.0f);
    return;
  }
}

/* The matrix that darktable's masks use from D50 to D65. */
static const dt_colormatrix_t D50_TO_D65 = { { 0.9555766f, -0.0230393f, 0.0631636f, 0.0f },
                                             { -0.0282895f, 1.0099416f, 0.0210077f, 0.0f },
                                             { 0.0122982f, -0.0204830f, 1.3299098f, 0.0f } };

gboolean curves_find_color(dt_develop_t *dev, const float rgb[3], float *hue, float *chroma, float *lightness)
{
  const dt_iop_order_iccprofile_info_t *work =
    dt_ioppr_add_profile_info_to_list(dev, DT_COLORSPACE_LIN_REC2020, "", DT_INTENT_RELATIVE_COLORIMETRIC);
  if(!work) return FALSE;
  float D50[3];
  dt_aligned_pixel_t D65 = { 0.0f }, JzAzBz, JzCzhz;
  for(int c = 0; c < 3; c++)
    D50[c] = work->matrix_in[c][0] * rgb[0] + work->matrix_in[c][1] * rgb[1] + work->matrix_in[c][2] * rgb[2];
  for(int c = 0; c < 3; c++)
    D65[c] = D50_TO_D65[c][0] * D50[0] + D50_TO_D65[c][1] * D50[1] + D50_TO_D65[c][2] * D50[2];
  dt_XYZ_2_JzAzBz(D65, JzAzBz);
  dt_JzAzBz_2_JzCzhz(JzAzBz, JzCzhz);
  *lightness = JzCzhz[0];
  *chroma = JzCzhz[1];
  *hue = JzCzhz[2];
  return isfinite(*hue) && isfinite(*chroma) && *lightness > 1e-5f;
}

void tt_point_color(const tt_point *point, float rgb[3])
{
  // a swatch shows the color itself: as bright as it is, but never too dark to tell
  for(float c = point->chroma; ; c *= 0.94f)
  {
    dt_aligned_pixel_t JzCzhz = { CLAMP(point->lightness, 0.0045f, 0.0145f), c, point->hue, 0.0f }, JzAzBz, XYZ, out;
    dt_JzCzhz_2_JzAzBz(JzCzhz, JzAzBz);
    dt_JzAzBz_2_XYZ(JzAzBz, XYZ);
    static const float to_rgb[3][3] = { { 3.2404542f, -1.5371385f, -0.4985314f },
                                        { -0.9692660f, 1.8760108f, 0.0415560f },
                                        { 0.0556434f, -0.2040259f, 1.0572252f } };
    float low = 1.0f, high = 0.0f;
    for(int i = 0; i < 3; i++)
    {
      out[i] = to_rgb[i][0] * XYZ[0] + to_rgb[i][1] * XYZ[1] + to_rgb[i][2] * XYZ[2];
      low = fminf(low, out[i]);
      high = fmaxf(high, out[i]);
    }
    if(c > 1e-4f && (low < -0.002f || high > 1.002f)) continue;
    for(int i = 0; i < 3; i++) rgb[i] = CLAMP(tt_curve_from_light(fmaxf(out[i], 0.0f)), 0.0f, 1.0f);
    return;
  }
}

const char *tt_color_name(const float rgb[3])
{
  dt_aligned_pixel_t XYZ, Lab, light = { tt_curve_to_light(rgb[0]), tt_curve_to_light(rgb[1]), tt_curve_to_light(rgb[2]), 0.0f };
  dt_linearRGB_to_XYZ(light, XYZ);
  dt_XYZ_to_Lab(XYZ, Lab);
  const float chroma = dt_fast_hypotf(Lab[1], Lab[2]), hue = fmodf(rad2degf(atan2f(Lab[2], Lab[1])) + 360.0f, 360.0f);
  if(chroma < 7.0f) return Lab[0] > 85.0f ? "White" : Lab[0] < 20.0f ? "Black" : "Gray";
  if(hue > 38.0f && hue < 85.0f && Lab[0] < 48.0f && chroma < 55.0f) return "Brown";
  static const struct { float to; const char *name; } names[] = {
    { 14.0f, "Pink" }, { 45.0f, "Red" }, { 78.0f, "Orange" }, { 105.0f, "Yellow" }, { 125.0f, "Lime" },
    { 168.0f, "Green" }, { 205.0f, "Teal" }, { 245.0f, "Cyan" }, { 292.0f, "Blue" }, { 322.0f, "Purple" },
    { 346.0f, "Magenta" }, { 361.0f, "Pink" } };
  for(size_t k = 0; k < G_N_ELEMENTS(names); k++)
    if(hue < names[k].to) return names[k].name;
  return "Red";
}

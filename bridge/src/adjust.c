/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * The values of the controls are what counts, and what the library keeps. The
 * settings of darktable's modules are always worked out from them, starting from
 * what darktable itself chose for the photo. So a control at its start leaves
 * its module exactly as it was, and a photo where everything is at its start has
 * the same history as one that was never touched.
 *
 * The history stays short: darktable's own entries come first and are never
 * changed, then follows one entry for each module that is different from them.
 */

#include "adjust.h"
#include "library.h"

#include "common/chromatic_adaptation.h"
#include "common/colorspaces_inline_conversions.h"
#include "common/database.h"
#include "common/history.h"
#include "common/illuminants.h"
#include "common/iop_profile.h"
#include "develop/pixelpipe_cache.h"
#include "develop/pixelpipe_hb.h"

#include <sqlite3.h>

static const struct { const char *name; float low, high, start; } CONTROLS[TT_CONTROLS] = {
  [TT_LIGHT] = { "light", 0, 1, 1 },
  [TT_TONE] = { "tone", TT_SMOOTH, TT_AS_IN_FILE, TT_SMOOTH },
  [TT_CONTRAST] = { "contrast", -100, 100, 0 },
  [TT_EXPOSURE] = { "exposure", -4, 4, 0 },
  [TT_HIGHLIGHTS] = { "highlights", -100, 100, 0 },
  [TT_SHADOWS] = { "shadows", -100, 100, 0 },
  [TT_WHITES] = { "whites", -100, 100, 0 },
  [TT_BLACKS] = { "blacks", -100, 100, 0 },
  [TT_WHITE_BALANCE] = { "white-balance", 0, 1, 1 },
  [TT_WHITE_CHOSEN] = { "white-chosen", 0, 1, 0 },
  [TT_TEMPERATURE] = { "temperature", 2000, 20000, 5000 },
  [TT_TINT] = { "tint", -150, 150, 0 },
  [TT_COLOR] = { "color", 0, 1, 1 },
  [TT_BLACK_AND_WHITE] = { "black-and-white", 0, 1, 0 },
  [TT_SHADOWS_HUE] = { "shadows-hue", 0, 360, 0 },
  [TT_SHADOWS_STRENGTH] = { "shadows-strength", 0, 100, 0 },
  [TT_SHADOWS_BRIGHTNESS] = { "shadows-brightness", -100, 100, 0 },
  [TT_MIDS_HUE] = { "mids-hue", 0, 360, 0 },
  [TT_MIDS_STRENGTH] = { "mids-strength", 0, 100, 0 },
  [TT_MIDS_BRIGHTNESS] = { "mids-brightness", -100, 100, 0 },
  [TT_HIGHS_HUE] = { "highs-hue", 0, 360, 0 },
  [TT_HIGHS_STRENGTH] = { "highs-strength", 0, 100, 0 },
  [TT_HIGHS_BRIGHTNESS] = { "highs-brightness", -100, 100, 0 },
  [TT_OVERALL_HUE] = { "overall-hue", 0, 360, 0 },
  [TT_OVERALL_STRENGTH] = { "overall-strength", 0, 100, 0 },
  [TT_OVERALL_BRIGHTNESS] = { "overall-brightness", -100, 100, 0 },
  [TT_VIBRANCE] = { "vibrance", -100, 100, 0 },
  [TT_SATURATION] = { "saturation", -100, 100, 0 },
  [TT_MIDDLE] = { "middle", -4, 4, 0 },
  [TT_SHADOWS_REACH] = { "shadows-reach", -100, 100, 0 },
  [TT_HIGHS_REACH] = { "highs-reach", -100, 100, 0 },
  [TT_GRAY_TONE] = { "gray-tone", 0, TT_AS_IN_FILE, 0 },
  [TT_GRAY_CONTRAST] = { "gray-contrast", -100, 100, 0 },
  [TT_GRAY_RED] = { "gray-red", -100, 100, 0 },
  [TT_GRAY_GREEN] = { "gray-green", -100, 100, 0 },
  [TT_GRAY_BLUE] = { "gray-blue", -100, 100, 0 },
  [TT_HDR] = { "hdr", 0, 1, 0 },
};

typedef enum _which_t { EXPOSURE, TONES, WHITE, COLORS, FILMIC, SIGMOID, AGX, MODULES } _which_t;
static const char *NAMES[MODULES] = { "exposure", "toneequal", "channelmixerrgb", "colorbalancergb",
                                      "filmicrgb", "sigmoid", "agx" };

struct adjust_t
{
  dt_develop_t *dev;
  int basis;
  tt_adjust start, stored;
  gboolean raw, monochrome;
  struct { dt_iop_module_t *module; gboolean enabled; void *params; } original[MODULES];
};

const char *tt_control_name(const tt_control control, float *lowest, float *highest)
{
  if((int)control < 0 || control >= TT_CONTROLS) return NULL;
  if(lowest) *lowest = CONTROLS[control].low;
  if(highest) *highest = CONTROLS[control].high;
  return CONTROLS[control].name;
}

static float _valid(const tt_control c, const float value)
{
  return isfinite(value) ? CLAMP(value, CONTROLS[c].low, CONTROLS[c].high) : CONTROLS[c].start;
}

/* --------------------------------------------------------------- modules */

dt_iop_module_t *bridge_module(dt_develop_t *dev, const char *name)
{
  for(GList *l = dev ? dev->iop : NULL; l; l = g_list_next(l))
  {
    dt_iop_module_t *m = l->data;
    if(m->multi_priority == 0 && !strcmp(m->op, name)) return m;
  }
  return NULL;
}

/* where a parameter is and what type it has. darktable only finds the first
 * element of an array by name, so the way to the others is counted here:
 * "curve_nodes[0][2].x" is "curve_nodes[0][0].x" plus two nodes */
void *bridge_parameter(dt_iop_module_t *m, void *params, const char *name, dt_introspection_type_t *type)
{
  if(!m || !m->have_introspection || !m->get_p || !m->get_f) return NULL;
  GString *first = g_string_new(NULL);
  size_t offset = 0;
  gboolean valid = TRUE;
  while(*name && valid)
  {
    if(*name != '[')
    {
      g_string_append_c(first, *name++);
      continue;
    }
    char *end = NULL;
    const guint64 index = g_ascii_strtoull(name + 1, &end, 10);
    const dt_introspection_field_t *array = m->get_f(first->str);
    valid = end != name + 1 && *end == ']' && array
      && array->header.type == DT_INTROSPECTION_TYPE_ARRAY && index < array->Array.count;
    if(!valid) break;
    offset += index * array->Array.field->header.size;
    g_string_append(first, "[0]");
    name = end + 1;
  }
  uint8_t *p = valid ? m->get_p(params ? params : m->params, first->str) : NULL;
  const dt_introspection_field_t *f = p ? m->get_f(first->str) : NULL;
  g_string_free(first, TRUE);
  if(!f) return NULL;
  *type = f->header.type;
  return p + offset;
}

gboolean bridge_write(void *p, const dt_introspection_type_t type, const double value)
{
  switch(type)
  {
    case DT_INTROSPECTION_TYPE_FLOAT:  *(float *)p = value; return TRUE;
    case DT_INTROSPECTION_TYPE_DOUBLE: *(double *)p = value; return TRUE;
    case DT_INTROSPECTION_TYPE_INT:
    case DT_INTROSPECTION_TYPE_BOOL:
    case DT_INTROSPECTION_TYPE_ENUM:   *(int *)p = lround(value); return TRUE;
    case DT_INTROSPECTION_TYPE_UINT:   *(unsigned int *)p = lround(value); return TRUE;
    default: return FALSE;
  }
}

/* It also drops the pictures this change makes useless. darktable would keep them
 * in case the old value comes back, but during a drag that fills the memory with
 * old slider positions, until the pictures the next step needs are thrown out. */
void adjust_commit(dt_develop_t *dev, dt_iop_module_t *m, const int basis)
{
  dt_dev_pixelpipe_cache_invalidate_later(dev->full.pipe, m->iop_order, "timor: ");
  dt_pthread_mutex_lock(&dev->history_mutex);
  // darktable changes the last entry if it is the same module's, and adds one if
  // not: with the module's own entry at the end there is never a second one
  for(GList *l = g_list_nth(dev->history, basis); l; l = g_list_next(l))
    if(((dt_dev_history_item_t *)l->data)->module == m)
    {
      if(!g_list_next(l)) break;
      dev->history = g_list_remove_link(dev->history, l);
      dev->history = g_list_concat(dev->history, l);
      dev->full.pipe->changed |= DT_DEV_PIPE_SYNCH; // the last entry is not the only new one
      break;
    }
  dt_dev_add_history_item_ext(dev, m, m->enabled, FALSE);
  dt_pthread_mutex_unlock(&dev->history_mutex);
}

/* ----------------------------------------------------------------- light */

/* Each of the four sliders is a curve of its own from brightness to brightness,
 * in stops from middle gray. Between the two edges its effect grows smoothly
 * from nothing to all of it:
 *
 *               begins at   all of it from    at 100     flattest part at 100
 *   Highlights      0           +3.2          1.3 stops        0.39
 *   Shadows         0           -3.2          1.4 stops        0.34
 *   Whites        +0.7          +3.2          0.9 stops        0.46
 *   Blacks        -1.5          -4.8          1.0 stop         0.55
 *
 * Shadows gets a little weaker again towards black, so that lifting them does not
 * make black gray. The curves go through each other, Whites and Blacks first.
 * Every one of them rises everywhere, so any combination does too: what is
 * brighter stays brighter. Middle gray never moves.
 *
 * darktable's tone equalizer takes the result at nine brightnesses, one stop
 * apart, and joins them smoothly. It looks at the brightness of a whole area and
 * not of single pixels, and it follows edges. So details keep their contrast and
 * edges get no halo. */
#define GRAY 0.1845f

static float _grow(const float x, const float from, const float to)
{
  const float t = CLAMP((x - from) / (to - from), 0.0f, 1.0f);
  return t * t * (3.0f - 2.0f * t);
}

static float _light_curve(const float *v, const float brightness)
{
  float x = brightness;
  x += 0.009f * v[TT_WHITES] * _grow(x, 0.7f, 3.2f) + 0.010f * v[TT_BLACKS] * _grow(x, -1.5f, -4.8f);
  x += 0.013f * v[TT_HIGHLIGHTS] * _grow(x, 0.0f, 3.2f)
    + 0.014f * v[TT_SHADOWS] * _grow(x, 0.0f, -3.2f) * (1.0f - 0.4f * _grow(x, -3.2f, -6.2f));
  return x - brightness;
}

static const char *TONE_NODES[9] = { "noise", "ultra_deep_blacks", "deep_blacks", "blacks", "shadows",
                                     "midtones", "highlights", "whites", "speculars" };
// puts the brightest a camera records at the last of the nine, see Exposure
#define NODES_AT -1.57f

/* What Contrast multiplies the contrast setting of a tone mapping with at 100, and
 * divides it by at -100. Measured so that the slope at middle gray changes alike:
 * by 1.7 at 100. */
static const struct { _which_t which; const char *parameter; float at_100; } TONES_OF[] = {
  [TT_SMOOTH] = { SIGMOID, "middle_grey_contrast", 1.87f },
  [TT_FILMIC] = { FILMIC, "contrast", 1.72f },
  [TT_AGX] = { AGX, "curve_contrast_around_pivot", 1.79f },
};

/* --------------------------------------------------------- white balance */

/* A color temperature is a point on the curve that glowing bodies follow in CIE's
 * diagram of 1960, here as Krystek's formula, and a tint is how far away from the
 * curve the light is, 3000 to 1. Positive is a greener light, which makes the
 * photo more magenta. These are the numbers other photo programs show too. */
static void _glow(const double t, double uv[2])
{
  uv[0] = (0.860117757 + 1.54118254e-4 * t + 1.28641212e-7 * t * t)
        / (1.0 + 8.42420235e-4 * t + 7.08145163e-7 * t * t);
  uv[1] = (0.317398726 + 4.22806245e-5 * t + 4.20481691e-8 * t * t)
        / (1.0 - 2.89741816e-5 * t + 1.61456053e-7 * t * t);
}

/* the direction of the curve towards higher temperatures, length 1 */
static void _glow_direction(const double t, double d[2])
{
  double a[2], b[2];
  _glow(t * 0.999, a);
  _glow(t * 1.001, b);
  const double length = hypot(b[0] - a[0], b[1] - a[1]);
  for(int c = 0; c < 2; c++) d[c] = (b[c] - a[c]) / length;
}

void tt_white_to_xy(const float temperature, const float tint, float *x, float *y)
{
  double uv[2], d[2];
  _glow(temperature, uv);
  _glow_direction(temperature, d);
  // to the side where v is larger, which is green
  const double u = uv[0] + d[1] * tint / 3000.0, v = uv[1] - d[0] * tint / 3000.0;
  *x = 3.0 * u / (2.0 * u - 8.0 * v + 4.0);
  *y = 2.0 * v / (2.0 * u - 8.0 * v + 4.0);
}

void tt_xy_to_white(const float x, const float y, float *temperature, float *tint)
{
  const double w = -2.0 * x + 12.0 * y + 3.0, u = 4.0 * x / w, v = 6.0 * y / w;
  // on steps of 1/T the curve is almost even
  double low = 1e6 / CONTROLS[TT_TEMPERATURE].high, high = 1e6 / CONTROLS[TT_TEMPERATURE].low;
  double uv[2], d[2];
  for(int k = 0; k < 50; k++)
  {
    const double middle = (low + high) / 2.0;
    _glow(1e6 / middle, uv);
    _glow_direction(1e6 / middle, d);
    // is the point ahead, where it is hotter?
    if((u - uv[0]) * d[0] + (v - uv[1]) * d[1] > 0.0) high = middle; else low = middle;
  }
  const double t = 2e6 / (low + high);
  _glow(t, uv);
  _glow_direction(t, d);
  *temperature = t;
  *tint = 3000.0 * ((u - uv[0]) * d[1] - (v - uv[1]) * d[0]);
}

/* from the photo's linear RGB to XYZ, both with a white of D50 */
static gboolean _to_xyz(dt_develop_t *dev, dt_colormatrix_t to_xyz, dt_colormatrix_t to_rgb)
{
  const dt_iop_order_iccprofile_info_t *p =
    dt_ioppr_add_profile_info_to_list(dev, DT_COLORSPACE_LIN_REC2020, "", DT_INTENT_RELATIVE_COLORIMETRIC);
  if(!p) return FALSE;
  if(to_xyz) memcpy(to_xyz, p->matrix_in, sizeof(dt_colormatrix_t));
  if(to_rgb) memcpy(to_rgb, p->matrix_out, sizeof(dt_colormatrix_t));
  return TRUE;
}

gboolean adjust_light_of(dt_develop_t *dev, const float rgb[3], float *x, float *y)
{
  dt_colormatrix_t to_xyz;
  if(!_to_xyz(dev, to_xyz, NULL)) return FALSE;
  float xyz[3];
  for(int c = 0; c < 3; c++) xyz[c] = to_xyz[c][0] * rgb[0] + to_xyz[c][1] * rgb[1] + to_xyz[c][2] * rgb[2];
  const float sum = xyz[0] + xyz[1] + xyz[2];
  if(!(sum > 1e-6f)) return FALSE; // black
  *x = xyz[0] / sum;
  *y = xyz[1] / sum;
  return *y > 0.05f;
}

/* The light by "shades of gray" (Finlayson and Trezzi, 2004): the brighter a pixel,
 * the more it counts, so that the colors of large dark areas do not decide. For
 * photos from 11 cameras this came closest to what the camera had chosen, 14 mired
 * on average. darktable's own search for surfaces answers "daylight" as soon as
 * some part of the photo is bluer than daylight, so it is not used. */
gboolean adjust_find_light(dt_develop_t *dev, const float *rgb, const int width, const int height,
                           float *x, float *y)
{
  double sum[3] = { 0.0, 0.0, 0.0 };
  int count = 0;
  for(int k = 0; k < width * height; k++)
  {
    const float *p = rgb + 4 * k;
    const float most = fmaxf(p[0], fmaxf(p[1], p[2]));
    // clipped, or nothing but noise
    if(!(most < 0.55f && most > 0.006f && p[0] > 0.0f && p[1] > 0.0f && p[2] > 0.0f)) continue;
    for(int c = 0; c < 3; c++) sum[c] += pow(p[c], 6.0);
    count++;
  }
  if(count < width * height / 200) return FALSE;
  float light[3];
  for(int c = 0; c < 3; c++) light[c] = pow(sum[c] / count, 1.0 / 6.0);
  return adjust_light_of(dev, light, x, y);
}

/* ----------------------------------------------------------------- color */

/* How far each wheel and its brightness go in darktable's units. These are the
 * ranges its own sliders show, except the brightness of the shadows: there -100
 * would be black. */
static const struct { const char *hue, *strength, *brightness; float most_strength, most_brightness; } WHEELS[4] = {
  { "shadows_H", "shadows_C", "shadows_Y", 0.5f, 0.5f },
  { "midtones_H", "midtones_C", "midtones_Y", 0.1f, 0.25f },
  { "highlights_H", "highlights_C", "highlights_Y", 0.2f, 0.5f },
  { "global_H", "global_C", "global_Y", 0.01f, 0.05f },
};

static void _wheel_color(const float hue, const float chroma, dt_aligned_pixel_t rgb)
{
  // as commit_params() in darktable's color balance rgb makes a color of it;
  // 30 degrees is its ANGLE_SHIFT
  dt_aligned_pixel_t Ych, grading, LMS, XYZ, XYZ_D50;
  make_Ych(0.35f, chroma, deg2radf(hue - 30.0f), Ych);
  Ych_to_gradingRGB(Ych, grading);
  gradingRGB_to_LMS(grading, LMS);
  LMS_to_XYZ(LMS, XYZ);
  XYZ_D65_to_D50(XYZ, XYZ_D50);
  dt_XYZ_to_sRGB(XYZ_D50, rgb);
}

/* A normal screen shows some hues much stronger than others. The edge of the wheel
 * is what it can show of each, so that the wheel gets weaker evenly to the middle. */
static float _wheel_most(const int hue)
{
  static float most[360];
  static gsize once = 0;
  if(g_once_init_enter(&once))
  {
    for(int h = 0; h < 360; h++)
    {
      float low = 0.0f, high = 0.16f;
      for(int k = 0; k < 14; k++)
      {
        const float middle = (low + high) / 2.0f;
        dt_aligned_pixel_t rgb;
        _wheel_color(h, middle, rgb);
        const gboolean fits = rgb[0] >= 0.0f && rgb[1] >= 0.0f && rgb[2] >= 0.0f && rgb[0] <= 1.0f && rgb[1] <= 1.0f && rgb[2] <= 1.0f;
        if(fits) low = middle; else high = middle;
      }
      most[h] = low;
    }
    g_once_init_leave(&once, 1);
  }
  return most[(hue % 360 + 360) % 360];
}

void tt_wheel_color(const float hue, const float strength, float rgb[3])
{
  const float down = floorf(hue), part = hue - down;
  const float most = _wheel_most((int)down) * (1.0f - part) + _wheel_most((int)down + 1) * part;
  dt_aligned_pixel_t color;
  _wheel_color(hue, most * CLAMP(strength, 0.0f, 100.0f) / 100.0f, color);
  for(int c = 0; c < 3; c++) rgb[c] = CLAMP(color[c], 0.0f, 1.0f);
}

/* Red, Green and Blue start as bright as the eye sees them. A slider at 100 makes
 * its color count 8 times as much, blue 32 times, as the eye sees little of it,
 * and at -100 as many times less. They always add up to the same: gray things keep
 * their brightness, and no color ever turns darker than black. */
static void _gray_weights(const float *v, const dt_colormatrix_t to_xyz, float weights[3])
{
  const float *slider = v + TT_GRAY_RED, most[3] = { 3.0f, 3.0f, 5.0f };
  float sum = 0.0f;
  for(int c = 0; c < 3; c++) sum += weights[c] = to_xyz[1][c] * exp2f(most[c] * slider[c] / 100.0f);
  for(int c = 0; c < 3; c++) weights[c] /= sum;
}

/* ---------------------------------------------------- values to settings */

/* panels that are switched off do nothing */
static void _effective(const adjust_t *a, const tt_adjust *from, float *v)
{
  static const tt_control panels[][3] = { { TT_LIGHT, TT_TONE, TT_BLACKS },
                                          { TT_LIGHT, TT_GRAY_TONE, TT_GRAY_CONTRAST },
                                          { TT_WHITE_BALANCE, TT_WHITE_CHOSEN, TT_TINT },
                                          { TT_COLOR, TT_BLACK_AND_WHITE, TT_HIGHS_REACH },
                                          { TT_COLOR, TT_GRAY_RED, TT_GRAY_BLUE } };
  for(int c = 0; c < TT_CONTROLS; c++) v[c] = _valid(c, from->values[c]);
  for(size_t p = 0; p < G_N_ELEMENTS(panels); p++)
    for(int c = panels[p][1]; v[panels[p][0]] == 0.0f && c <= (int)panels[p][2]; c++)
      v[c] = a->start.values[c];
  if(v[TT_BLACK_AND_WHITE] != 0.0f && v[TT_GRAY_TONE] != 0.0f)
  {
    v[TT_TONE] = v[TT_GRAY_TONE];
    v[TT_CONTRAST] = v[TT_GRAY_CONTRAST];
  }
  v[TT_TONE] = roundf(v[TT_TONE]);
  if(a->raw && v[TT_TONE] == TT_AS_IN_FILE) v[TT_TONE] = TT_SMOOTH; // exactly one is on
}

static void _put(dt_iop_module_t *m, void *params, const char *name, const double value)
{
  dt_introspection_type_t type;
  void *p = bridge_parameter(m, params, name, &type);
  if(p) bridge_write(p, type, value);
}

static double _get(dt_iop_module_t *m, void *params, const char *name)
{
  dt_introspection_type_t type;
  const float *p = bridge_parameter(m, params, name, &type);
  return p ? *p : 0.0;
}

/* Filmic has a least contrast. Below it the curve could not reach both black and
 * white, so darktable ignores smaller settings. This is that limit, worked out as
 * in its dt_iop_filmic_rgb_compute_spline(); -100 goes there. */
static double _least_filmic(dt_iop_module_t *m, void *params)
{
  const double hardness = _get(m, params, "output_power"), gray = pow(GRAY, 1.0 / hardness);
  const double white = pow(_get(m, params, "white_point_target") / 100.0, 1.0 / hardness);
  const double black = pow(_get(m, params, "black_point_target") / 100.0, 1.0 / hardness);
  const double range = _get(m, params, "white_point_source") - _get(m, params, "black_point_source");
  const double at = -_get(m, params, "black_point_source") / range;
  const double least = fmax(1.0, fmax((white - gray) / (1.0 - at), (gray - black) / at)) + 0.01;
  return least * hardness * pow(gray, hardness - 1.0) * 8.0 / range;
}

/* params holds what darktable chose for the photo and becomes what the module
 * needs; returns whether the module is on */
static gboolean _settings(const adjust_t *a, const _which_t which, const float *v, void *params)
{
  dt_iop_module_t *m = a->original[which].module;
  const gboolean on = a->original[which].enabled, gray = v[TT_BLACK_AND_WHITE] != 0.0f;
  switch(which)
  {
    case EXPOSURE:
      if(v[TT_EXPOSURE] == 0.0f) return on;
      _put(m, params, "exposure", _get(m, params, "exposure") + v[TT_EXPOSURE]);
      return TRUE;

    case TONES:
      if(!v[TT_HIGHLIGHTS] && !v[TT_SHADOWS] && !v[TT_WHITES] && !v[TT_BLACKS]) return on;
      for(int k = 0; k < 9; k++)
      {
        // the module takes the length of the RGB vector for the brightness
        const float brightness = k - 8.0f - NODES_AT - log2f(sqrtf(3.0f) * GRAY);
        _put(m, params, TONE_NODES[k], CLAMP(_light_curve(v, brightness), -2.0f, 2.0f));
      }
      _put(m, params, "exposure_boost", NODES_AT);
      return TRUE;

    case WHITE:
    {
      const gboolean chosen = v[TT_WHITE_CHOSEN] != 0.0f && !a->monochrome;
      if(!chosen && !gray) return on;
      if(a->monochrome) return on; // it is gray already
      if(chosen)
      {
        float x, y;
        tt_white_to_xy(v[TT_TEMPERATURE], v[TT_TINT], &x, &y);
        _put(m, params, "illuminant", DT_ILLUMINANT_CUSTOM);
        _put(m, params, "x", x);
        _put(m, params, "y", y);
        _put(m, params, "temperature", v[TT_TEMPERATURE]);
      }
      else if(!on)
        _put(m, params, "illuminant", DT_ILLUMINANT_PIPE); // no change
      dt_colormatrix_t to_xyz, to_rgb;
      if(gray && _to_xyz(a->dev, to_xyz, to_rgb))
      {
        // darktable mixes the three kinds of cones the eye has instead of red,
        // green and blue: find the mix that comes to the same
        float weights[3];
        _gray_weights(v, to_xyz, weights);
        for(int k = 0; k < 3; k++)
        {
          dt_aligned_pixel_t cone = { k == 0, k == 1, k == 2, 0.0f }, xyz;
          convert_any_LMS_to_XYZ(cone, xyz, DT_ADAPTATION_CAT16);
          double part = 0.0;
          for(int c = 0; c < 3; c++)
            part += weights[c] * (to_rgb[c][0] * xyz[0] + to_rgb[c][1] * xyz[1] + to_rgb[c][2] * xyz[2]);
          const char *names[3] = { "grey[0]", "grey[1]", "grey[2]" };
          _put(m, params, names[k], part);
        }
        _put(m, params, "normalize_grey", FALSE);
      }
      _put(m, params, "adaptation", DT_ADAPTATION_CAT16);
      return TRUE;
    }

    case COLORS:
    {
      gboolean any = v[TT_VIBRANCE] != 0.0f || v[TT_SATURATION] != 0.0f;
      for(int w = 0; w < 4; w++)
        any |= v[TT_SHADOWS_STRENGTH + 3 * w] != 0.0f || v[TT_SHADOWS_BRIGHTNESS + 3 * w] != 0.0f;
      if(gray || !any) return on;
      for(int w = 0; w < 4; w++)
      {
        const float *wheel = v + TT_SHADOWS_HUE + 3 * w;
        _put(m, params, WHEELS[w].hue, wheel[0]);
        _put(m, params, WHEELS[w].strength, WHEELS[w].most_strength * wheel[1] / 100.0f);
        _put(m, params, WHEELS[w].brightness, WHEELS[w].most_brightness * wheel[2] / 100.0f);
      }
      _put(m, params, "vibrance", v[TT_VIBRANCE] / 200.0f);
      _put(m, params, "saturation_global", v[TT_SATURATION] / 100.0f);
      _put(m, params, "mask_grey_fulcrum", fminf(GRAY * exp2f(v[TT_MIDDLE]), 1.0f));
      // 1 is darktable's own; 0 reaches far, 3 hardly beyond the middle
      const float reach[2] = { v[TT_SHADOWS_REACH] / 100.0f, v[TT_HIGHS_REACH] / 100.0f };
      _put(m, params, "shadows_weight", reach[0] > 0.0f ? 1.0f - reach[0] : 1.0f - 2.0f * reach[0]);
      _put(m, params, "highlights_weight", reach[1] > 0.0f ? 1.0f - reach[1] : 1.0f - 2.0f * reach[1]);
      return TRUE;
    }

    default: // one of the tone mappings
    {
      const int tone = v[TT_TONE];
      if(tone == TT_AS_IN_FILE || TONES_OF[tone].which != which) return FALSE;
      if(v[TT_CONTRAST] != 0.0f)
      {
        const char *name = TONES_OF[tone].parameter;
        const double normal = _get(m, params, name), amount = v[TT_CONTRAST] / 100.0;
        if(which == FILMIC && amount < 0.0)
          _put(m, params, name, normal * pow(fmin(1.0, _least_filmic(m, params) / normal), -amount));
        else
          _put(m, params, name, normal * pow(TONES_OF[tone].at_100, amount));
      }
      return TRUE;
    }
  }
}

gboolean adjust_apply(adjust_t *a, const tt_adjust *values)
{
  float v[TT_CONTROLS];
  gboolean changed = FALSE;
  _effective(a, values, v);
  for(int k = 0; k < MODULES; k++)
  {
    dt_iop_module_t *m = a->original[k].module;
    if(!m) continue;
    void *params = bridge_copy(a->original[k].params, m->params_size);
    const gboolean enabled = _settings(a, k, v, params);
    if(enabled != m->enabled || memcmp(params, m->params, m->params_size))
    {
      memcpy(m->params, params, m->params_size);
      m->enabled = enabled;
      adjust_commit(a->dev, m, a->basis);
      changed = TRUE;
    }
    g_free(params);
  }
  return changed;
}

const char *adjust_module(const adjust_t *a, const tt_adjust *values, const tt_control control)
{
  float v[TT_CONTROLS];
  _effective(a, values, v);
  switch(control)
  {
    case TT_LIGHT: case TT_EXPOSURE: return NAMES[EXPOSURE];
    case TT_HIGHLIGHTS: case TT_SHADOWS: case TT_WHITES: case TT_BLACKS: return NAMES[TONES];
    case TT_TONE: case TT_CONTRAST: case TT_GRAY_TONE: case TT_GRAY_CONTRAST:
    {
      const int tone = v[TT_TONE];
      return NAMES[tone == TT_AS_IN_FILE ? SIGMOID : TONES_OF[tone].which];
    }
    case TT_WHITE_BALANCE: case TT_WHITE_CHOSEN: case TT_TEMPERATURE: case TT_TINT:
    case TT_COLOR: case TT_BLACK_AND_WHITE: case TT_GRAY_RED: case TT_GRAY_GREEN: case TT_GRAY_BLUE:
      return NAMES[WHITE];
    default: return NAMES[COLORS];
  }
}

/* --------------------------------------------------------------- library */

#define TABLE "main.timor_edits"

static sqlite3_stmt *_query(const char *sql, const int id)
{
  sqlite3_stmt *stmt = NULL;
  if(sqlite3_prepare_v2(dt_database_get(darktable.db), sql, -1, &stmt, NULL) != SQLITE_OK) return NULL;
  sqlite3_bind_int(stmt, 1, id);
  return stmt;
}

/* only what is not at its start, as in "exposure=0.5 contrast=20" */
static char *_as_text(const adjust_t *a, const tt_adjust *values)
{
  GString *text = g_string_new(NULL);
  for(int c = 0; c < TT_CONTROLS; c++)
  {
    char number[G_ASCII_DTOSTR_BUF_SIZE];
    if(values->values[c] == a->start.values[c]) continue;
    g_ascii_formatd(number, sizeof(number), "%.9g", values->values[c]);
    g_string_append_printf(text, "%s%s=%s", text->len ? " " : "", CONTROLS[c].name, number);
  }
  return g_string_free(text, FALSE);
}

static void _from_text(const char *text, tt_adjust *values)
{
  char **parts = g_strsplit(text, " ", -1);
  for(char **p = parts; *p; p++)
  {
    char *number = strchr(*p, '=');
    if(!number) continue;
    *number++ = '\0';
    for(int c = 0; c < TT_CONTROLS; c++)
      if(!strcmp(*p, CONTROLS[c].name)) values->values[c] = _valid(c, g_ascii_strtod(number, NULL));
  }
  g_strfreev(parts);
}

static char *_stored_text(const dt_imgid_t id, int *basis)
{
  sqlite3_stmt *stmt = _query("SELECT basis, controls FROM " TABLE " WHERE imgid = ?1", id);
  char *text = NULL;
  if(stmt && sqlite3_step(stmt) == SQLITE_ROW)
  {
    *basis = sqlite3_column_int(stmt, 0);
    text = g_strdup((const char *)sqlite3_column_text(stmt, 1));
  }
  sqlite3_finalize(stmt);
  return text;
}

/* What the first white balance step multiplies the camera's colors with, by the
 * rule in darktable's temperature.c. darktable tells this only to its own window,
 * and to a pipe that has run. */
static gboolean _camera_white(dt_develop_t *dev, dt_aligned_pixel_t white)
{
  dt_iop_module_t *m = bridge_module(dev, "temperature");
  dt_introspection_type_t type;
  const int *preset = m && m->enabled ? bridge_parameter(m, NULL, "preset", &type) : NULL;
  if(!preset) return FALSE;
  const double *own = *preset == 0 ? dev->chroma.as_shot : *preset == 3 ? dev->chroma.wb.D65coeffs : NULL;
  white[0] = own ? own[0] : _get(m, NULL, "red");
  white[1] = own ? own[1] : _get(m, NULL, "green");
  white[2] = own ? own[2] : _get(m, NULL, "blue");
  white[3] = own ? own[3] : _get(m, NULL, "various");
  return TRUE;
}

adjust_t *adjust_begin(dt_develop_t *dev)
{
  sqlite3_exec(dt_database_get(darktable.db), "CREATE TABLE IF NOT EXISTS " TABLE
               " (imgid INTEGER PRIMARY KEY REFERENCES images (id) ON DELETE CASCADE ON UPDATE CASCADE,"
               " basis INTEGER NOT NULL, controls TEXT NOT NULL)", NULL, NULL, NULL);
  adjust_t *a = g_malloc0(sizeof(adjust_t));
  a->dev = dev;
  a->basis = g_list_length(dev->history);
  const dt_image_t *image = &dev->image_storage;
  a->raw = dt_image_is_rawprepare_supported(image);
  a->monochrome = dt_image_is_monochrome(image);

  int basis = a->basis;
  char *text = _stored_text(image->id, &basis);
  a->basis = CLAMP(basis, 0, a->basis);

  // the modules as darktable has set them, without the user's changes
  for(GList *l = g_list_nth(dev->history, a->basis); l;)
  {
    GList *next = g_list_next(l);
    dt_dev_free_history_item(l->data);
    dev->history = g_list_delete_link(dev->history, l);
    l = next;
  }
  dt_dev_pop_history_items_ext(dev, a->basis);
  for(int k = 0; k < MODULES; k++)
  {
    dt_iop_module_t *m = a->original[k].module = bridge_module(dev, NAMES[k]);
    if(!m) continue;
    a->original[k].enabled = m->enabled;
    a->original[k].params = bridge_copy(m->params, m->params_size);
  }

  for(int c = 0; c < TT_CONTROLS; c++) a->start.values[c] = CONTROLS[c].start;
  if(!a->raw)
  {
    // a photo that was developed by darktable's own tone mapping keeps it
    a->start.values[TT_TONE] = TT_AS_IN_FILE;
    for(int t = TT_SMOOTH; t < TT_AS_IN_FILE; t++)
      if(a->original[TONES_OF[t].which].enabled) a->start.values[TT_TONE] = t;
  }
  float x = D50xyY.x, y = D50xyY.y, found_x, found_y;
  dt_aligned_pixel_t camera;
  if(a->raw && !a->monochrome && _camera_white(dev, camera)
     && find_illuminant_xy_from_wb_coeffs(image, camera, &found_x, &found_y))
  {
    x = found_x;
    y = found_y;
  }
  float temperature, tint;
  tt_xy_to_white(x, y, &temperature, &tint);
  a->start.values[TT_TEMPERATURE] = _valid(TT_TEMPERATURE, temperature);
  a->start.values[TT_TINT] = _valid(TT_TINT, tint);

  a->stored = a->start;
  if(text) _from_text(text, &a->stored);
  g_free(text);
  return a;
}

void adjust_end(adjust_t *a)
{
  if(!a) return;
  for(int k = 0; k < MODULES; k++) g_free(a->original[k].params);
  g_free(a);
}

const tt_adjust *adjust_start(const adjust_t *a)
{
  return &a->start;
}

const tt_adjust *adjust_stored(const adjust_t *a)
{
  return &a->stored;
}

int adjust_basis(const adjust_t *a)
{
  return a->basis;
}

/* if an entry after darktable's own says anything new */
static gboolean _is_change(const adjust_t *a, const dt_dev_history_item_t *item)
{
  if(!strcmp(item->op_name, "colorout")) return FALSE; // only the view's
  for(int k = 0; k < MODULES; k++)
    if(item->module == a->original[k].module)
      return item->enabled != a->original[k].enabled
        || memcmp(item->params, a->original[k].params, item->module->params_size);
  return TRUE;
}

static int _count(const char *sql, const int id)
{
  sqlite3_stmt *stmt = _query(sql, id);
  const int count = stmt && sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int(stmt, 0) : -1;
  sqlite3_finalize(stmt);
  return count;
}

const char *adjust_store(adjust_t *a, const tt_adjust *values, gboolean *edited)
{
  dt_develop_t *dev = a->dev;
  const dt_imgid_t id = dev->image_storage.id;
  GList *all = dev->history, *kept = NULL;
  const int end = dev->history_end;
  int k = 0;
  for(GList *l = all; l; l = g_list_next(l), k++)
    if(k < a->basis || _is_change(a, l->data)) kept = g_list_prepend(kept, l->data);
  kept = g_list_reverse(kept);
  const int length = g_list_length(kept);
  char *text = _as_text(a, values);

  library_lock_database();
  dt_database_start_transaction(darktable.db);
  dev->history = kept;
  dev->history_end = length;
  dt_dev_write_history_ext(dev, id);
  dev->history = all;
  dev->history_end = end;
  sqlite3_stmt *stmt = _query(text[0] ? "INSERT OR REPLACE INTO " TABLE " (imgid, basis, controls) VALUES (?1, ?2, ?3)"
                                      : "DELETE FROM " TABLE " WHERE imgid = ?1", id);
  if(stmt && text[0])
  {
    sqlite3_bind_int(stmt, 2, a->basis);
    sqlite3_bind_text(stmt, 3, text, -1, SQLITE_STATIC);
  }
  if(stmt) sqlite3_step(stmt);
  sqlite3_finalize(stmt);
  dt_database_release_transaction(darktable.db);

  // darktable does not tell whether it worked
  int basis;
  char *there = _stored_text(id, &basis);
  const gboolean good = !g_strcmp0(there ? there : "", text)
    && _count("SELECT COUNT(*) FROM main.history WHERE imgid = ?1", id) == length;
  *edited = _count("SELECT current_hash IS NOT basic_hash AND current_hash IS NOT auto_hash"
                   " FROM main.history_hash WHERE imgid = ?1", id) > 0;
  library_unlock_database();
  g_list_free(kept);
  g_free(there);
  g_free(text);
  if(good) a->stored = *values;
  return good ? NULL : "the library could not be written";
}

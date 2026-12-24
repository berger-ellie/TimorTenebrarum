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
 *
 * Curves, point color and the late gray mix need more than one of some modules, and
 * in another order than darktable's. These copies are made when they are first
 * needed, have names of their own, and are only stored while they do something. So
 * the order of a photo that does not use them stays darktable's.
 */

#include "adjust.h"
#include "areas.h"
#include "crop.h"
#include "curves.h"
#include "library.h"
#include "film.h"
#include "lens.h"
#include "lut.h"

#include "common/chromatic_adaptation.h"
#include "common/colorspaces_inline_conversions.h"
#include "common/database.h"
#include "common/history.h"
#include "common/illuminants.h"
#include "common/iop_profile.h"
#include "common/iop_order.h"
#include "common/rgb_norms.h"
#include "develop/blend.h"
#include "develop/pixelpipe_cache.h"
#include "develop/pixelpipe_hb.h"

#include <sqlite3.h>

static const struct { const char *name; float low, high, start; } CONTROLS[TT_CONTROLS] = {
  [TT_LIGHT] = { "light", 0, 1, 1 },
  [TT_TONE] = { "tone", TT_SMOOTH, TT_AS_IN_FILE, TT_SMOOTH },
  [TT_CONTRAST] = { "contrast", -100, 100, 0 },
  [TT_EXPOSURE] = { "exposure", -4, 4, 0 },
  [TT_HIGHLIGHTS] = { "highlights-2", -100, 100, 0 }, // see FIRST
  [TT_SHADOWS] = { "shadows-2", -100, 100, 0 },
  [TT_WHITES] = { "whites-2", -100, 100, 0 },
  [TT_BLACKS] = { "blacks-2", -100, 100, 0 },
#define STEP(k) [TT_STEP_##k] = { "step-" #k, -100, 100, 0 }
  STEP(1), STEP(2), STEP(3), STEP(4), STEP(5), STEP(6), STEP(7), STEP(8), STEP(9),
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
  [TT_TONE_CURVES] = { "tone-curves", 0, 1, 1 },
  [TT_PRESERVE_COLOR] = { "preserve-color", TT_EACH_COLOR, TT_PRESERVE_BY_BRIGHTEST, TT_PRESERVE_BY_BRIGHTEST },
  [TT_COLOR_CURVES] = { "color-curves", 0, 1, 1 },
  [TT_SOFTNESS] = { "softness", 0, 100, 0 },
  [TT_POINT_COLOR] = { "point-color", 0, 1, 1 },
  [TT_GRAY_LAST] = { "gray-last", 0, 1, 0 },
  [TT_PRESENCE] = { "presence", 0, 1, 1 },
  [TT_TEXTURE] = { "texture", -100, 100, 0 },
  [TT_CLARITY] = { "clarity", -100, 100, 0 },
  [TT_TEXTURE_HIGHS] = { "texture-highs", -100, 100, 0 },
  [TT_TEXTURE_MIDS] = { "texture-mids", -100, 100, 0 },
  [TT_TEXTURE_LOWS] = { "texture-lows", -100, 100, 0 },
  [TT_CLARITY_HIGHS] = { "clarity-highs", -100, 100, 0 },
  [TT_CLARITY_MIDS] = { "clarity-mids", -100, 100, 0 },
  [TT_CLARITY_LOWS] = { "clarity-lows", -100, 100, 0 },
  [TT_DEHAZE] = { "dehaze", -100, 100, 0 },
  [TT_FINISH] = { "finish", 0, 1, 1 },
  [TT_NOISE] = { "noise", 0, 100, 0 },
  [TT_NOISE_BRIGHTNESS] = { "noise-brightness", 0, 100, 100 },
  [TT_NOISE_COLOR] = { "noise-color", 0, 100, 100 },
  [TT_SHARPNESS] = { "sharpness", 0, 100, 0 },
  [TT_SHARP_RADIUS] = { "sharp-radius", 0.5, 5, 2 },
  [TT_SHARP_THRESHOLD] = { "sharp-threshold", 0, 100, 10 },
  [TT_LUT_STRENGTH] = { "lut-strength", 0, 100, 100 },
  [TT_GRAIN] = { "grain", 0, 100, 0 },
  [TT_GRAIN_SIZE] = { "grain-size", 0, 100, 50 },
  [TT_VIGNETTE] = { "vignette", -100, 100, 0 },
  [TT_VIGNETTE_SIZE] = { "vignette-size", 0, 100, 50 },
  [TT_VIGNETTE_SOFTNESS] = { "vignette-softness", 0, 100, 50 },
  [TT_FILM_EXPOSURE] = { "film-exposure", -3, 3, 0 },
  [TT_FILM_PUSH] = { "film-push", -2, 2, 0 },
  [TT_FILM_GLOW] = { "film-glow", 0, 200, 100 },
  [TT_FILM_GRAIN] = { "film-grain", 0, 200, 100 },
  [TT_FILM_SIZE] = { "film-size", 5, 250, 36 },
  [TT_FILM_MIST] = { "film-mist", 0, 100, 0 },
  [TT_PRINT_BRIGHTNESS] = { "print-brightness", -100, 100, 0 },
  [TT_PRINT_CONTRAST] = { "print-contrast", -100, 100, 0 },
  [TT_PRINT_WARMTH] = { "print-warmth", -100, 100, 0 },
  [TT_PRINT_TINT] = { "print-tint", -100, 100, 0 },
  [TT_FRAME] = { "frame", 0, 1, 1 },
  [TT_LENS] = { "lens", 0, 1, 0 },
  [TT_LENS_FOCAL] = { "lens-focal", 0, 5000, 0 },
  [TT_TURN] = { "turn", 0, 7, 0 },
  [TT_STRAIGHTEN] = { "straighten", -45, 45, 0 },
  [TT_VERTICAL] = { "vertical", -100, 100, 0 },
  [TT_HORIZONTAL] = { "horizontal", -100, 100, 0 },
  [TT_CROP_SHAPE] = { "crop-shape", TT_SHAPE_ORIGINAL, TT_SHAPE_FIXED, TT_SHAPE_ORIGINAL },
  [TT_SHAPE_WIDTH] = { "shape-width", 0.1, 1000, 1 },
  [TT_SHAPE_HEIGHT] = { "shape-height", 0.1, 1000, 1 },
  [TT_CROP_ASPECT] = { "crop-aspect", 0.001, 1000, 1 },
  [TT_CROP_SIZE] = { "crop-size", 0.001, 2, 1 },
  [TT_CROP_X] = { "crop-x", 0, 1, 0.5 },
  [TT_CROP_Y] = { "crop-y", 0, 1, 0.5 },
};

static const char *CURVES[TT_CURVES] = {
  [TT_CURVE_RGB] = "rgb-curve", [TT_CURVE_RED] = "red-curve", [TT_CURVE_GREEN] = "green-curve",
  [TT_CURVE_BLUE] = "blue-curve", [TT_CURVE_CHROMA] = "chroma-curve", [TT_HUE_HUE] = "hue-hue",
  [TT_HUE_SAT] = "hue-sat", [TT_HUE_LUM] = "hue-lum", [TT_LUM_SAT] = "lum-sat", [TT_SAT_SAT] = "sat-sat",
  [TT_SAT_LUM] = "sat-lum" };
#define POINT "point-" // and its number from 1
#define LUT_NAME "lut"
#define FILM_NAME "film"
#define LENS_NAME "lens-name"
#define PAPER_NAME "paper"

/* darktable's own modules, and then the copies in the order they work in. The first ones
 * follow after DETAILS, those from CHROMA on after color balance rgb, and those from DARKER
 * on after the tone mappings. */
typedef enum _which_t
{
  EXPOSURE, TONES, WHITE, COLORS, FILMIC, SIGMOID, AGX, LUM_SAT,
  NOISE, HAZE, DETAILS, SHARPEN, GRAINS, LUT, VIGNETTE, FILM,
  LENS, PERSPECTIVE, TURN, CROP,
  DETAILS_HIGHS, DETAILS_MIDS, DETAILS_LOWS,
  CHROMA, HUES, SATURATIONS, SELECT, POINTS = SELECT + TT_POINTS, SHOW = POINTS + TT_POINTS, LAST_GRAY,
  DARKER, ENDS, CURVE, CHANNELS, BRIGHTER,
  MODULES
} _which_t;
#define COPIES DETAILS_HIGHS // the first one

/* op is darktable's name, and name the copy's, as darktable would show it */
static const struct { const char *op, *name; } NAMES[MODULES] = {
  [EXPOSURE] = { "exposure" }, [TONES] = { "toneequal" }, [WHITE] = { "channelmixerrgb" },
  [COLORS] = { "colorbalancergb" }, [FILMIC] = { "filmicrgb" }, [SIGMOID] = { "sigmoid" }, [AGX] = { "agx" },
  [LUM_SAT] = { "colorzones" },
  [NOISE] = { "denoiseprofile" }, [HAZE] = { "hazeremoval" }, [DETAILS] = { "contrastntexture" },
  [SHARPEN] = { "sharpen" }, [GRAINS] = { "grain" }, [LUT] = { "lut3d" }, [VIGNETTE] = { "vignette" },
  [FILM] = { "spektrafilm" },
  [LENS] = { "lens" }, [PERSPECTIVE] = { "ashift" }, [TURN] = { "flip" }, [CROP] = { "crop" },
  [DETAILS_HIGHS] = { "contrastntexture", "presence in highs" },
  [DETAILS_MIDS] = { "contrastntexture", "presence in mids" },
  [DETAILS_LOWS] = { "contrastntexture", "presence in lows" },
  [CHROMA] = { "satcurvergb", "chroma" },
  [HUES] = { "colorzones", "hue curves" },
  [SATURATIONS] = { "satcurvergb", "saturation curves" },
#define SELECT_AND_POINT(k) [SELECT + k - 1] = { "exposure", "range " #k }, [POINTS + k - 1] = { "colorbalancergb", "point color " #k }
  SELECT_AND_POINT(1), SELECT_AND_POINT(2), SELECT_AND_POINT(3), SELECT_AND_POINT(4),
  SELECT_AND_POINT(5), SELECT_AND_POINT(6), SELECT_AND_POINT(7), SELECT_AND_POINT(8),
  [SHOW] = { "colorbalancergb", "show the range" },
  [LAST_GRAY] = { "channelmixerrgb", "black and white" },
  [DARKER] = { "exposure", "HDR to curve" },
  [ENDS] = { "rgbcurve", "whites and blacks" },
  [CURVE] = { "rgbcurve", "tone curve" },
  [CHANNELS] = { "rgbcurve", "red, green, blue" },
  [BRIGHTER] = { "exposure", "HDR from curve" },
};
/* what is only for the view, and never stored */
static gboolean _only_shown(const _which_t which)
{
  return which == SHOW || which == DARKER || which == BRIGHTER;
}

struct adjust_t
{
  dt_develop_t *dev;
  int basis;
  tt_adjust start, stored;
  gboolean raw, monochrome;
  gboolean hdr; // the view can be brighter than white
  float scale;  // then the curves' modules go up to this many times white, else 1
  int shown;   // the point color whose range is shown, or -1
  gboolean whole; // the view shows what is around the crop, too
  tt_sheet sheet;
  gboolean coarse; // see adjust_refine()
  gboolean lean, level; // see adjust_lean()
  areas_t *areas;
  struct { dt_iop_module_t *module; gboolean enabled; void *params; dt_develop_blend_params_t blend; } original[MODULES];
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
  const float valid = isfinite(value) ? CLAMP(value, CONTROLS[c].low, CONTROLS[c].high) : CONTROLS[c].start;
  return c == TT_TURN || c == TT_CROP_SHAPE ? roundf(valid) : valid;
}

/* --------------------------------------------------------------- modules */

/* "rgbcurve" is darktable's own one and "rgbcurve/tone curve" a copy with that name */
dt_iop_module_t *bridge_module(dt_develop_t *dev, const char *name)
{
  const char *copy = strchr(name, '/');
  const size_t length = copy ? copy - name : strlen(name);
  for(GList *l = dev ? dev->iop : NULL; l; l = g_list_next(l))
  {
    dt_iop_module_t *m = l->data;
    if(strlen(m->op) == length && !strncmp(m->op, name, length)
       && (copy ? m->multi_priority > 0 && !strcmp(m->multi_name, copy + 1) : m->multi_priority == 0)) return m;
  }
  return NULL;
}

static const char *_name(const _which_t which, char full[64])
{
  if(which < COPIES) return NAMES[which].op;
  snprintf(full, 64, "%s/%s", NAMES[which].op, NAMES[which].name);
  return full;
}

/* the module that a copy comes right after, from those that are there */
static dt_iop_module_t *_before(const adjust_t *a, const _which_t which)
{
  // what the areas do comes before the last one of each group
  dt_iop_module_t *m = which == LAST_GRAY ? areas_last(a->areas, AREAS_EARLY)
                     : which == BRIGHTER ? areas_last(a->areas, AREAS_LATE) : NULL;
  if(m) return m;
  const _which_t first = which >= DARKER ? DARKER : which >= CHROMA ? CHROMA : COPIES;
  for(int k = which - 1; k >= (int)first; k--)
    if(a->original[k].module) return a->original[k].module;
  // the last of the tone mappings, also when another one is used
  return a->original[first == COPIES ? DETAILS : first == CHROMA ? COLORS : a->original[FILM].module ? FILM : FILMIC].module;
}

static void _remember(adjust_t *a, const _which_t which, dt_iop_module_t *m)
{
  a->original[which].module = m;
  a->original[which].enabled = m->enabled;
  a->original[which].params = bridge_copy(m->params, m->params_size);
  a->original[which].blend = *m->blend_params;
}

dt_iop_module_t *bridge_new_copy(dt_develop_t *dev, const char *op, const char *name, dt_iop_module_t *before)
{
  dt_iop_module_t *base = bridge_module(dev, op);
  if(!before || !base) return NULL;
  dt_pthread_mutex_lock(&dev->history_mutex);
  dt_iop_module_t *m = dt_dev_module_duplicate_ext(dev, base, FALSE);
  if(m)
  {
    dt_ioppr_move_iop_after(dev, m, before);
    dt_iop_reload_defaults(m);
    m->enabled = FALSE;
    g_strlcpy(m->multi_name, name, sizeof(m->multi_name));
    m->multi_name_hand_edited = TRUE;
    dev->full.pipe->changed |= DT_DEV_PIPE_REMOVE;
    dev->preview_pipe->changed |= DT_DEV_PIPE_REMOVE;
    dev->preview2.pipe->changed |= DT_DEV_PIPE_REMOVE;
  }
  dt_pthread_mutex_unlock(&dev->history_mutex);
  return m;
}

static dt_iop_module_t *_need(adjust_t *a, const _which_t which)
{
  if(a->original[which].module || which < COPIES) return a->original[which].module;
  dt_iop_module_t *m = bridge_new_copy(a->dev, NAMES[which].op, NAMES[which].name, _before(a, which));
  if(m) _remember(a, which, m);
  return m;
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
  // but the photo's own entries stay as they are, or nothing would know any more what it is without changes
  if((int)g_list_length(dev->history) <= basis) dev->history_sealed = TRUE;
  dt_dev_add_history_item_ext(dev, m, m->enabled, FALSE);
  dt_pthread_mutex_unlock(&dev->history_mutex);
}

/* ----------------------------------------------------------------- light */

/* Highlights and Shadows are curves from brightness to brightness, in stops from
 * middle gray. Between the two edges their effect grows from nothing to all of it:
 *
 *               begins at   all of it from    at 100     flattest part at 100
 *   Highlights    -0.3          +3.3         1.9 stops         0.26
 *   Shadows       +0.3          -3.3         1.9 stops         0.20
 *
 * So middle gray moves by about a tenth of a stop at most, and by nothing in a photo
 * where one lifts and the other one lowers.
 *
 * Shadows gets weaker again towards black, so that lifting them does not make black
 * gray. Both curves rise everywhere: what is brighter stays brighter.
 *
 * darktable's tone equalizer takes the result at nine brightnesses, one stop
 * apart, and joins them smoothly. It looks at the brightness of a whole area and
 * not of single pixels, and it follows edges. So details keep their contrast and
 * edges get no halo. It can't do more than 2 stops.
 *
 * Whites and Blacks come after the tone mapping: see curves_ends_nodes(). */
#define GRAY 0.1845f

static float _grow(const float x, const float from, const float to)
{
  const float t = CLAMP((x - from) / (to - from), 0.0f, 1.0f);
  return t * t * (3.0f - 2.0f * t);
}

/* The same with a straight part in the middle, which makes it less steep. */
#define EASE_IN 0.25f
#define EASE_OUT 0.15f
static float _rise(const float x, const float from, const float to)
{
  const float t = CLAMP((x - from) / (to - from), 0.0f, 1.0f), slope = 1.0f / (1.0f - 0.5f * (EASE_IN + EASE_OUT));
  if(t < EASE_IN) return slope * t * t / (2.0f * EASE_IN);
  if(t < 1.0f - EASE_OUT) return slope * (t - 0.5f * EASE_IN);
  return 1.0f - slope * (1.0f - t) * (1.0f - t) / (2.0f * EASE_OUT);
}

static float _light_curve(const float *v, const float x)
{
  return 0.019f * v[TT_HIGHLIGHTS] * _rise(x, -0.3f, 3.3f)
    + 0.019f * v[TT_SHADOWS] * _rise(x, 0.3f, -3.3f) * (1.0f - 0.4f * _grow(x, -3.3f, -6.3f));
}

/* In the first version all four worked in the tone equalizer and did much less. What
 * these numbers of then are now, for below and above 0: on a photo without other
 * changes it looks the same but for 3 of 100 steps of brightness at most. */
static const struct { const char *name; tt_control control; float below, above; } FIRST[] = {
  { "highlights", TT_HIGHLIGHTS, 0.69f, 0.65f }, { "shadows", TT_SHADOWS, 0.72f, 0.74f },
  { "whites", TT_WHITES, 0.56f, 0.35f }, { "blacks", TT_BLACKS, 0.17f, 0.19f },
};

static const char *TONE_NODES[9] = { "noise", "ultra_deep_blacks", "deep_blacks", "blacks", "shadows",
                                     "midtones", "highlights", "whites", "speculars" };
// puts the brightest a camera records at the last of the nine, see Exposure
#define NODES_AT -1.57f

/* The brightness that one of the nine works at, in stops from middle gray. The module takes the
 * length of the RGB vector for the brightness. */
float tt_step_stops(const int32_t step)
{
  return step - 8.0f - NODES_AT - log2f(sqrtf(3.0f) * GRAY);
}

/* What the nine steps add at one of the module's nine, in stops. Each step reaches the two
 * beside it on both sides: the module draws a smooth curve through its nine numbers, and
 * for one that stands out alone the curve swings to the other side next to it, by almost as
 * much as the number itself. With these it swings by 0.1 stops at most, and one step alone
 * at 100 never makes a darker thing brighter than a brighter one. */
static float _steps(const float *v, const int k)
{
  static const float reach[] = { 1.0f, 0.65f, 0.15f };
  float stops = 0.0f;
  for(int step = MAX(k - 2, 0); step <= MIN(k + 2, 8); step++) stops += 0.015f * v[TT_STEP_1 + step] * reach[abs(k - step)];
  return stops;
}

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

static void _valid_point(tt_point *p)
{
  if(p->state < TT_NO_POINT || p->state > TT_POINT_OFF || !isfinite(p->hue) || !isfinite(p->chroma)
     || !isfinite(p->lightness)) *p = (tt_point){ 0 };
  p->turn = isfinite(p->turn) ? CLAMP(p->turn, -180.0f, 180.0f) : 0.0f;
  p->saturation = isfinite(p->saturation) ? CLAMP(p->saturation, -100.0f, 100.0f) : 0.0f;
  p->light = isfinite(p->light) ? CLAMP(p->light, -100.0f, 100.0f) : 0.0f;
  p->range = isfinite(p->range) ? CLAMP(p->range, 0.0f, 100.0f) : 50.0f;
}

/* one that there is no data for here may be there again later, so it stays */
static void _valid_stock(char id[TT_STOCK])
{
  id[TT_STOCK - 1] = '\0';
  if(strpbrk(id, " =,")) id[0] = '\0';
}

void adjust_valid(tt_adjust *v)
{
  for(int c = 0; c < TT_CONTROLS; c++) v->values[c] = _valid(c, v->values[c]);
  for(int c = 0; c < TT_CURVES; c++) curves_valid(c, &v->curves[c]);
  for(int p = 0; p < TT_POINTS; p++) _valid_point(&v->points[p]);
  lut_valid(v->lut);
  _valid_stock(v->film);
  _valid_stock(v->paper);
  v->lens[TT_NAME - 1] = '\0';
}

/* the panels' switches, and what else is in them */
static const struct { tt_panel panel; tt_control power, first, last; } PANELS[] = {
  { TT_PANEL_LIGHT, TT_LIGHT, TT_TONE, TT_STEP_9 },
  { TT_PANEL_LIGHT, TT_LIGHT, TT_GRAY_TONE, TT_GRAY_CONTRAST },
  { TT_PANEL_WHITE_BALANCE, TT_WHITE_BALANCE, TT_WHITE_CHOSEN, TT_TINT },
  { TT_PANEL_COLOR, TT_COLOR, TT_BLACK_AND_WHITE, TT_HIGHS_REACH },
  { TT_PANEL_COLOR, TT_COLOR, TT_GRAY_RED, TT_GRAY_BLUE },
  { TT_PANEL_COLOR, TT_COLOR, TT_GRAY_LAST, TT_GRAY_LAST },
  { TT_PANEL_PRESENCE, TT_PRESENCE, TT_TEXTURE, TT_DEHAZE },
  { TT_PANEL_FINISH, TT_FINISH, TT_NOISE, TT_PRINT_TINT },
  { TT_PANEL_FRAME, TT_FRAME, TT_LENS, TT_CROP_Y } };

/* -1 for what only changes the view */
static int _panel_of(const tt_control c)
{
  for(size_t p = 0; p < G_N_ELEMENTS(PANELS); p++)
    if(c == PANELS[p].power || (c >= PANELS[p].first && c <= PANELS[p].last)) return PANELS[p].panel;
  return c == TT_TONE_CURVES || c == TT_PRESERVE_COLOR ? TT_PANEL_TONE_CURVES
    : c == TT_COLOR_CURVES || c == TT_SOFTNESS ? TT_PANEL_COLOR_CURVES
    : c == TT_POINT_COLOR ? TT_PANEL_POINT_COLOR : -1;
}

/* whether a part is the same in both */
static gboolean _same(const tt_adjust *a, const tt_adjust *b, const int part)
{
  if(part < TT_CONTROLS) return a->values[part] == b->values[part];
  if(part == TT_PART_LUT) return !strcmp(a->lut, b->lut);
  if(part == TT_PART_FILM) return !strcmp(a->film, b->film);
  if(part == TT_PART_PAPER) return !strcmp(a->paper, b->paper);
  if(part == TT_PART_LENS) return !strcmp(a->lens, b->lens);
  if(part >= TT_PART_RANGE(0)) return a->points[part - TT_PART_RANGE(0)].range == b->points[part - TT_PART_RANGE(0)].range;
  if(part >= TT_PART_POINT(0))
  {
    tt_point p = a->points[part - TT_PART_POINT(0)], q = b->points[part - TT_PART_POINT(0)];
    p.range = q.range = 0.0f;
    return !memcmp(&p, &q, sizeof(p));
  }
  const tt_shape *s = &a->curves[part - TT_CONTROLS], *t = &b->curves[part - TT_CONTROLS];
  const int count = CLAMP(s->count, 0, TT_CURVE_POINTS);
  return s->count == t->count && !memcmp(s->x, t->x, count * sizeof(float)) && !memcmp(s->y, t->y, count * sizeof(float));
}

int adjust_first_difference(const tt_adjust *a, const tt_adjust *b)
{
  for(int part = 0; part < TT_PARTS; part++)
    if(!_same(a, b, part)) return part;
  return -1;
}

/* What there is to do: panels that are switched off do nothing, and neither do curves
 * that black and white does not show. */
void adjust_effective(const adjust_t *a, const tt_adjust *from, tt_adjust *to)
{
  *to = *from;
  float *v = to->values;
  for(size_t p = 0; p < G_N_ELEMENTS(PANELS); p++)
    for(int c = PANELS[p].first; v[PANELS[p].power] == 0.0f && c <= (int)PANELS[p].last; c++)
      v[c] = a->start.values[c];
  if(v[TT_BLACK_AND_WHITE] != 0.0f && v[TT_GRAY_TONE] != 0.0f)
  {
    v[TT_TONE] = v[TT_GRAY_TONE];
    v[TT_CONTRAST] = v[TT_GRAY_CONTRAST];
  }
  v[TT_TONE] = roundf(v[TT_TONE]);
  v[TT_PRESERVE_COLOR] = roundf(v[TT_PRESERVE_COLOR]);
  if(a->raw && v[TT_TONE] == TT_AS_IN_FILE) v[TT_TONE] = TT_SMOOTH; // exactly one is on

  if(v[TT_FINISH] == 0.0f || v[TT_LUT_STRENGTH] == 0.0f) to->lut[0] = '\0';
  if(v[TT_FINISH] == 0.0f || !film_find(to->film, FALSE)) to->film[0] = '\0';
  if(to->film[0]) v[TT_GRAIN] = 0.0f; // it has its own
  if(v[TT_FRAME] == 0.0f) to->lens[0] = '\0';

  const gboolean gray = v[TT_BLACK_AND_WHITE] != 0.0f;
  for(int c = 0; c < TT_CURVES; c++)
  {
    tt_shape *shape = &to->curves[c];
    const gboolean colorful = c != TT_CURVE_RGB && c != TT_HUE_LUM && c != TT_SAT_LUM;
    if(v[c <= TT_CURVE_CHROMA ? TT_TONE_CURVES : TT_COLOR_CURVES] == 0.0f || (gray && colorful)
       || !curves_active(c, shape)) shape->count = 0;
  }
  for(int p = 0; p < TT_POINTS; p++)
  {
    tt_point *point = &to->points[p];
    if(gray) point->turn = point->saturation = 0.0f;
    if(v[TT_POINT_COLOR] == 0.0f || (p != a->shown && !point->turn && !point->saturation && !point->light))
      point->state = TT_NO_POINT;
  }
}

/* how far a point color reaches to each side of its hue, all hues being 1. See _reach() */
#define HUES_ALL(range) ((4.0f + 26.0f * (range)) / 360.0f)
#define HUES_SOFT(range) ((8.0f + 26.0f * (range)) / 360.0f)
/* more than darktable moves a hue that is not turned but gets more or less colorful,
 * or brighter */
#define HUES_APART (10.0f / 360.0f)

/* Whether another module has to find what this point color reaches, before the point
 * colors ahead of it change that: see _blending(). It would find the same if none
 * of them can reach these hues, neither where it begins nor where it turns them to. */
static gboolean _needs_finder(const tt_adjust *v, const int point)
{
  const tt_point *p = &v->points[point];
  if(p->state != TT_POINT_ON) return FALSE;
  const float own = HUES_ALL(p->range / 100.0f) + HUES_SOFT(p->range / 100.0f);
  for(int k = 0; k < point; k++)
  {
    const tt_point *other = &v->points[k];
    if(other->state != TT_POINT_ON) continue;
    const float turn = other->turn / 360.0f;
    const float reach = HUES_ALL(other->range / 100.0f) + HUES_SOFT(other->range / 100.0f) + 0.5f * fabsf(turn);
    if(fabsf(remainderf(p->hue - other->hue - 0.5f * turn, 1.0f)) < own + reach + HUES_APART) return TRUE;
  }
  return FALSE;
}

static void _put(dt_iop_module_t *m, void *params, const char *name, const double value)
{
  dt_introspection_type_t type;
  // without params it is only asked whether the module is needed
  void *p = params ? bridge_parameter(m, params, name, &type) : NULL;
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

static void _put_gray(const adjust_t *a, dt_iop_module_t *m, void *params, const float *v)
{
  dt_colormatrix_t to_xyz, to_rgb;
  if(!_to_xyz(a->dev, to_xyz, to_rgb)) return;
  // darktable mixes the three kinds of cones the eye has instead of red, green and
  // blue: find the mix that comes to the same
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

/* light times this, and nothing else that the module can do */
static void _put_exposure(dt_iop_module_t *m, void *params, const float stops)
{
  _put(m, params, "mode", 0);
  _put(m, params, "black", 0.0);
  _put(m, params, "exposure", stops);
  _put(m, params, "compensate_exposure_bias", FALSE);
  _put(m, params, "compensate_hilite_pres", FALSE);
}

/* ----------------------------------------------------------------- frame */

static gboolean _is_level(const double rotation, const double vertical, const double horizontal)
{
  return fmax(fabs(rotation), fmax(fabs(vertical), fabs(horizontal))) < ADJUST_LEAST_ANGLE;
}

static gboolean _put_perspective(const adjust_t *a, dt_iop_module_t *m, void *params, const tt_adjust *all)
{
  double rotation, vertical, horizontal;
  crop_straighten(&a->sheet, all, &rotation, &vertical, &horizontal);
  if(a->lean && _is_level(rotation, vertical, horizontal)) rotation = ADJUST_LEAST_ANGLE;
  if(rotation == 0.0 && vertical == 0.0 && horizontal == 0.0) return FALSE;
  _put(m, params, "rotation", rotation);
  _put(m, params, "lensshift_v", vertical);
  _put(m, params, "lensshift_h", horizontal);
  _put(m, params, "cropmode", 0); // the crop is a module of its own here
  return TRUE;
}

static gboolean _put_crop(const adjust_t *a, dt_iop_module_t *m, void *params, const tt_adjust *all)
{
  tt_outline o;
  tt_outline_of(&a->sheet, all, &o);
  if(o.width >= o.whole_width && o.height >= o.whole_height) return FALSE;
  // it counts whole pixels from these, and cuts off the rest
  _put(m, params, "cx", o.left ? (o.left + 0.25) / o.whole_width : 0.0);
  _put(m, params, "cy", o.top ? (o.top + 0.25) / o.whole_height : 0.0);
  _put(m, params, "cw", fmin(1.0, (o.left + o.width + 0.5) / o.whole_width));
  _put(m, params, "ch", fmin(1.0, (o.top + o.height + 0.5) / o.whole_height));
  // with a shape it would make the size a little smaller, but only in exports
  _put(m, params, "ratio_n", 0);
  _put(m, params, "ratio_d", 0);
  return TRUE;
}

/* if the crop is the one that the photo came with, from a camera set to 16:9 for example */
static gboolean _is_own_crop(const adjust_t *a, const float *v)
{
  for(int c = TT_TURN; c <= TT_CROP_Y; c++)
    if(v[c] != a->start.values[c]) return FALSE;
  return TRUE;
}

/* -------------------------------------------- presence, detail and finish */

/* Each of these writes what its sliders ask for and tells whether that is anything. */

/* darktable splits what is smaller than about 200 pixels into three bands that fade into
 * each other: around 100 pixels and more, 20, and 3, in a photo of 7000. Clarity is the
 * first one, and Texture the others. The finest band is mostly noise, so it gets
 * less. All of them follow edges, which is why there are no halos. */
static gboolean _put_details(dt_iop_module_t *m, void *params, const float texture_at, const float clarity_at)
{
  const float texture = texture_at / 100.0f, clarity = clarity_at / 100.0f;
  if(!texture && !clarity) return FALSE;
  _put(m, params, "gain_coarse", clarity * (clarity > 0.0f ? 1.2f : 0.75f));
  _put(m, params, "gain_medium", texture * (texture > 0.0f ? 1.0f : 0.7f) + clarity * (clarity > 0.0f ? 0.25f : 0.15f));
  _put(m, params, "gain_fine", texture * (texture > 0.0f ? 0.6f : 0.5f));
  return TRUE;
}

static gboolean _put_haze(dt_iop_module_t *m, void *params, const float *v)
{
  if(!v[TT_DEHAZE]) return FALSE;
  _put(m, params, "strength", v[TT_DEHAZE] / 100.0f);
  _put(m, params, "distance", 0.2f);
  return TRUE;
}

#define NOISE_BANDS 7

/* darktable knows how much noise the photo has from its camera and ISO, and smooths
 * what is not more than that, for each size of detail and for brightness and color on
 * their own. The number for each is y, from 0 to 1, and what counts is its square. The
 * strength is as much as fine foliage at ISO 6400 bears without looking painted. */
static gboolean _put_noise(dt_iop_module_t *m, void *params, const float *v)
{
  const float bright = v[TT_NOISE] / 100.0f * v[TT_NOISE_BRIGHTNESS] / 100.0f;
  const float color = v[TT_NOISE] / 100.0f * v[TT_NOISE_COLOR] / 100.0f;
  if(!bright && !color) return FALSE;
  _put(m, params, "mode", 1); // wavelets
  _put(m, params, "wavelet_color_mode", 1); // brightness and color
  _put(m, params, "strength", 1.2);
  for(int band = 0; band < NOISE_BANDS; band++)
  {
    char name[32];
    snprintf(name, sizeof(name), "y[4][%d]", band);
    _put(m, params, name, sqrtf(bright));
    snprintf(name, sizeof(name), "y[5][%d]", band);
    _put(m, params, name, sqrtf(color));
  }
  return TRUE;
}

static gboolean _put_sharpness(dt_iop_module_t *m, void *params, const float *v)
{
  if(!v[TT_SHARPNESS]) return FALSE;
  _put(m, params, "amount", v[TT_SHARPNESS] / 100.0f * 1.5f);
  _put(m, params, "radius", v[TT_SHARP_RADIUS]);
  _put(m, params, "threshold", v[TT_SHARP_THRESHOLD] / 20.0f);
  return TRUE;
}

static gboolean _put_grain(dt_iop_module_t *m, void *params, const float *v)
{
  if(!v[TT_GRAIN]) return FALSE;
  _put(m, params, "strength", v[TT_GRAIN] * 0.6f);
  // darktable's slider says ISO, from 200 to 6400 here
  _put(m, params, "scale", 200.0f * powf(32.0f, v[TT_GRAIN_SIZE] / 100.0f) / 213.2f);
  return TRUE;
}

static gboolean _put_vignette(dt_iop_module_t *m, void *params, const float *v)
{
  if(!v[TT_VIGNETTE]) return FALSE;
  const float size = v[TT_VIGNETTE_SIZE] / 100.0f, soft = v[TT_VIGNETTE_SOFTNESS] / 100.0f;
  _put(m, params, "brightness", -v[TT_VIGNETTE] / 100.0f * (v[TT_VIGNETTE] > 0.0f ? 0.8f : 0.5f));
  _put(m, params, "saturation", 0.0);
  _put(m, params, "scale", 130.0f - 110.0f * size);
  _put(m, params, "falloff_scale", 5.0f + 115.0f * soft);
  _put(m, params, "autoratio", TRUE); // as wide and as high as the photo
  _put(m, params, "unbound", TRUE);
  return TRUE;
}

/* A film, developed and then printed on paper or, if it is a slide, seen as it is.
 * It starts with the light in front of the camera and ends with a finished picture,
 * as the tone mappings do. */
static gboolean _put_film(dt_iop_module_t *m, void *params, const tt_adjust *all)
{
  const tt_stock *film = film_find(all->film, FALSE);
  if(!film) return FALSE;
  const float *v = all->values;
  const tt_stock *paper = film->slide ? NULL : film_find(all->paper, TRUE);
  if(!film->slide && !paper) paper = film_paper(film);
  uint32_t pack, table;
  film_data(&pack, &table);
  _put(m, params, "pack_hash", pack);
  _put(m, params, "lut_hash", table);
  _put(m, params, "film_hash", film_number(film));
  _put(m, params, "development_min", film_minutes(film));
  _put(m, params, "scan_film", !paper);
  // darkest and brightest as the slide has them, not as a scanner would
  _put(m, params, "scan_black_correction", !paper);
  _put(m, params, "scan_white_correction", !paper);
  _put(m, params, "paper_hash", paper ? film_number(paper) : 0);
  _put(m, params, "print_development_min", paper ? film_minutes(paper) : 0.0f);

  // darktable's push is also a stop less light on the film, which broke strong reds. Here it
  // is only the longer development. A print makes up for more or less light, as a lab does
  _put(m, params, "print_auto_exposure", paper != NULL);
  _put(m, params, "exposure_ev", (paper ? v[TT_FILM_EXPOSURE] : 0.0f) + v[TT_FILM_PUSH]);
  _put(m, params, "push_pull_stops", v[TT_FILM_PUSH]);
  _put(m, params, "halation_amount", v[TT_FILM_GLOW] / 100.0f);
  _put(m, params, "grain_on", v[TT_FILM_GRAIN] != 0.0f);
  _put(m, params, "grain_amount", v[TT_FILM_GRAIN] / 100.0f);
  _put(m, params, "film_format_mm", v[TT_FILM_SIZE]);
  _put(m, params, "diffusion_on", v[TT_FILM_MIST] != 0.0f);
  _put(m, params, "diffusion_strength", v[TT_FILM_MIST] / 100.0f);
  if(paper)
  {
    // more light on the paper makes it darker
    _put(m, params, "print_exposure_ev", -v[TT_PRINT_BRIGHTNESS] / 100.0f);
    _put(m, params, "print_contrast", exp2f(v[TT_PRINT_CONTRAST] / 100.0f));
    // and a filter in that light gives the print the opposite color
    _put(m, params, "filter_y", -v[TT_PRINT_WARMTH] * 0.3f);
    _put(m, params, "filter_m", -v[TT_PRINT_TINT] * 0.3f);
  }
  return TRUE;
}

/* one curve of a module: "curve_nodes[0]" and "curve_num_nodes[0]" and so on */
static void _put_nodes(dt_iop_module_t *m, void *params, const char *nodes, const char *number, const int index,
                       const nodes_t *n)
{
  char name[64];
  for(int k = 0; k < n->count; k++)
  {
    snprintf(name, sizeof(name), nodes, index, k, 'x');
    _put(m, params, name, n->x[k]);
    snprintf(name, sizeof(name), nodes, index, k, 'y');
    _put(m, params, name, n->y[k]);
  }
  snprintf(name, sizeof(name), number, index);
  _put(m, params, name, n->count);
}

static const nodes_t NEUTRAL = { .count = 2, .x = { 0.0f, 1.0f }, .y = { 0.5f, 0.5f } };

static void _put_colors(dt_iop_module_t *m, void *params, const char *nodes, const char *number, const int index,
                        const tt_curve which, const tt_adjust *v)
{
  nodes_t n = NEUTRAL;
  if(which < TT_CURVES && v->curves[which].count)
    curves_color_nodes(which, &v->curves[which], which == TT_CURVE_CHROMA ? 0.0f : v->values[TT_SOFTNESS], &n);
  _put_nodes(m, params, nodes, number, index, &n);
}

/* color zones: by is what it goes by, 0 brightness, 2 hue */
static void _put_zones(dt_iop_module_t *m, void *params, const int by, const tt_curve light, const tt_curve chroma,
                       const tt_curve hue, const tt_adjust *v)
{
  const tt_curve curves[3] = { light, chroma, hue };
  _put(m, params, "channel", by);
  _put(m, params, "strength", 0.0);
  // the hue curves have their own rule for what is almost gray, see _blending()
  _put(m, params, "mode", 1);
  _put(m, params, "splines_version", 1);
  for(int c = 0; c < 3; c++)
  {
    _put_colors(m, params, "curve[%d][%d].%c", "curve_num_nodes[%d]", c, curves[c], v);
    char name[32];
    snprintf(name, sizeof(name), "curve_type[%d]", c);
    _put(m, params, name, 2); // monotone
  }
}

/* a part of a range that is all in, and how far it takes to be all out */
static void _range(dt_develop_blend_params_t *b, const int channel, const float out_low, const float in_low,
                   const float in_high, const float out_high)
{
  float *p = b->blendif_parameters + 4 * channel;
  p[0] = out_low;
  p[1] = in_low;
  p[2] = in_high;
  p[3] = out_high;
  b->blendif |= 1u << channel;
}

/* Which colors a point color reaches: those with a hue close enough, that are not much
 * less colorful, and not much darker or brighter. A larger range is wider in all
 * three. softness makes the way from in to out longer than usual, or shorter. */
void adjust_reach(dt_develop_blend_params_t *b, const tt_point *p, const float softness)
{
  const float r = p->range / 100.0f;
  b->mask_mode = DEVELOP_MASK_ENABLED | DEVELOP_MASK_CONDITIONAL;
  b->blend_cst = DEVELOP_BLEND_CS_RGB_SCENE;
  b->blendif = 0;
  // darktable would divide these two by 100 first, and then not make short ramps right
  b->blendif_boost_factors[DEVELOP_BLENDIF_Jz_in] = b->blendif_boost_factors[DEVELOP_BLENDIF_Cz_in] = 0.0f;

  const float all = HUES_ALL(r), soft = HUES_SOFT(r) * softness;
  float low = p->hue - all, high = p->hue + all, from_low = low - soft, to_high = high + soft;
  // darktable's hues end at 0 and 1: no ramp can go over that, so it gets shorter
  if(from_low < 0.0f && low >= 0.0f) { if(low < 0.5f * soft) low = 0.0f; else from_low = 0.0f; }
  if(to_high > 1.0f && high <= 1.0f) { if(1.0f - high < 0.5f * soft) high = 1.0f; else to_high = 1.0f; }
  if(from_low >= 0.0f && to_high <= 1.0f)
    _range(b, DEVELOP_BLENDIF_hz_in, from_low, low, high, to_high);
  else
  {
    // the range itself goes over it: say what is out instead
    if(from_low < 0.0f) { from_low += 1.0f; low += 1.0f; }
    else { high -= 1.0f; to_high -= 1.0f; }
    _range(b, DEVELOP_BLENDIF_hz_in, high, to_high, from_low, low);
    b->blendif |= 1u << (DEVELOP_BLENDIF_hz_in + 16);
  }
  // no ramp is shorter than darktable can make it
  const float least = 0.00105f, c = fmaxf(p->chroma, 0.0005f), j = p->lightness;
  // where something of this color is out of focus against something dark, the edge is
  // darker and paler: it must fade out slowly, or a rim of the old color stays
  float from = c * 0.25f * powf(1.0f - r, 2.5f);
  const float to = fmaxf(c * (0.9f - 0.65f * r * r), from + least);
  if(softness != 1.0f) from = CLAMP(to - softness * (to - from), 0.0f, to - least);
  const float until = fmaxf(c * (1.25f + 2.5f * r), to + 0.0001f);
  _range(b, DEVELOP_BLENDIF_Cz_in, from, to, r > 0.9f ? 1.0f : until, r > 0.9f ? 1.0f : until + fmaxf(c * (0.4f + 2.0f * r) * softness, least));
  float dark = j * fmaxf(0.3f - 0.9f * r, 0.0f);
  const float bright = j * (1.35f + 3.0f * r), all_of_it = dark > 0.0f ? fmaxf(j * (0.6f - 0.8f * r), dark + least) : 0.0f;
  if(softness != 1.0f && dark > 0.0f) dark = CLAMP(all_of_it - softness * (all_of_it - dark), 0.0f, all_of_it - least);
  _range(b, DEVELOP_BLENDIF_Jz_in, dark, all_of_it,
         r > 0.75f ? 1.0f : bright, r > 0.75f ? 1.0f : bright + fmaxf(j * (0.5f + 2.0f * r) * softness, least));
}

/* Brightness from 0 to 1 is about what a photo looks like after Smooth, whose curve is
 * a bend like this one: middle gray stays where it is. Returns darktable's Jz. */
float adjust_as_Jz(const float brightness)
{
  const float shown = tt_curve_to_light(CLAMP(brightness, 0.0f, 0.9995f)), gray = 0.1845f, bend = 1.5f;
  const float at_gray = powf(gray, bend) * (1.0f - gray) / gray;
  const float light = powf(shown * at_gray / (1.0f - shown), 1.0f / bend);
  dt_aligned_pixel_t XYZ = { 0.95047f * light, light, 1.08883f * light, 0.0f }, JzAzBz;
  dt_XYZ_2_JzAzBz(XYZ, JzAzBz);
  return JzAzBz[0];
}

/* The part of the photo that is bright, dark, or in between. Where one of them fades out the
 * next one fades in, so all three together are the whole photo. */
static void _tones(const adjust_t *a, dt_develop_blend_params_t *b, const _which_t which)
{
  const float dark = adjust_as_Jz(0.2f), from_dark = adjust_as_Jz(0.45f);
  const float to_bright = adjust_as_Jz(0.55f), bright = adjust_as_Jz(0.8f);
  b->mask_mode = DEVELOP_MASK_ENABLED | DEVELOP_MASK_CONDITIONAL;
  b->blend_cst = DEVELOP_BLEND_CS_RGB_SCENE;
  b->blendif = 0;
  b->blendif_boost_factors[DEVELOP_BLENDIF_Jz_in] = 0.0f; // see adjust_reach()
  if(which == DETAILS_LOWS) _range(b, DEVELOP_BLENDIF_Jz_in, 0.0f, 0.0f, dark, from_dark);
  else if(which == DETAILS_MIDS) _range(b, DEVELOP_BLENDIF_Jz_in, dark, from_dark, to_bright, bright);
  else _range(b, DEVELOP_BLENDIF_Jz_in, to_bright, bright, 1.0f, 1.0f);
  b->blur_radius = a->coarse ? 0.0f : ADJUST_MASK_BLUR;
}

static void _reach(const adjust_t *a, dt_develop_blend_params_t *b, const tt_point *p)
{
  adjust_reach(b, p, 1.0f);
  b->blur_radius = a->coarse ? 0.0f : ADJUST_MASK_BLUR;
}

/* The mask of one module for another. b is the second one's. */
void adjust_same_mask(dt_develop_blend_params_t *b, const dt_iop_module_t *m, const gboolean inverted)
{
  b->mask_mode = DEVELOP_MASK_ENABLED | DEVELOP_MASK_RASTER;
  g_strlcpy(b->raster_mask_source, m->op, sizeof(b->raster_mask_source));
  b->raster_mask_instance = m->multi_priority;
  b->raster_mask_id = BLEND_RASTER_ID;
  b->raster_mask_invert = inverted;
}

static void _same_mask(const adjust_t *a, dt_develop_blend_params_t *b, const _which_t of, const gboolean inverted)
{
  adjust_same_mask(b, a->original[of].module, inverted);
}

/* gray has no hue that could be told from noise */
void adjust_colorful(dt_develop_blend_params_t *b)
{
  const float whole = 128.0f * M_SQRT2_F;
  b->mask_mode = DEVELOP_MASK_ENABLED | DEVELOP_MASK_CONDITIONAL;
  b->blend_cst = DEVELOP_BLEND_CS_LAB;
  b->blendif = 0;
  _range(b, DEVELOP_BLENDIF_C_in, CURVES_GRAY / whole, CURVES_COLORFUL / whole, 1.0f, 1.0f);
}

/* How much of a module's result counts where.
 *
 * Several point colors: each has a module before all of them that only finds its
 * range, so that all go by the colors the photo had. What one does is never what
 * the next one looks for, and where ranges overlap everything adds up. One whose hues
 * none before it can reach needs no other module for this. */
static void _blending(const adjust_t *a, const _which_t which, const tt_adjust *v, dt_develop_blend_params_t *b)
{
  if(which == LUT)
  {
    b->mask_mode = DEVELOP_MASK_ENABLED;
    b->blend_cst = DEVELOP_BLEND_CS_RGB_SCENE;
    b->opacity = v->values[TT_LUT_STRENGTH];
  }
  else if(which >= DETAILS_HIGHS && which <= DETAILS_LOWS)
    _tones(a, b, which);
  else if(which == HUES)
  {
    adjust_colorful(b);
    b->blur_radius = a->coarse ? 0.0f : ADJUST_MASK_BLUR;
  }
  else if(which >= SELECT && which < SELECT + TT_POINTS)
    _reach(a, b, &v->points[which - SELECT]);
  else if(which >= POINTS && which < POINTS + TT_POINTS)
  {
    if(_needs_finder(v, which - POINTS)) _same_mask(a, b, which - POINTS + SELECT, FALSE);
    else _reach(a, b, &v->points[which - POINTS]);
  }
  else if(which == SHOW)
    _same_mask(a, b, _needs_finder(v, a->shown) ? SELECT + a->shown : POINTS + a->shown, TRUE);
}

/* params holds what darktable chose for the photo and becomes what the module
 * needs; returns whether the module is on. scale: see adjust_t */
static gboolean _settings(const adjust_t *a, const _which_t which, const tt_adjust *all, const float scale,
                          void *params)
{
  dt_iop_module_t *m = a->original[which].module;
  const float *v = all->values;
  const gboolean on = a->original[which].enabled, gray = v[TT_BLACK_AND_WHITE] != 0.0f;
  const gboolean curved = all->curves[TT_CURVE_RGB].count > 0;
  const gboolean channels = all->curves[TT_CURVE_RED].count || all->curves[TT_CURVE_GREEN].count
    || all->curves[TT_CURVE_BLUE].count;

  if(which >= SELECT && which < SELECT + TT_POINTS)
  {
    if(!_needs_finder(all, which - SELECT)) return FALSE;
    _put_exposure(m, params, 0.0f); // only its mask counts
    return TRUE;
  }
  if(which >= POINTS && which < POINTS + TT_POINTS)
  {
    const tt_point *p = &all->points[which - POINTS];
    if(p->state != TT_POINT_ON) return FALSE;
    _put(m, params, "hue_angle", p->turn);
    _put(m, params, "saturation_global", p->saturation / 100.0f);
    // 50 is one stop. Darktable's number is a factor for brightness as it is seen
    _put(m, params, "brilliance_global", exp2f(p->light / 50.0f / 2.3f) - 1.0f);
    return TRUE;
  }
  switch(which)
  {
    case LUM_SAT:
      if(!all->curves[TT_LUM_SAT].count) return on;
      _put_zones(m, params, 0, TT_CURVES, TT_LUM_SAT, TT_CURVES, all);
      return TRUE;

    case HUES:
      if(!all->curves[TT_HUE_HUE].count && !all->curves[TT_HUE_SAT].count && !all->curves[TT_HUE_LUM].count) return FALSE;
      _put_zones(m, params, 2, TT_HUE_LUM, TT_HUE_SAT, TT_HUE_HUE, all);
      return TRUE;

    case CHROMA:
    case SATURATIONS:
    {
      const tt_curve saturation = which == CHROMA ? TT_CURVE_CHROMA : TT_SAT_SAT;
      const tt_curve light = which == CHROMA ? TT_CURVES : TT_SAT_LUM;
      if(!all->curves[saturation].count && (light == TT_CURVES || !all->curves[light].count)) return FALSE;
      _put_colors(m, params, "channel[%d].curve[%d].%c", "channel[%d].curve_num_nodes", 0, saturation, all);
      _put_colors(m, params, "channel[%d].curve[%d].%c", "channel[%d].curve_num_nodes", 1, light, all);
      _put(m, params, "channel[0].curve_type", 2);
      _put(m, params, "channel[1].curve_type", 2);
      return TRUE;
    }

    case SHOW:
      if(a->shown < 0 || all->points[a->shown].state != TT_POINT_ON) return FALSE;
      _put(m, params, "saturation_global", -1.0);
      _put(m, params, "brilliance_global", -0.35);
      return TRUE;

    case LAST_GRAY:
      if(!gray || a->monochrome || v[TT_GRAY_LAST] == 0.0f) return FALSE;
      _put(m, params, "illuminant", DT_ILLUMINANT_PIPE);
      _put(m, params, "adaptation", DT_ADAPTATION_CAT16);
      _put_gray(a, m, params, v);
      return TRUE;

    case DARKER:
    case BRIGHTER:
      if(scale <= 1.0f) return FALSE;
      _put_exposure(m, params, which == DARKER ? -log2f(scale) : log2f(scale));
      return TRUE;

    case ENDS:
    {
      if(!v[TT_WHITES] && !v[TT_BLACKS]) return FALSE;
      nodes_t n;
      curves_ends_nodes(v[TT_WHITES], v[TT_BLACKS], scale, &n);
      _put(m, params, "compensate_middle_grey", FALSE);
      _put(m, params, "curve_autoscale", 0);
      // colors stay the same, and none gets brighter than white
      _put(m, params, "preserve_colors", DT_RGB_NORM_MAX);
      _put_nodes(m, params, "curve_nodes[%d][%d].%c", "curve_num_nodes[%d]", 0, &n);
      _put(m, params, "curve_type[0]", 2);
      return TRUE;
    }

    case CURVE:
    case CHANNELS:
    {
      if(which == CURVE ? !curved : !channels) return FALSE;
      _put(m, params, "compensate_middle_grey", FALSE);
      _put(m, params, "curve_autoscale", which == CURVE ? 0 : 1);
      // the brightness is what the curve goes by, and the color stays the same
      static const int norms[] = { DT_RGB_NORM_NONE, DT_RGB_NORM_LUMINANCE, DT_RGB_NORM_MAX };
      _put(m, params, "preserve_colors", which == CURVE ? norms[(int)v[TT_PRESERVE_COLOR]] : DT_RGB_NORM_NONE);
      for(int c = 0; c < 3; c++)
      {
        const tt_shape *shape = &all->curves[which == CURVE ? TT_CURVE_RGB : TT_CURVE_RED + c];
        nodes_t n = { .count = 2, .x = { 0.0f, 1.0f }, .y = { 0.0f, 1.0f } };
        if(shape->count && (which == CHANNELS || c == 0)) curves_tone_nodes(shape, scale, &n);
        _put_nodes(m, params, "curve_nodes[%d][%d].%c", "curve_num_nodes[%d]", c, &n);
        char name[32];
        snprintf(name, sizeof(name), "curve_type[%d]", c);
        _put(m, params, name, 2);
      }
      return TRUE;
    }

    case EXPOSURE:
      if(v[TT_EXPOSURE] == 0.0f) return on;
      _put(m, params, "exposure", _get(m, params, "exposure") + v[TT_EXPOSURE]);
      return TRUE;

    case TONES:
    {
      gboolean any = v[TT_HIGHLIGHTS] != 0.0f || v[TT_SHADOWS] != 0.0f;
      for(int k = 0; k < 9; k++) any |= v[TT_STEP_1 + k] != 0.0f;
      if(!any) return on;
      for(int k = 0; k < 9; k++)
        _put(m, params, TONE_NODES[k], CLAMP(_light_curve(v, tt_step_stops(k)) + _steps(v, k), -2.0f, 2.0f));
      _put(m, params, "exposure_boost", NODES_AT);
      return TRUE;
    }

    case WHITE:
    {
      const gboolean chosen = v[TT_WHITE_CHOSEN] != 0.0f && !a->monochrome;
      const gboolean mix = gray && v[TT_GRAY_LAST] == 0.0f;
      if(!chosen && !mix) return on;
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
      if(mix) _put_gray(a, m, params, v);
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

    case NOISE: return _put_noise(m, params, v) || on;
    case HAZE: return _put_haze(m, params, v) || on;
    case DETAILS: return _put_details(m, params, v[TT_TEXTURE], v[TT_CLARITY]) || on;
    case DETAILS_HIGHS: return _put_details(m, params, v[TT_TEXTURE_HIGHS], v[TT_CLARITY_HIGHS]);
    case DETAILS_MIDS: return _put_details(m, params, v[TT_TEXTURE_MIDS], v[TT_CLARITY_MIDS]);
    case DETAILS_LOWS: return _put_details(m, params, v[TT_TEXTURE_LOWS], v[TT_CLARITY_LOWS]);
    case SHARPEN: return _put_sharpness(m, params, v) || on;
    case GRAINS: return _put_grain(m, params, v) || on;
    case VIGNETTE: return !a->whole && (_put_vignette(m, params, v) || on);

    case LENS: return v[TT_LENS] != 0.0f && (!all->lens[0] || lens_put(m, params, all->lens, v[TT_LENS_FOCAL]));
    case PERSPECTIVE: return _put_perspective(a, m, params, all) || on;
    case TURN:
      if(v[TT_TURN] != 0.0f) _put(m, params, "orientation", crop_turned(a->sheet.turned, v[TT_TURN]));
      return on || v[TT_TURN] != 0.0f;
    case CROP:
      if(a->whole) return FALSE;
      return _is_own_crop(a, v) ? on : _put_crop(a, m, params, all);

    case LUT:
    {
      if(!all->lut[0]) return on;
      dt_introspection_type_t type;
      char *path = params ? bridge_parameter(m, params, "filepath[0]", &type) : NULL;
      if(path) g_strlcpy(path, all->lut, TT_NAME);
      return TRUE;
    }

    case FILM: return _put_film(m, params, all);

    default: // one of the tone mappings
    {
      if(all->film[0]) return FALSE;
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

static void _cones(const float temperature, const float tint, dt_aligned_pixel_t LMS)
{
  float x, y;
  dt_aligned_pixel_t XYZ;
  tt_white_to_xy(temperature, tint, &x, &y);
  illuminant_xy_to_XYZ(x, y, XYZ);
  convert_any_XYZ_to_LMS(XYZ, LMS, DT_ADAPTATION_CAT16);
}

void adjust_put_light(dt_iop_module_t *m, void *params, const float *v, const float *whole)
{
  dt_aligned_pixel_t area, photo, white = { D50xyY.x, D50xyY.y }, XYZ;
  _cones(v[TT_TEMPERATURE], v[TT_TINT], area);
  _cones(whole[TT_TEMPERATURE], whole[TT_TINT], photo);
  illuminant_xy_to_XYZ(white[0], white[1], XYZ);
  convert_any_XYZ_to_LMS(XYZ, white, DT_ADAPTATION_CAT16);
  for(int c = 0; c < 3; c++) white[c] *= area[c] / photo[c];
  convert_any_LMS_to_XYZ(white, XYZ, DT_ADAPTATION_CAT16);
  const float sum = XYZ[0] + XYZ[1] + XYZ[2];
  _put(m, params, "illuminant", DT_ILLUMINANT_CUSTOM);
  _put(m, params, "x", XYZ[0] / sum);
  _put(m, params, "y", XYZ[1] / sum);
  _put(m, params, "adaptation", DT_ADAPTATION_CAT16);
}

gboolean adjust_settings(const adjust_t *a, const char *name, const tt_adjust *effective, dt_iop_module_t *m, void *params)
{
  char full[64];
  int which = 0;
  while(which < MODULES && strcmp(_name(which, full), name)) which++;
  if(which == MODULES) return FALSE;
  adjust_t *as = bridge_copy(a, sizeof(adjust_t));
  as->original[which].module = m;
  as->original[which].enabled = FALSE;
  const gboolean on = _settings(as, which, effective, a->scale, params);
  g_free(as);
  return on;
}

gboolean adjust_view(adjust_t *a, const gboolean hdr, const int shown, const gboolean whole)
{
  const gboolean changed = hdr != a->hdr || shown != a->shown || whole != a->whole;
  a->whole = whole;
  a->hdr = hdr;
  a->shown = shown;
  return changed;
}

const tt_sheet *adjust_sheet(const adjust_t *a)
{
  return &a->sheet;
}

uint64_t adjust_geometry(const adjust_t *a)
{
  dt_hash_t hash = DT_INITHASH;
  for(int k = LENS; k <= CROP; k++)
  {
    const dt_iop_module_t *m = a->original[k].module;
    if(!m || !m->enabled) continue;
    hash = dt_hash(hash, &k, sizeof(k));
    hash = dt_hash(hash, m->params, m->params_size);
  }
  return hash;
}

float adjust_scale(const adjust_t *a)
{
  return a->scale;
}

static float _scale_for(const tt_adjust *effective)
{
  float scale = 1.0f;
  for(int c = 0; c <= TT_CURVE_BLUE; c++)
    if(effective->curves[c].count) scale = fmaxf(scale, curves_tone_scale(&effective->curves[c]));
  const float whites = effective->values[TT_WHITES], blacks = effective->values[TT_BLACKS];
  if(whites || blacks) scale = fmaxf(scale, curves_ends_scale(whites, blacks));
  return scale;
}

gboolean adjust_apply(adjust_t *a, const tt_adjust *values, const areas_list_t *areas)
{
  tt_adjust v;
  gboolean changed = FALSE;
  a->scale = 1.0f;
  for(int k = 0; areas && a->hdr && k < areas->count; k++)
  {
    if(!areas_works(&areas->area[k])) continue;
    adjust_effective(a, &areas->area[k].adjust, &v);
    a->scale = fmaxf(a->scale, _scale_for(&v));
  }
  adjust_effective(a, values, &v);
  double rotation, vertical, horizontal;
  crop_straighten(&a->sheet, &v, &rotation, &vertical, &horizontal);
  a->level = a->lean && _is_level(rotation, vertical, horizontal);
  if(a->hdr) a->scale = fmaxf(a->scale, _scale_for(&v));
  for(int k = 0; k < MODULES; k++)
  {
    // only to find out whether a copy is needed at all
    dt_iop_module_t *m = a->original[k].module;
    const gboolean there = m != NULL;
    if(!there && k < COPIES) continue;
    if(!there && !_settings(a, k, &v, a->scale, NULL)) continue;
    if(!there && !(m = _need(a, k))) continue;
    void *params = bridge_copy(a->original[k].params, m->params_size);
    dt_develop_blend_params_t blend = a->original[k].blend;
    const gboolean enabled = _settings(a, k, &v, a->scale, params);
    if((k >= COPIES || k == LUT) && enabled) _blending(a, k, &v, &blend);
    if(enabled != m->enabled || memcmp(params, m->params, m->params_size)
       || memcmp(&blend, m->blend_params, sizeof(blend)))
    {
      memcpy(m->params, params, m->params_size);
      if(memcmp(&blend, m->blend_params, sizeof(blend))) dt_iop_commit_blend_params(m, &blend, NULL);
      m->enabled = enabled;
      adjust_commit(a->dev, m, a->basis);
      changed = TRUE;
    }
    g_free(params);
  }
  return areas_apply(a->areas, areas, &v) || changed;
}

/* the ones with a mask of their own */
static gboolean _finds(const adjust_t *a, const int k)
{
  const gboolean finds = k == HUES || (k >= DETAILS_HIGHS && k <= DETAILS_LOWS) || (k >= SELECT && k < POINTS + TT_POINTS);
  const dt_iop_module_t *m = finds ? a->original[k].module : NULL;
  return m && m->enabled && m->blend_params->mask_mode & DEVELOP_MASK_CONDITIONAL;
}

gboolean adjust_refines(const adjust_t *a)
{
  for(int k = 0; k < MODULES; k++)
    if(_finds(a, k)) return TRUE;
  return areas_refines(a->areas);
}

gboolean adjust_lean(adjust_t *a, const gboolean lean)
{
  const gboolean changed = lean != a->lean;
  a->lean = lean;
  return changed;
}

gboolean adjust_is_level(const adjust_t *a)
{
  return a->level;
}

gboolean adjust_refine(adjust_t *a, const gboolean fine)
{
  if(a->coarse == !fine) return FALSE;
  a->coarse = !fine;
  gboolean changed = FALSE;
  for(int k = 0; k < MODULES; k++)
  {
    if(!_finds(a, k)) continue;
    dt_iop_module_t *m = a->original[k].module;
    dt_develop_blend_params_t blend = *m->blend_params;
    blend.blur_radius = fine ? ADJUST_MASK_BLUR : 0.0f;
    dt_iop_commit_blend_params(m, &blend, NULL);
    adjust_commit(a->dev, m, a->basis);
    changed = TRUE;
  }
  return areas_refine(a->areas, fine) || changed;
}

static _which_t _which(const adjust_t *a, const tt_adjust *values, const int part)
{
  tt_adjust v;
  if(part == TT_PART_LUT) return LUT;
  if(part == TT_PART_FILM || part == TT_PART_PAPER) return FILM;
  if(part == TT_PART_LENS) return LENS;
  if(part >= TT_PART_RANGE(0))
  {
    // most point colors find their range themselves, see _blending()
    adjust_effective(a, values, &v);
    const int p = part - TT_PART_RANGE(0);
    return _needs_finder(&v, p) ? SELECT + p : POINTS + p;
  }
  if(part >= TT_PART_POINT(0)) return POINTS + part - TT_PART_POINT(0);
  if(part >= TT_CONTROLS)
    switch((tt_curve)(part - TT_CONTROLS))
    {
      case TT_CURVE_RGB: return CURVE;
      case TT_CURVE_RED: case TT_CURVE_GREEN: case TT_CURVE_BLUE: return CHANNELS;
      case TT_CURVE_CHROMA: return CHROMA;
      case TT_LUM_SAT: return LUM_SAT;
      case TT_SAT_SAT: case TT_SAT_LUM: return SATURATIONS;
      default: return HUES;
    }
  if(part >= TT_STEP_1 && part <= TT_STEP_9) return TONES;
  adjust_effective(a, values, &v);
  switch((tt_control)part)
  {
    case TT_LIGHT: case TT_EXPOSURE: return EXPOSURE;
    case TT_HIGHLIGHTS: case TT_SHADOWS: return TONES;
    case TT_WHITES: case TT_BLACKS: return ENDS;
    case TT_TONE: case TT_CONTRAST: case TT_GRAY_TONE: case TT_GRAY_CONTRAST:
    {
      const int tone = v.values[TT_TONE];
      if(v.film[0]) return FILM;
      return tone == TT_AS_IN_FILE ? SIGMOID : TONES_OF[tone].which;
    }
    case TT_GRAY_RED: case TT_GRAY_GREEN: case TT_GRAY_BLUE:
      return v.values[TT_GRAY_LAST] != 0.0f ? LAST_GRAY : WHITE;
    case TT_WHITE_BALANCE: case TT_WHITE_CHOSEN: case TT_TEMPERATURE: case TT_TINT:
    case TT_COLOR: case TT_BLACK_AND_WHITE: return WHITE;
    case TT_TONE_CURVES: return CHROMA;
    case TT_PRESERVE_COLOR: return CURVE;
    case TT_COLOR_CURVES: case TT_SOFTNESS: return HUES;
    case TT_POINT_COLOR: return POINTS;
    case TT_PRESENCE: case TT_DEHAZE: return HAZE;
    case TT_TEXTURE: case TT_CLARITY: return DETAILS;
    case TT_TEXTURE_HIGHS: case TT_CLARITY_HIGHS: return DETAILS_HIGHS;
    case TT_TEXTURE_MIDS: case TT_CLARITY_MIDS: return DETAILS_MIDS;
    case TT_TEXTURE_LOWS: case TT_CLARITY_LOWS: return DETAILS_LOWS;
    case TT_FINISH: case TT_NOISE: case TT_NOISE_BRIGHTNESS: case TT_NOISE_COLOR: return NOISE;
    case TT_SHARPNESS: case TT_SHARP_RADIUS: case TT_SHARP_THRESHOLD: return SHARPEN;
    case TT_LUT_STRENGTH: return LUT;
    case TT_GRAIN: case TT_GRAIN_SIZE: return GRAINS;
    case TT_VIGNETTE: case TT_VIGNETTE_SIZE: case TT_VIGNETTE_SOFTNESS: return VIGNETTE;
    case TT_FILM_EXPOSURE: case TT_FILM_PUSH: case TT_FILM_GLOW: case TT_FILM_GRAIN: case TT_FILM_SIZE: case TT_FILM_MIST:
    case TT_PRINT_BRIGHTNESS: case TT_PRINT_CONTRAST: case TT_PRINT_WARMTH: case TT_PRINT_TINT: return FILM;
    case TT_FRAME: case TT_LENS: case TT_LENS_FOCAL: return LENS;
    case TT_STRAIGHTEN: case TT_VERTICAL: case TT_HORIZONTAL: return PERSPECTIVE;
    case TT_TURN: return TURN;
    case TT_CROP_SHAPE: case TT_SHAPE_WIDTH: case TT_SHAPE_HEIGHT: case TT_CROP_ASPECT: case TT_CROP_SIZE:
    case TT_CROP_X: case TT_CROP_Y: return CROP;
    default: return COLORS;
  }
}

void adjust_module(const adjust_t *a, const tt_adjust *values, const int part, char name[64])
{
  char full[64];
  g_strlcpy(name, _name(_which(a, values, part), full), 64);
}

float adjust_around(const adjust_t *a)
{
  static const _which_t looks_around[] = { TONES, NOISE, HAZE, DETAILS, DETAILS_HIGHS, DETAILS_MIDS, DETAILS_LOWS, SHARPEN };
  float most = 0.0f;
  gboolean far;
  if(areas_look_around(a->areas, &far)) most = far ? 0.04f * MAX(a->dev->image_storage.width, a->dev->image_storage.height) : 40.0f;
  for(size_t k = 0; k < G_N_ELEMENTS(looks_around); k++)
  {
    dt_iop_module_t *m = a->original[looks_around[k]].module;
    if(!m || !m->enabled) continue;
    most = fmaxf(most, 40.0f);
    // the largest details are found relative to the photo's size
    if(!strcmp(m->op, NAMES[DETAILS].op) && _get(m, NULL, "gain_coarse") != 0.0)
      most = 0.04f * MAX(a->dev->image_storage.width, a->dev->image_storage.height);
  }
  return most;
}

/* the first of the modules that another one uses the mask of, or NULL */
static dt_iop_module_t *_first_mask(const adjust_t *a, const dt_iop_module_t *before, gboolean *is_mask)
{
  dt_iop_module_t *first = NULL;
  for(int k = 0; k < TT_POINTS + TT_AREAS; k++)
  {
    dt_iop_module_t *mask = k < TT_POINTS ? a->original[SELECT + k].module : areas_mask_of(a->areas, k - TT_POINTS + 1);
    if(!mask || !mask->enabled) continue;
    *is_mask |= mask == before;
    if(!first || mask->iop_order < first->iop_order) first = mask;
  }
  return first;
}

gboolean adjust_uses_masks(const adjust_t *a)
{
  gboolean is_mask;
  return _first_mask(a, NULL, &is_mask) != NULL;
}

dt_iop_module_t *adjust_begins_at(const adjust_t *a, dt_iop_module_t *m)
{
  if(!m) return NULL;
  const dt_iop_module_t *before = NULL;
  for(GList *l = a->dev->iop; l; l = g_list_next(l))
  {
    const dt_iop_module_t *other = l->data;
    if(other->enabled && other->iop_order < m->iop_order && (!before || other->iop_order > before->iop_order)) before = other;
  }
  gboolean is_mask = FALSE;
  dt_iop_module_t *first = _first_mask(a, before, &is_mask);
  return is_mask ? first : m;
}

int adjust_place(const adjust_t *a, const char *name)
{
  char full[64];
  for(int k = COPIES; k < MODULES; k++)
    if(!strcmp(name, _name(k, full))) return _before(a, k)->iop_order + 1;
  return areas_place(a->areas, name);
}

int adjust_order(const adjust_t *a, const tt_curve curve)
{
  const _which_t which = curve == TT_CURVES ? SELECT : _which(a, NULL, TT_PART_CURVE(curve));
  if(which < COPIES) return a->original[which].module->iop_order;
  // the one that changes the values for the tone curves is not a part of the photo
  return _before(a, which)->iop_order + 1;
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

/* only what is not at its start, as in "exposure=0.5 contrast=20
 * rgb-curve=0:0,0.5:0.6,1:1 point-1=on,0.1,0.01,0.008,20,0,0,50" */
static void _add_number(GString *text, const char *before, const float value)
{
  char number[G_ASCII_DTOSTR_BUF_SIZE];
  g_ascii_formatd(number, sizeof(number), "%.9g", value);
  g_string_append_printf(text, "%s%s", before, number);
}

static char *_stored_text(const dt_imgid_t id, int *basis);

char *adjust_look(const adjust_t *a, const tt_adjust *values)
{
  GString *text = g_string_new(NULL);
  for(int c = 0; c < TT_CONTROLS; c++)
  {
    // how a color is preserved is always told, see adjust_begin()
    if(values->values[c] == a->start.values[c] && !(c == TT_PRESERVE_COLOR && values->curves[TT_CURVE_RGB].count)) continue;
    g_string_append_printf(text, "%s%s", text->len ? " " : "", CONTROLS[c].name);
    _add_number(text, "=", values->values[c]);
  }
  for(int c = 0; c < TT_CURVES; c++)
  {
    const tt_shape *s = &values->curves[c];
    if(!s->count) continue;
    g_string_append_printf(text, "%s%s", text->len ? " " : "", CURVES[c]);
    for(int k = 0; k < s->count; k++)
    {
      _add_number(text, k ? "," : "=", s->x[k]);
      _add_number(text, ":", s->y[k]);
    }
  }
  if(values->lut[0])
  {
    char *name = g_uri_escape_string(values->lut, "/", TRUE);
    g_string_append_printf(text, "%s" LUT_NAME "=%s", text->len ? " " : "", name);
    g_free(name);
  }
  if(values->lens[0])
  {
    char *name = g_uri_escape_string(values->lens, "/|", TRUE);
    g_string_append_printf(text, "%s" LENS_NAME "=%s", text->len ? " " : "", name);
    g_free(name);
  }
  if(values->film[0]) g_string_append_printf(text, "%s" FILM_NAME "=%s", text->len ? " " : "", values->film);
  if(values->paper[0]) g_string_append_printf(text, "%s" PAPER_NAME "=%s", text->len ? " " : "", values->paper);
  for(int p = 0; p < TT_POINTS; p++)
  {
    const tt_point *q = &values->points[p];
    if(q->state == TT_NO_POINT) continue;
    g_string_append_printf(text, "%s" POINT "%d=%s", text->len ? " " : "", p + 1, q->state == TT_POINT_ON ? "on" : "off");
    const float numbers[] = { q->hue, q->chroma, q->lightness, q->turn, q->saturation, q->light, q->range };
    for(size_t k = 0; k < G_N_ELEMENTS(numbers); k++) _add_number(text, ",", numbers[k]);
  }
  return g_string_free(text, FALSE);
}

static void _curve_from_text(const char *text, const tt_curve which, tt_shape *s)
{
  s->count = 0;
  while(s->count < TT_CURVE_POINTS)
  {
    char *end = NULL;
    s->x[s->count] = g_ascii_strtod(text, &end);
    if(end == text || *end != ':') break;
    text = end + 1;
    s->y[s->count] = g_ascii_strtod(text, &end);
    if(end == text) break;
    s->count++;
    if(*end != ',') break;
    text = end + 1;
  }
  curves_valid(which, s);
}

static void _point_from_text(const char *text, tt_point *p)
{
  char **parts = g_strsplit(text, ",", -1);
  float n[7] = { 0.0f };
  if(g_strv_length(parts) == 8)
  {
    for(int k = 0; k < 7; k++) n[k] = g_ascii_strtod(parts[k + 1], NULL);
    *p = (tt_point){ !strcmp(parts[0], "on") ? TT_POINT_ON : TT_POINT_OFF, n[0], n[1], n[2], n[3], n[4], n[5], n[6] };
    _valid_point(p);
  }
  g_strfreev(parts);
}

/* names it does not know are from a newer version */
void adjust_from_text(const char *text, tt_adjust *values)
{
  char **parts = g_strsplit(text, " ", -1);
  for(char **p = parts; *p; p++)
  {
    char *number = strchr(*p, '=');
    if(!number) continue;
    *number++ = '\0';
    for(int c = 0; c < TT_CONTROLS; c++)
      if(!strcmp(*p, CONTROLS[c].name)) values->values[c] = _valid(c, g_ascii_strtod(number, NULL));
    for(size_t k = 0; k < G_N_ELEMENTS(FIRST); k++)
    {
      if(strcmp(*p, FIRST[k].name)) continue;
      const float was = g_ascii_strtod(number, NULL);
      values->values[FIRST[k].control] = _valid(FIRST[k].control, roundf(was * (was < 0.0f ? FIRST[k].below : FIRST[k].above)));
    }
    for(int c = 0; c < TT_CURVES; c++)
      if(!strcmp(*p, CURVES[c])) _curve_from_text(number, c, &values->curves[c]);
    if(!strcmp(*p, LUT_NAME))
    {
      char *name = g_uri_unescape_string(number, NULL);
      g_strlcpy(values->lut, name ? name : "", TT_NAME);
      lut_valid(values->lut);
      g_free(name);
    }
    if(!strcmp(*p, LENS_NAME))
    {
      char *name = g_uri_unescape_string(number, NULL);
      g_strlcpy(values->lens, name ? name : "", TT_NAME);
      g_free(name);
    }
    char *stock = !strcmp(*p, FILM_NAME) ? values->film : !strcmp(*p, PAPER_NAME) ? values->paper : NULL;
    if(stock)
    {
      g_strlcpy(stock, number, TT_STOCK);
      _valid_stock(stock);
    }
    const int point = g_str_has_prefix(*p, POINT) ? atoi(*p + strlen(POINT)) : 0;
    if(point >= 1 && point <= TT_POINTS) _point_from_text(number, &values->points[point - 1]);
  }
  g_strfreev(parts);
}

void adjust_from_look(const adjust_t *a, const char *look, tt_adjust *values)
{
  *values = a->start;
  // one that does not say how is from the first version with curves
  if(strstr(look, "rgb-curve=")) values->values[TT_PRESERVE_COLOR] = TT_PRESERVE_BY_LOOKS;
  adjust_from_text(look, values);
}

uint32_t tt_look_panels(const char *look)
{
  uint32_t panels = 0;
  char **parts = g_strsplit(look, " ", -1);
  for(char **p = parts; *p; p++)
  {
    char *is = strchr(*p, '=');
    if(!is) continue;
    *is = '\0';
    // these two only count if they are chosen, which has a name of its own
    if(!strcmp(*p, CONTROLS[TT_TEMPERATURE].name) || !strcmp(*p, CONTROLS[TT_TINT].name)) continue;
    int panel = -1;
    for(int c = 0; c < TT_CONTROLS && panel < 0; c++)
      if(!strcmp(*p, CONTROLS[c].name)) panel = _panel_of(c);
    for(size_t k = 0; k < G_N_ELEMENTS(FIRST); k++)
      if(!strcmp(*p, FIRST[k].name)) panel = TT_PANEL_LIGHT;
    for(int c = 0; c < TT_CURVES; c++)
      if(!strcmp(*p, CURVES[c])) panel = c <= TT_CURVE_CHROMA ? TT_PANEL_TONE_CURVES : TT_PANEL_COLOR_CURVES;
    if(g_str_has_prefix(*p, POINT) && g_ascii_isdigit((*p)[strlen(POINT)])) panel = TT_PANEL_POINT_COLOR;
    if(!strcmp(*p, LUT_NAME) || !strcmp(*p, FILM_NAME) || !strcmp(*p, PAPER_NAME)) panel = TT_PANEL_FINISH;
    if(!strcmp(*p, LENS_NAME)) panel = TT_PANEL_FRAME;
    if(panel >= 0) panels |= 1u << panel;
  }
  g_strfreev(parts);
  return panels;
}

void adjust_paste(const adjust_t *a, const tt_adjust *now, const char *look, const uint32_t panels, tt_adjust *to)
{
#define PASTES(panel) (panels >> (panel) & 1)
  tt_adjust from;
  adjust_from_look(a, look, &from);
  // a finished picture can be without a tone mapping, but not a raw file
  if(a->raw && from.values[TT_TONE] == TT_AS_IN_FILE) from.values[TT_TONE] = a->start.values[TT_TONE];
  if(a->monochrome) from.values[TT_WHITE_CHOSEN] = a->start.values[TT_WHITE_CHOSEN];
  char name[TT_NAME];
  if(lens_find(a->original[LENS].module, name) >= TT_LENS_KNOWN)
  {
    from.lens[0] = '\0'; // the file knows better
    from.values[TT_LENS_FOCAL] = 0.0f;
  }
  else if(from.lens[0])
  {
    if(!lens_put(a->original[LENS].module, NULL, from.lens, from.values[TT_LENS_FOCAL])) from.values[TT_LENS] = 0.0f;
  }
  else if(look[0]) // the other photo's lens needed no choice, so this one's stays
  {
    memcpy(from.lens, now->lens, sizeof(from.lens));
    for(int c = TT_LENS; c <= TT_LENS_FOCAL; c++) from.values[c] = now->values[c];
  }
  else from.values[TT_LENS] = a->start.values[TT_LENS];
  *to = *now;
  for(int c = 0; c < TT_CONTROLS; c++)
  {
    const int panel = _panel_of(c);
    if(panel >= 0 && PASTES(panel)) to->values[c] = from.values[c];
  }
  for(int c = 0; c < TT_CURVES; c++)
    if(PASTES(c <= TT_CURVE_CHROMA ? TT_PANEL_TONE_CURVES : TT_PANEL_COLOR_CURVES)) to->curves[c] = from.curves[c];
  if(PASTES(TT_PANEL_POINT_COLOR)) memcpy(to->points, from.points, sizeof(to->points));
  if(PASTES(TT_PANEL_FINISH))
  {
    memcpy(to->lut, from.lut, sizeof(to->lut));
    memcpy(to->film, from.film, sizeof(to->film));
    memcpy(to->paper, from.paper, sizeof(to->paper));
  }
  if(PASTES(TT_PANEL_FRAME)) memcpy(to->lens, from.lens, sizeof(to->lens));
  // color curves and point color need colors that are still there, see TT_GRAY_LAST
  if((tt_look_panels(look) & panels & (1u << TT_PANEL_COLOR_CURVES | 1u << TT_PANEL_POINT_COLOR)) && to->values[TT_BLACK_AND_WHITE] != 0.0f)
    to->values[TT_GRAY_LAST] = 1.0f;
  adjust_valid(to);
#undef PASTES
}

char *adjust_stored_look(const dt_imgid_t id)
{
  int basis;
  return _stored_text(id, &basis);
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

/* The size and the way up that Frame starts from, and the crop if the photo came with one. */
static void _begin_frame(adjust_t *a)
{
  const dt_image_t *image = &a->dev->image_storage;
  dt_introspection_type_t type;
  a->sheet = (tt_sheet){ .width = image->p_width, .height = image->p_height };
  const int *turned = a->original[TURN].enabled
    ? bridge_parameter(a->original[TURN].module, a->original[TURN].params, "orientation", &type) : NULL;
  if(turned) a->sheet.turned = *turned == ORIENTATION_NULL ? dt_image_orientation(image) : *turned;
  float *start = a->start.values;
  start[TT_LENS] = a->original[LENS].enabled ? 1.0f : 0.0f;
  dt_iop_module_t *crop = a->original[CROP].module;
  if(!crop || !a->original[CROP].enabled) return;
  void *params = a->original[CROP].params;
  const gboolean swap = (a->sheet.turned & ORIENTATION_SWAP_XY) != 0;
  const double width = swap ? a->sheet.height : a->sheet.width, height = swap ? a->sheet.width : a->sheet.height;
  const int *n = bridge_parameter(crop, params, "ratio_n", &type), *d = bridge_parameter(crop, params, "ratio_d", &type);
  start[TT_CROP_SHAPE] = TT_SHAPE_FIXED;
  if(n && d && *n > 0 && *d > 0)
  {
    start[TT_SHAPE_WIDTH] = swap ? *n : *d;
    start[TT_SHAPE_HEIGHT] = swap ? *d : *n;
  }
  else
  {
    start[TT_SHAPE_WIDTH] = (_get(crop, params, "cw") - _get(crop, params, "cx")) * width
      / ((_get(crop, params, "ch") - _get(crop, params, "cy")) * height);
    start[TT_SHAPE_HEIGHT] = 1.0f;
  }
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

void adjust_begin_library(void)
{
  sqlite3_exec(dt_database_get(darktable.db), "CREATE TABLE IF NOT EXISTS " TABLE
               " (imgid INTEGER PRIMARY KEY REFERENCES images (id) ON DELETE CASCADE ON UPDATE CASCADE,"
               " basis INTEGER NOT NULL, controls TEXT NOT NULL)", NULL, NULL, NULL);
}

/* The last entry that darktable made by itself, if one of the user's changes was put into it (see adjust_commit()). Returns if
 * that was so. */
static gboolean _put_right(dt_develop_t *dev, const int basis)
{
  dt_dev_history_item_t *last = basis > 0 ? g_list_nth_data(dev->history, basis - 1) : NULL;
  if(!last || last->multi_priority) return FALSE;
  const char *name = !strcmp(last->op_name, "sigmoid") ? OWN_TONE : !strcmp(last->op_name, "flip") ? OWN_TURN : NULL;
  if(!name || (last->enabled && !memcmp(last->params, last->module->default_params, last->module->params_size))) return FALSE;
  last->enabled = TRUE;
  memcpy(last->params, last->module->default_params, last->module->params_size);
  g_strlcpy(last->multi_name, name, sizeof(last->multi_name));
  return TRUE;
}

/* The contrast and the turn that the stored entries give the picture, NAN and -1 if there is none. */
static void _find_look(const dt_develop_t *dev, float *contrast, int *turned)
{
  dt_introspection_type_t type;
  *contrast = NAN;
  *turned = -1;
  for(const GList *l = dev->history; l; l = g_list_next(l))
  {
    const dt_dev_history_item_t *item = l->data;
    if(item->multi_priority) continue;
    if(!strcmp(item->op_name, "sigmoid"))
      *contrast = item->enabled ? _get(item->module, item->params, TONES_OF[TT_SMOOTH].parameter) : NAN;
    else if(!strcmp(item->op_name, "flip"))
    {
      const int *way = item->enabled ? bridge_parameter(item->module, item->params, "orientation", &type) : NULL;
      *turned = !way ? -1 : *way == ORIENTATION_NULL ? (int)dt_image_orientation(&dev->image_storage) : *way;
    }
  }
}

/* The values of a photo whose own entries had to be put right were meant for the wrong ones: opened again, a contrast of 45 was
 * added to the 30 that were in there, and a turn to the first one. So the photo keeps its look, and the values say how it comes
 * about. Only a contrast of 0 is what it says, as nobody would find the rest of it. A turn that is wrong is seen and turned on. */
static void _keep_look(adjust_t *a, const float contrast, const int turned)
{
  float *v = a->stored.values;
  if(isfinite(contrast) && contrast > 0.0f && v[TT_CONTRAST] != 0.0f && (int)v[TT_TONE] == TT_SMOOTH && a->original[SIGMOID].module)
  {
    const float normal = _get(a->original[SIGMOID].module, a->original[SIGMOID].params, TONES_OF[TT_SMOOTH].parameter);
    const float exact = 100.0f * logf(contrast / normal) / logf(TONES_OF[TT_SMOOTH].at_100), round = roundf(exact);
    v[TT_CONTRAST] = _valid(TT_CONTRAST, fabsf(exact - round) < 0.001f ? round : exact);
  }
  for(int turn = 0; turned >= 0 && turn < 8; turn++)
    if(crop_turned(a->sheet.turned, turn) == turned) v[TT_TURN] = turn;
}

adjust_t *adjust_begin(dt_develop_t *dev)
{
  adjust_t *a = g_malloc0(sizeof(adjust_t));
  a->dev = dev;
  a->scale = 1.0f;
  a->shown = -1;
  a->basis = g_list_length(dev->history);
  const dt_image_t *image = &dev->image_storage;
  a->raw = dt_image_is_rawprepare_supported(image);
  a->monochrome = dt_image_is_monochrome(image);

  int basis = a->basis;
  char *text = _stored_text(image->id, &basis);
  // a negative one is what it was before looks_correct_half(), and everything in the history is the engine's own
  const int before = -1 - basis;
  a->basis = basis < 0 ? a->basis : MIN(basis, a->basis);
  for(GList *l = before == a->basis - 1 ? dev->history : NULL; l; l = g_list_next(l))
  {
    if(strcmp(((dt_dev_history_item_t *)l->data)->op_name, "lens")) continue;
    // the photo is from before there was lens correction, and keeps its look
    dt_dev_free_history_item(l->data);
    dev->history = g_list_delete_link(dev->history, l);
    a->basis--;
    break;
  }

  for(GList *l = dev->history; l; l = g_list_next(l)) areas_drop_forms(&((dt_dev_history_item_t *)l->data)->forms);
  float contrast;
  int turned;
  _find_look(dev, &contrast, &turned);
  // the modules as darktable has set them, without the user's changes
  for(GList *l = g_list_nth(dev->history, a->basis); l;)
  {
    GList *next = g_list_next(l);
    dt_dev_free_history_item(l->data);
    dev->history = g_list_delete_link(dev->history, l);
    l = next;
  }
  const gboolean was_wrong = _put_right(dev, a->basis);
  dt_dev_pop_history_items_ext(dev, a->basis);
  for(int k = 0; k < MODULES; k++)
  {
    char full[64];
    dt_iop_module_t *m = bridge_module(dev, _name(k, full));
    if(!m) continue;
    // the copies in a stored history are there again, with their places
    if(k >= COPIES)
    {
      dt_iop_reload_defaults(m);
      m->enabled = FALSE;
    }
    _remember(a, k, m);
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

  _begin_frame(a);

  adjust_from_look(a, text ? text : "", &a->stored);
  g_free(text);
  if(was_wrong) _keep_look(a, contrast, turned);
  a->areas = areas_begin(a, dev);
  return a;
}

void adjust_end(adjust_t *a)
{
  if(!a) return;
  areas_end(a->areas);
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

areas_t *adjust_areas(const adjust_t *a)
{
  return a->areas;
}

dt_iop_module_t *adjust_last(const adjust_t *a, const areas_group_t group)
{
  switch(group)
  {
    case AREAS_NOISE: return a->original[NOISE].module;
    case AREAS_LUM_SAT: return a->original[LUM_SAT].module;
    // what LAST_GRAY and BRIGHTER would come after if there were no areas
    default:
      for(int k = group == AREAS_EARLY ? SHOW : CHANNELS; k >= (group == AREAS_EARLY ? CHROMA : DARKER); k--)
        if(a->original[k].module) return a->original[k].module;
      return a->original[group == AREAS_EARLY ? COLORS : a->original[FILM].module ? FILM : FILMIC].module;
  }
}

int adjust_basis(const adjust_t *a)
{
  return a->basis;
}

static int _known(const adjust_t *a, const dt_iop_module_t *m)
{
  for(int k = 0; k < MODULES; k++)
    if(m == a->original[k].module) return k;
  return -1;
}

/* if an entry after darktable's own says anything new */
static gboolean _is_change(const adjust_t *a, const dt_dev_history_item_t *item)
{
  if(!strcmp(item->op_name, "colorout")) return FALSE; // only the view's
  const int k = _known(a, item->module);
  if(k < 0) return item->enabled || !areas_has(a->areas, item->module);
  if(k >= COPIES) return item->enabled && !_only_shown(k);
  return item->enabled != a->original[k].enabled
    || memcmp(item->params, a->original[k].params, item->module->params_size);
}

/* The order of the modules without the copies that have nothing to do. If none is
 * left it is one of darktable's own. */
static GList *_order_for(const adjust_t *a, GList *kept)
{
  GList *order = dt_ioppr_iop_order_copy_deep(a->dev->iop_order_list);
  for(GList *l = order; l;)
  {
    GList *next = g_list_next(l);
    const dt_iop_order_entry_t *entry = l->data;
    gboolean used = entry->instance == 0;
    for(GList *h = kept; h && !used; h = g_list_next(h))
    {
      const dt_dev_history_item_t *item = h->data;
      used = item->multi_priority == entry->instance && !strcmp(item->op_name, entry->operation);
    }
    if(!used)
    {
      free(l->data);
      order = g_list_delete_link(order, l);
    }
    l = next;
  }
  return order;
}

static int _count(const char *sql, const int id)
{
  sqlite3_stmt *stmt = _query(sql, id);
  const int count = stmt && sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int(stmt, 0) : -1;
  sqlite3_finalize(stmt);
  return count;
}

const char *adjust_store(adjust_t *a, const tt_adjust *values, const areas_list_t *areas, gboolean *edited)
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
  // an area that is switched off has a mask too, but nothing in the photo uses it
  gboolean masked = FALSE;
  for(GList *l = g_list_nth(kept, a->basis); l && !masked; l = g_list_next(l))
    masked = _known(a, ((dt_dev_history_item_t *)l->data)->module) < 0;
  GList *order = _order_for(a, kept), *whole_order = dev->iop_order_list;
  // for HDR the tone curves look different to darktable, but the photo's own are for
  // white at 1
  tt_adjust v;
  adjust_effective(a, values, &v);
  void **shown = g_new0(void *, length);
  const float scale = a->scale;
  a->scale = 1.0f;
  k = 0;
  for(GList *l = kept; l && scale != 1.0f; l = g_list_next(l), k++)
  {
    dt_dev_history_item_t *item = l->data;
    const int which = _known(a, item->module);
    void *params = NULL;
    if(which == ENDS || which == CURVE || which == CHANNELS)
    {
      params = bridge_copy(a->original[which].params, item->module->params_size);
      _settings(a, which, &v, 1.0f, params);
    }
    else if(which < 0) params = areas_stored_params(a->areas, areas, item->module);
    if(!params) continue;
    shown[k] = item->params;
    item->params = params;
  }
  a->scale = scale;
  char *text = adjust_look(a, values);
  // darktable takes the masks from the last entry that has any
  dt_dev_history_item_t *last = kept ? g_list_last(kept)->data : NULL;
  GList *own_forms = last ? last->forms : NULL;
  if(last && masked && areas_use_forms(a->areas)) last->forms = dev->forms;

  library_lock_database();
  dt_database_start_transaction(darktable.db);
  dev->history = kept;
  dev->history_end = length;
  dev->iop_order_list = order;
  dt_dev_write_history_ext(dev, id);
  dev->history = all;
  dev->history_end = end;
  dev->iop_order_list = whole_order;
  // also with nothing but areas: without this, the next one to open the photo takes them for the engine's own
  const gboolean any = text[0] || length > a->basis;
  sqlite3_stmt *stmt = _query(any ? "INSERT OR REPLACE INTO " TABLE " (imgid, basis, controls) VALUES (?1, ?2, ?3)"
                                  : "DELETE FROM " TABLE " WHERE imgid = ?1", id);
  if(stmt && any)
  {
    sqlite3_bind_int(stmt, 2, a->basis);
    sqlite3_bind_text(stmt, 3, text, -1, SQLITE_STATIC);
  }
  if(stmt) sqlite3_step(stmt);
  sqlite3_finalize(stmt);
  const gboolean areas_there = areas_store(a->areas, areas);
  dt_database_release_transaction(darktable.db);
  if(last) last->forms = own_forms;

  // darktable does not tell whether it worked
  int basis;
  char *there = _stored_text(id, &basis);
  const gboolean good = areas_there && !g_strcmp0(there ? there : "", text)
    && _count("SELECT COUNT(*) FROM main.history WHERE imgid = ?1", id) == length;
  *edited = _count("SELECT current_hash IS NOT basic_hash AND current_hash IS NOT auto_hash"
                   " FROM main.history_hash WHERE imgid = ?1", id) > 0;
  library_unlock_database();
  k = 0;
  for(GList *l = kept; l; l = g_list_next(l), k++)
  {
    dt_dev_history_item_t *item = l->data;
    if(!shown[k]) continue;
    g_free(item->params);
    item->params = shown[k];
  }
  g_free(shown);
  g_list_free_full(order, free);
  g_list_free(kept);
  g_free(there);
  g_free(text);
  if(good) a->stored = *values;
  return good ? NULL : "the library could not be written";
}

void adjust_write_as_shown(adjust_t *a)
{
  dt_develop_t *dev = a->dev;
  // with the masks, as in adjust_store()
  dt_dev_history_item_t *last = dev->history ? g_list_last(dev->history)->data : NULL;
  GList *own_forms = last ? last->forms : NULL;
  if(last && areas_use_forms(a->areas)) last->forms = dev->forms;
  dt_dev_write_history_ext(dev, dev->image_storage.id);
  if(last) last->forms = own_forms;
}

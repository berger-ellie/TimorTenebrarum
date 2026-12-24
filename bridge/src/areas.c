/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * An area has modules of its own, copies of those that adjust the whole photo, and all of
 * them get the same mask. They work after the photo's own ones of the same kind and in the
 * same order, just before the tone mapping, and the tone curves just after it. Like every
 * copy, one is made when it is first needed and only stored while it does something.
 *
 * A mask that is only drawn is one picture, see masks.h, that every module of the area uses
 * directly. A range of colors or brightness has to look at the photo. For that there is one
 * module that changes nothing and only finds the mask, before the first module of any
 * area: so every area sees the photo's own colors, and not what another one made of them.
 */

#include "areas.h"
#include "adjust.h"
#include "masks.h"
#include "objects.h"
#include "spots.h"

#include "common/colorspaces_inline_conversions.h"
#include "common/database.h"
#include "develop/blend.h"
#include "develop/masks.h"

#include <pthread.h>
#include <sqlite3.h>

/* In the order they work in. like: whose settings it gets, as adjust_settings() knows it. */
typedef enum _tool_t {
  NOISE, FINDER, WHITE, EXPOSURE, HAZE, TONES, DETAILS, COLORS, CHROMA, HUES, SATURATIONS,
  SHARPEN, LUM_SAT, ENDS, CURVE, CHANNELS, TOOLS
} _tool_t;

static const struct { const char *op, *name, *like; areas_group_t group; } TOOL[TOOLS] = {
  [NOISE] = { "denoiseprofile", "noise", "denoiseprofile", AREAS_NOISE },
  [FINDER] = { "exposure", "mask", NULL, AREAS_EARLY },
  [WHITE] = { "channelmixerrgb", "white balance", NULL, AREAS_EARLY },
  [EXPOSURE] = { "exposure", "exposure", NULL, AREAS_EARLY },
  [HAZE] = { "hazeremoval", "dehaze", "hazeremoval", AREAS_EARLY },
  [TONES] = { "toneequal", "light", "toneequal", AREAS_EARLY },
  [DETAILS] = { "contrastntexture", "presence", "contrastntexture", AREAS_EARLY },
  [COLORS] = { "colorbalancergb", "color", "colorbalancergb", AREAS_EARLY },
  [CHROMA] = { "satcurvergb", "chroma", "satcurvergb/chroma", AREAS_EARLY },
  [HUES] = { "colorzones", "hue curves", "colorzones/hue curves", AREAS_EARLY },
  [SATURATIONS] = { "satcurvergb", "saturation curves", "satcurvergb/saturation curves", AREAS_EARLY },
  // the photo's own one works earlier, but the mask of a range is not known there yet
  [SHARPEN] = { "sharpen", "sharpness", "sharpen", AREAS_EARLY },
  [LUM_SAT] = { "colorzones", "brightness curve", "colorzones", AREAS_LUM_SAT },
  [ENDS] = { "rgbcurve", "whites and blacks", "rgbcurve/whites and blacks", AREAS_LATE },
  [CURVE] = { "rgbcurve", "tone curve", "rgbcurve/tone curve", AREAS_LATE },
  [CHANNELS] = { "rgbcurve", "red, green, blue", "rgbcurve/red, green, blue", AREAS_LATE },
};

/* the numbers of darktable's forms for an area's mask, and for what is retouched */
#define FORMS 0x54540000
#define FORMS_OF(id) (FORMS + 128 * (id))
#define RETOUCH FORMS_OF(TT_AREAS + 1)
#define IS_OURS(formid) ((formid) >= FORMS && (formid) <= RETOUCH + TT_SPOTS)
enum { GROUP = 0, MEMBER = 1, INNER = 32, MARKER = 64, HUES_GROUP = 120, HUES_RANGE, HUES_MASK, HUES_MARKER };

typedef struct _copy_t { dt_iop_module_t *module; void *params; dt_develop_blend_params_t blend; } _copy_t;

struct areas_t
{
  const struct adjust_t *adjust;
  dt_develop_t *dev;
  float width, height;
  areas_list_t *stored;
  gboolean gray, unrefined;
  uint32_t coarse; // a bit for each id
  _copy_t copy[TT_AREAS + 1][TOOLS]; // by the area's id
  _copy_t retouch;
};

/* ----------------------------------------------------------------- lists */

static void _valid(tt_area *a)
{
  a->name[sizeof(a->name) - 1] = '\0';
  a->feather = isfinite(a->feather) ? CLAMP(a->feather, 0.0f, 100.0f) : 0.0f;
  a->opacity = isfinite(a->opacity) ? CLAMP(a->opacity, 0.0f, 100.0f) : 100.0f;
  a->mask_count = CLAMP(a->mask_count, 0, TT_MASKS);
  adjust_valid(&a->adjust);
}

static void _add_area(areas_list_t *list, const tt_area *area)
{
  if(area->id < 1 || area->id > TT_AREAS || list->count == TT_AREAS) return;
  int at = list->count;
  for(int k = 0; k < list->count; k++)
    if(list->area[k].id == area->id) return;
  for(; at > 0 && list->area[at - 1].id > area->id; at--) list->area[at] = list->area[at - 1];
  tt_area *a = &list->area[at];
  *a = *area;
  list->count++;
  _valid(a);
  int count = 0;
  for(int k = 0; k < a->mask_count; k++)
  {
    tt_mask m = area->masks[k];
    if(m.kind < TT_BRUSH || m.kind > TT_BRIGHTNESS_RANGE) continue;
    float *numbers = m.numbers && m.count > 0 ? bridge_copy(m.numbers, sizeof(float) * m.count) : NULL;
    masks_valid(&m, numbers);
    if(!m.numbers) g_free(numbers);
    a->masks[count++] = m;
  }
  for(int k = count; k < TT_MASKS; k++) memset(&a->masks[k], 0, sizeof(tt_mask));
  a->mask_count = count;
}

areas_list_t *areas_from(const tt_area *areas, const int count)
{
  areas_list_t *list = g_malloc0(sizeof(areas_list_t));
  for(int k = 0; areas && k < count; k++) _add_area(list, &areas[k]);
  return list;
}

areas_list_t *areas_copy(const areas_list_t *list)
{
  areas_list_t *copy = areas_from(list->area, list->count);
  copy->retouch = spots_copy(&list->retouch);
  return copy;
}

void areas_free(areas_list_t *list)
{
  for(int k = 0; list && k < list->count; k++)
    for(int m = 0; m < list->area[k].mask_count; m++) g_free((void *)list->area[k].masks[m].numbers);
  if(list) spots_clear(&list->retouch);
  g_free(list);
}

static gboolean _same_mask(const tt_mask *a, const tt_mask *b)
{
  return a->kind == b->kind && a->use == b->use && a->inverted == b->inverted && a->count == b->count
    && !memcmp(a->values, b->values, sizeof(a->values)) && !strcmp(a->object, b->object)
    && (!a->count || !memcmp(a->numbers, b->numbers, sizeof(float) * a->count));
}

gboolean areas_same_masks(const tt_area *a, const tt_area *b)
{
  if(a->feather != b->feather || a->inverted != b->inverted || a->mask_count != b->mask_count) return FALSE;
  for(int k = 0; k < a->mask_count; k++)
    if(!_same_mask(&a->masks[k], &b->masks[k])) return FALSE;
  return TRUE;
}

gboolean areas_same_area(const tt_area *a, const tt_area *b)
{
  return a->id == b->id && a->on == b->on && a->opacity == b->opacity && !strcmp(a->name, b->name) && areas_same_masks(a, b);
}

gboolean areas_same(const areas_list_t *a, const areas_list_t *b)
{
  if(a->count != b->count || !spots_same(&a->retouch, &b->retouch)) return FALSE;
  for(int k = 0; k < a->count; k++)
  {
    const tt_area *p = &a->area[k], *q = &b->area[k];
    if(!areas_same_area(p, q) || adjust_first_difference(&p->adjust, &q->adjust) >= 0) return FALSE;
  }
  return TRUE;
}

gboolean areas_works(const tt_area *area)
{
  return area->on && area->mask_count > 0 && area->opacity > 0.0f;
}

gboolean areas_has_range(const tt_area *area)
{
  for(int k = 0; k < area->mask_count; k++)
    if(!masks_is_drawn(&area->masks[k])) return TRUE;
  return FALSE;
}

/* ------------------------------------------------------------------ text */

#define TABLE "main.timor_areas"

/* What masks and how they are used are called in the library. */
static const char *KINDS[] = { [TT_BRUSH] = "brush", [TT_LINEAR] = "linear", [TT_RADIAL] = "radial", [TT_SHAPE] = "shape",
                               [TT_OBJECT] = "object", [TT_COLOR_RANGE] = "color", [TT_BRIGHTNESS_RANGE] = "brightness" };
static const char *USES[] = { [TT_ADD] = "add", [TT_SUBTRACT] = "subtract", [TT_INTERSECT] = "intersect" };

/* With as many digits as a float has: a mask's name depends on every one of them. */
static void _add_numbers(GString *text, const char *name, const float *numbers, const int count)
{
  g_string_append_printf(text, " %s=", name);
  for(int k = 0; k < count; k++)
  {
    char number[G_ASCII_DTOSTR_BUF_SIZE];
    g_ascii_formatd(number, sizeof(number), "%.9g", numbers[k]);
    g_string_append_printf(text, "%s%s", k ? "," : "", number);
  }
}

static void _add_words(GString *text, const char *name, const char *words)
{
  char *escaped = g_uri_escape_string(words, "/", TRUE);
  g_string_append_printf(text, " %s=%s", name, escaped);
  g_free(escaped);
}

/* The pictures of all objects in it, each once. */
static void _add_objects(const areas_list_t *list, GString *text)
{
  GHashTable *there = g_hash_table_new(g_str_hash, g_str_equal);
  for(int k = 0; k < list->count; k++)
    for(int m = 0; m < list->area[k].mask_count; m++)
    {
      const tt_mask *mask = &list->area[k].masks[m];
      if(mask->kind == TT_OBJECT && mask->object[0] && g_hash_table_add(there, (void *)mask->object)) objects_as_text(mask->object, text);
    }
  g_hash_table_destroy(there);
}

/* A line for each area, for each of its masks and for its adjustments, as in
 *   area id=1 on=1 feather=50 opacity=100 inverted=0 name=Sky
 *   mask kind=linear use=add inverted=0 values=0.5,0.1,0.5,0.4
 *   adjust exposure=-0.5
 * What comes first in it is the photo's size, which masks are drawn for, and last what is
 * retouched and what the objects look like. */
static char *_as_text(const areas_t *s, const areas_list_t *list)
{
  GString *text = g_string_new(NULL);
  if(list->count || list->retouch.count)
  {
    g_string_append(text, "photo");
    _add_numbers(text, "size", (float[]){ s->width, s->height }, 2);
  }
  for(int k = 0; k < list->count; k++)
  {
    const tt_area *a = &list->area[k];
    g_string_append_printf(text, "\narea id=%d on=%d inverted=%d", a->id, a->on, a->inverted);
    _add_numbers(text, "feather", &a->feather, 1);
    _add_numbers(text, "opacity", &a->opacity, 1);
    _add_words(text, "name", a->name);
    for(int m = 0; m < a->mask_count; m++)
    {
      const tt_mask *mask = &a->masks[m];
      g_string_append_printf(text, "\nmask kind=%s use=%s inverted=%d", KINDS[mask->kind], USES[mask->use], mask->inverted);
      _add_numbers(text, "values", mask->values, 8);
      if(mask->object[0]) _add_words(text, "object", mask->object);
      if(mask->count) _add_numbers(text, "numbers", mask->numbers, mask->count);
    }
    char *adjust = adjust_look(s->adjust, &a->adjust);
    if(adjust[0]) g_string_append_printf(text, "\nadjust %s", adjust);
    g_free(adjust);
  }
  spots_as_text(&list->retouch, text);
  _add_objects(list, text);
  return g_string_free(text, FALSE);
}

static GArray *_numbers(const char *text)
{
  GArray *all = g_array_new(FALSE, FALSE, sizeof(float));
  while(*text)
  {
    char *end = NULL;
    const float number = g_ascii_strtod(text, &end);
    if(end == text) break;
    g_array_append_val(all, number);
    if(*end != ',') break;
    text = end + 1;
  }
  return all;
}

static int _word(const char *word, const char *const *words, const int count, const int otherwise)
{
  for(int k = 0; k < count; k++)
    if(words[k] && !strcmp(words[k], word)) return k;
  return otherwise;
}

/* What it does not know is from a newer version. start: what an area without
 * adjustments has. */
static areas_list_t *_from_text(const char *text, const tt_adjust *start, float size[2])
{
  areas_list_t *list = g_malloc0(sizeof(areas_list_t));
  char **lines = g_strsplit(text ? text : "", "\n", -1);
  tt_area area = { 0 };
  size[0] = size[1] = 0.0f;
  for(char **line = lines; ; line++)
  {
    const gboolean is_area = *line && g_str_has_prefix(*line, "area ");
    if((!*line || is_area) && area.id)
    {
      _add_area(list, &area);
      for(int m = 0; m < area.mask_count; m++) g_free((void *)area.masks[m].numbers);
      area.id = 0;
    }
    if(!*line) break;
    if(spots_from_line(*line, &list->retouch) || objects_from_line(*line)) continue;
    if(is_area)
      area = (tt_area){ .opacity = 100.0f, .adjust = start ? *start : (tt_adjust){ { 0 } } };
    if(g_str_has_prefix(*line, "adjust ") && area.id && start)
    {
      adjust_from_text(*line + strlen("adjust "), &area.adjust);
      continue;
    }
    const gboolean is_mask = g_str_has_prefix(*line, "mask ") && area.id && area.mask_count < TT_MASKS;
    tt_mask mask = { 0 };
    char **parts = g_strsplit(*line, " ", -1);
    for(char **p = parts; *p; p++)
    {
      char *value = strchr(*p, '=');
      if(!value) continue;
      *value++ = '\0';
      GArray *numbers = _numbers(value);
      const float first = numbers->len ? g_array_index(numbers, float, 0) : 0.0f;
      char *words = g_uri_unescape_string(value, NULL);
      if(is_area)
      {
        if(!strcmp(*p, "id")) area.id = first;
        if(!strcmp(*p, "on")) area.on = first != 0.0f;
        if(!strcmp(*p, "inverted")) area.inverted = first != 0.0f;
        if(!strcmp(*p, "feather")) area.feather = first;
        if(!strcmp(*p, "opacity")) area.opacity = first;
        if(!strcmp(*p, "name")) g_strlcpy(area.name, words ? words : "", sizeof(area.name));
      }
      if(is_mask)
      {
        if(!strcmp(*p, "kind")) mask.kind = _word(value, KINDS, G_N_ELEMENTS(KINDS), 0);
        if(!strcmp(*p, "use")) mask.use = _word(value, USES, G_N_ELEMENTS(USES), TT_ADD);
        if(!strcmp(*p, "inverted")) mask.inverted = first != 0.0f;
        if(!strcmp(*p, "values")) memcpy(mask.values, numbers->data, sizeof(float) * MIN(numbers->len, 8));
        if(!strcmp(*p, "object")) g_strlcpy(mask.object, words ? words : "", sizeof(mask.object));
        if(!strcmp(*p, "numbers") && !mask.numbers && numbers->len)
        {
          mask.count = numbers->len;
          mask.numbers = bridge_copy(numbers->data, sizeof(float) * numbers->len);
        }
      }
      if(!strcmp(parts[0], "photo") && !strcmp(*p, "size") && numbers->len == 2) memcpy(size, numbers->data, sizeof(float) * 2);
      g_free(words);
      g_array_free(numbers, TRUE);
    }
    if(is_mask) area.masks[area.mask_count++] = mask;
    g_strfreev(parts);
  }
  g_strfreev(lines);
  return list;
}

char *areas_text(const dt_imgid_t id)
{
  sqlite3_stmt *stmt = NULL;
  char *text = NULL;
  if(sqlite3_prepare_v2(dt_database_get(darktable.db), "SELECT areas FROM " TABLE " WHERE imgid = ?1", -1, &stmt, NULL) != SQLITE_OK)
    return NULL;
  sqlite3_bind_int(stmt, 1, id);
  if(sqlite3_step(stmt) == SQLITE_ROW) text = g_strdup((const char *)sqlite3_column_text(stmt, 0));
  sqlite3_finalize(stmt);
  return text;
}

gboolean areas_set_text(const dt_imgid_t id, const char *text)
{
  const gboolean any = text && text[0];
  sqlite3_stmt *stmt = NULL;
  if(sqlite3_prepare_v2(dt_database_get(darktable.db), any ? "INSERT OR REPLACE INTO " TABLE " (imgid, areas) VALUES (?1, ?2)"
                                                           : "DELETE FROM " TABLE " WHERE imgid = ?1", -1, &stmt, NULL) == SQLITE_OK)
  {
    sqlite3_bind_int(stmt, 1, id);
    if(any) sqlite3_bind_text(stmt, 2, text, -1, SQLITE_STATIC);
    sqlite3_step(stmt);
  }
  sqlite3_finalize(stmt);
  char *there = areas_text(id);
  const gboolean good = !strcmp(there ? there : "", any ? text : "");
  g_free(there);
  return good;
}

gboolean areas_store(areas_t *s, const areas_list_t *list)
{
  char *text = _as_text(s, list);
  const gboolean good = areas_set_text(s->dev->image_storage.id, text);
  g_free(text);
  if(good && s->stored != list)
  {
    areas_free(s->stored);
    s->stored = areas_copy(list);
  }
  return good;
}

/* ----------------------------------------------- the pictures for darktable */

/* the photo that is open, and its areas as they are now */
static struct { pthread_mutex_t lock; dt_imgid_t photo; areas_list_t *list; float width, height; } now = { PTHREAD_MUTEX_INITIALIZER };

/* The masks that are drawn before the first range, which become one picture, or one of those after
 * it. Returns how many masks that are. */
static int _drawn_from(const tt_area *a, const int first, const float width, const float height, masks_of_t *of)
{
  int count = 0;
  while(first + count < a->mask_count && masks_is_drawn(&a->masks[first + count]) && (first == 0 || count == 0)) count++;
  *of = (masks_of_t){ a->masks + first, count, a->feather, width, height };
  return count;
}

static masks_picture_t _make(const areas_list_t *list, const float width, const float height, const char *name)
{
  for(int k = 0; list && k < list->count; k++)
    for(int first = 0; first < list->area[k].mask_count; first++)
    {
      masks_of_t of;
      if(!_drawn_from(&list->area[k], first, width, height, &of)) continue;
      for(int coarse = 0; coarse < 2; coarse++)
      {
        char one[MASKS_NAME];
        masks_name(&of, coarse, one);
        if(!strcmp(one, name)) return masks_get(name, &of);
      }
    }
  return (masks_picture_t){ NULL };
}

/* any thread, in the middle of a render */
static const uint16_t *_get(const dt_imgid_t photo, const char *entry, int *width, int *height)
{
  char name[MASKS_NAME] = { 0 };
  memcpy(name, entry, MIN(sizeof(name) - 1, DT_DTDATA_ENTRY_LEN));
  masks_picture_t p = masks_get(name, NULL);
  if(!p.pixels)
  {
    pthread_mutex_lock(&now.lock);
    if(now.photo == photo) p = _make(now.list, now.width, now.height, name);
    pthread_mutex_unlock(&now.lock);
  }
  if(!p.pixels)
  {
    // a photo that is exported, or that somebody wants a thumbnail of
    float size[2];
    char *text = areas_text(photo);
    areas_list_t *list = _from_text(text, NULL, size);
    p = _make(list, size[0], size[1], name);
    areas_free(list);
    g_free(text);
  }
  *width = p.width;
  *height = p.height;
  return p.pixels;
}

void areas_begin_masks(void)
{
  sqlite3_exec(dt_database_get(darktable.db), "CREATE TABLE IF NOT EXISTS " TABLE
               " (imgid INTEGER PRIMARY KEY REFERENCES images (id) ON DELETE CASCADE ON UPDATE CASCADE,"
               " areas TEXT NOT NULL)", NULL, NULL, NULL);
  dt_masks_pixel_own = (dt_masks_pixel_own_t){ _get, masks_release };
}

/* ------------------------------------------------------- darktable's forms */

static dt_masks_form_t *_form(const dt_masks_type_t type, const dt_mask_id_t id, void *point)
{
  dt_masks_form_t *form = dt_masks_create(type);
  form->formid = id;
  snprintf(form->name, sizeof(form->name), "timor %d", id - FORMS);
  if(point) form->points = g_list_append(NULL, point);
  return form;
}

static void _join(dt_masks_form_t *group, const dt_mask_id_t id, const gboolean inverted)
{
  dt_masks_point_group_t *p = calloc(1, sizeof(dt_masks_point_group_t));
  p->formid = id;
  p->parentid = group->formid;
  p->state = DT_MASKS_STATE_USE | DT_MASKS_STATE_SHOW | (inverted ? DT_MASKS_STATE_INVERSE : 0);
  p->opacity = p->group_opacity = 1.0f;
  group->points = g_list_append(group->points, p);
}

/* how: what darktable does with the masks in it, one of its DT_MASKS_STATE_FLEXI_... */
static dt_masks_form_t *_group(const dt_mask_id_t id, const dt_mask_id_t marker, const int how)
{
  dt_masks_point_group_t *p = calloc(1, sizeof(dt_masks_point_group_t));
  p->formid = marker;
  p->parentid = id;
  p->state = DT_MASKS_STATE_GROUP_MARKER | how;
  p->opacity = p->group_opacity = 1.0f;
  return _form(DT_MASKS_GROUP, id, p);
}

static dt_masks_form_t *_range_form(const dt_mask_id_t id, const dt_develop_blend_params_t *b)
{
  dt_masks_point_parametric_t *p = calloc(1, sizeof(dt_masks_point_parametric_t));
  p->blendif = b->blendif;
  memcpy(p->blendif_parameters, b->blendif_parameters, sizeof(p->blendif_parameters));
  memcpy(p->blendif_boost_factors, b->blendif_boost_factors, sizeof(p->blendif_boost_factors));
  p->colorspace = b->blend_cst;
  return _form(DT_MASKS_PARAMETRIC, id, p);
}

/* Brightness from 0 to 1 is about what a photo looks like after Smooth, whose curve is
 * a bend like this one: middle gray stays where it is. Returns darktable's Jz. */
static float _as_Jz(const float brightness)
{
  const float shown = tt_curve_to_light(CLAMP(brightness, 0.0f, 0.9995f)), gray = 0.1845f, bend = 1.5f;
  const float at_gray = powf(gray, bend) * (1.0f - gray) / gray;
  const float light = powf(shown * at_gray / (1.0f - shown), 1.0f / bend);
  dt_aligned_pixel_t XYZ = { 0.95047f * light, light, 1.08883f * light, 0.0f }, JzAzBz;
  dt_XYZ_2_JzAzBz(XYZ, JzAzBz);
  return JzAzBz[0];
}

/* 50 is as soft as a point color's range; each 25 more or less is twice or half of that */
static float _softness(const float feather)
{
  return exp2f((feather - 50.0f) / 25.0f);
}

static dt_masks_form_t *_range(const tt_area *a, const tt_mask *m, const dt_mask_id_t id)
{
  dt_develop_blend_params_t b = { 0 };
  if(m->kind == TT_COLOR_RANGE)
  {
    const tt_point color = { .hue = m->values[0], .chroma = m->values[1], .lightness = m->values[2],
                             .range = CLAMP(m->values[3], 0.0f, 100.0f) };
    adjust_reach(&b, &color, _softness(a->feather));
    return _range_form(id, &b);
  }
  const float low = CLAMP(fminf(m->values[0], m->values[1]), 0.0f, 1.0f), high = CLAMP(fmaxf(m->values[0], m->values[1]), 0.0f, 1.0f);
  const float soft = fmaxf(0.1f * _softness(a->feather), 0.01f);
  b.blend_cst = DEVELOP_BLEND_CS_RGB_SCENE;
  b.blendif = 1u << DEVELOP_BLENDIF_Jz_in;
  float *p = b.blendif_parameters + 4 * DEVELOP_BLENDIF_Jz_in;
  // no ramp is shorter than darktable can make it, and at the ends there is none
  p[1] = low > 0.0f ? _as_Jz(low) : 0.0f;
  p[0] = low > 0.0f ? CLAMP(_as_Jz(low - soft), 0.0f, fmaxf(p[1] - 1e-5f, 0.0f)) : 0.0f;
  p[2] = high < 1.0f ? fmaxf(_as_Jz(high), p[1] + 1e-5f) : 1.0f;
  p[3] = high < 1.0f ? fmaxf(_as_Jz(high + soft), p[2] + 1e-5f) : 1.0f;
  return _range_form(id, &b);
}

/* The forms for one area's mask, and how darktable gets it from them. */
static GList *_forms_of(const areas_t *s, const tt_area *a)
{
  const dt_mask_id_t base = FORMS_OF(a->id);
  GList *forms = NULL;
  dt_masks_form_t *group = NULL;
  dt_mask_id_t result = 0;
  gboolean inverted = FALSE;
  int how = 0, groups = 0;
  for(int k = 0; k < a->mask_count;)
  {
    const tt_mask *m = &a->masks[k];
    dt_masks_form_t *form;
    masks_of_t of;
    const int drawn = _drawn_from(a, k, s->width, s->height, &of);
    if(drawn)
    {
      dt_masks_point_object_t *p = calloc(1, sizeof(dt_masks_point_object_t));
      char name[MASKS_NAME];
      masks_name(&of, (s->coarse >> a->id) & 1, name);
      g_strlcpy(p->ref.entry, name, sizeof(p->ref.entry));
      p->ref.kind = DT_DTDATA_KIND_MASK;
      p->ref.origin = DT_DTDATA_ORIGIN_AUTHORITATIVE;
      p->ref.bpc = 16;
      form = _form(DT_MASKS_OBJECT, base + MEMBER + k, p);
    }
    else
      form = _range(a, m, base + MEMBER + k);
    forms = g_list_append(forms, form);
    // masks_of_t inverts its own first mask, but knows nothing of what came before
    const gboolean turned = drawn ? k > 0 && m->use == TT_SUBTRACT : m->inverted != (k > 0 && m->use == TT_SUBTRACT);
    if(!k)
    {
      result = form->formid;
      inverted = turned;
    }
    else
    {
      const int needs = m->use == TT_ADD ? DT_MASKS_STATE_FLEXI_SCREEN : DT_MASKS_STATE_FLEXI_PRODUCT;
      if(!group || how != needs)
      {
        group = _group(base + INNER + groups, base + MARKER + groups, needs);
        groups++;
        forms = g_list_append(forms, group);
        _join(group, result, inverted);
        result = group->formid;
        inverted = FALSE;
        how = needs;
      }
      _join(group, form->formid, turned);
    }
    k += MAX(drawn, 1);
  }
  dt_masks_form_t *all = _group(base + GROUP, base + MARKER + groups, 0);
  _join(all, result, inverted);
  return g_list_append(forms, all);
}

/* The hue curves leave alone what is almost gray, as gray has no hue. So their mask is the
 * area's and that. */
static GList *_forms_of_hues(const areas_t *s, const tt_area *a, const dt_develop_blend_params_t *colorful)
{
  const dt_mask_id_t base = FORMS_OF(a->id);
  dt_masks_form_t *group = _group(base + HUES_GROUP, base + HUES_MARKER, DT_MASKS_STATE_FLEXI_PRODUCT);
  GList *forms = NULL;
  const dt_iop_module_t *finder = areas_has_range(a) ? s->copy[a->id][FINDER].module : NULL;
  if(finder)
  {
    dt_masks_point_raster_t *p = calloc(1, sizeof(dt_masks_point_raster_t));
    g_strlcpy(p->source, finder->op, sizeof(p->source));
    p->instance = finder->multi_priority;
    p->id = BLEND_RASTER_ID;
    forms = g_list_append(forms, _form(DT_MASKS_RASTER, base + HUES_MASK, p));
  }
  _join(group, finder ? base + HUES_MASK : base + GROUP, !finder && a->inverted);
  forms = g_list_append(forms, _range_form(base + HUES_RANGE, colorful));
  _join(group, base + HUES_RANGE, FALSE);
  return g_list_append(forms, group);
}

/* what an area's mask is, and that of its hue curves, as a number */
static dt_hash_t _hash(GList *forms, const dt_mask_id_t id)
{
  dt_masks_form_t *form = dt_masks_get_from_id_ext(forms, id);
  return form ? dt_masks_group_hash_ext(DT_INITHASH, form, forms) : 0;
}

/* ---------------------------------------------------------------- modules */

/* the last of the modules in this group that is there and comes before this one. Those that
 * only find masks come first, for all areas */
static dt_iop_module_t *_last_before(const areas_t *s, const areas_group_t group, const int id, const int tool)
{
  for(int i = id; i >= 1 && tool != FINDER; i--)
    for(int t = TOOLS - 1; t >= 0; t--)
      if(TOOL[t].group == group && t != FINDER && (i < id || t < tool) && s->copy[i][t].module) return s->copy[i][t].module;
  for(int i = TT_AREAS; i >= 1 && group == AREAS_EARLY; i--)
    if((tool != FINDER || i < id) && s->copy[i][FINDER].module) return s->copy[i][FINDER].module;
  return NULL;
}

dt_iop_module_t *areas_last(const areas_t *s, const areas_group_t group)
{
  return s ? _last_before(s, group, TT_AREAS, TOOLS) : NULL;
}

gboolean areas_has(const areas_t *s, const dt_iop_module_t *m)
{
  for(int id = 1; id <= TT_AREAS; id++)
    for(int t = 0; t < TOOLS; t++)
      if(m && s->copy[id][t].module == m) return TRUE;
  return m && s->retouch.module == m;
}

dt_iop_module_t *areas_mask_of(const areas_t *s, const int id)
{
  return s && id >= 1 && id <= TT_AREAS ? s->copy[id][FINDER].module : NULL;
}

dt_iop_module_t *areas_haze_of(const areas_t *s, const int id)
{
  return s && id >= 1 && id <= TT_AREAS ? s->copy[id][HAZE].module : NULL;
}

static void _name(const int id, const _tool_t tool, char name[64])
{
  snprintf(name, 64, "area %d %s", id, TOOL[tool].name);
}

static void _remember(_copy_t *c, dt_iop_module_t *m)
{
  c->module = m;
  c->params = bridge_copy(m->params, m->params_size);
  c->blend = *m->blend_params;
}

/* the module that a copy comes right after, from those that are there */
static dt_iop_module_t *_before(const areas_t *s, const int id, const _tool_t tool)
{
  dt_iop_module_t *before = _last_before(s, TOOL[tool].group, id, tool);
  return before ? before : adjust_last(s->adjust, TOOL[tool].group);
}

int areas_place(const areas_t *s, const char *name)
{
  for(int id = 1; id <= TT_AREAS; id++)
    for(int t = 0; t < TOOLS; t++)
    {
      char own[64], full[64];
      _name(id, t, own);
      snprintf(full, sizeof(full), "%s/%s", TOOL[t].op, own);
      if(!strcmp(full, name)) return _before(s, id, t)->iop_order + 1;
    }
  return 0;
}

static dt_iop_module_t *_need(areas_t *s, const int id, const _tool_t tool)
{
  _copy_t *c = &s->copy[id][tool];
  if(c->module) return c->module;
  char name[64];
  _name(id, tool, name);
  dt_iop_module_t *m = bridge_new_copy(s->dev, TOOL[tool].op, name, _before(s, id, tool));
  if(m) _remember(c, m);
  return m;
}

static void _put(dt_iop_module_t *m, void *params, const char *name, const double value)
{
  dt_introspection_type_t type;
  void *p = params ? bridge_parameter(m, params, name, &type) : NULL;
  if(p) bridge_write(p, type, value);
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

/* The contrast of an area is not the tone mapping's, but bends brightness around middle
 * gray. At 100 the slope there becomes 1.7 times as steep, as with the photo's own. */
static float _contrast(const float slider)
{
  return exp2f(log2f(1.7f) * slider / 100.0f) - 1.0f;
}

/* params holds the module's defaults and becomes what it needs; returns whether it is on */
static gboolean _settings(const areas_t *s, const _tool_t tool, const tt_area *a, const tt_adjust *all, const tt_adjust *whole,
                          dt_iop_module_t *m, void *params)
{
  const float *v = all->values;
  switch(tool)
  {
    case FINDER:
      _put_exposure(m, params, 0.0f);
      return areas_has_range(a);
    case NOISE: // what comes so early knows no colors yet
      return !areas_has_range(a) && adjust_settings(s->adjust, TOOL[tool].like, all, m, params);
    case WHITE:
      if(v[TT_WHITE_CHOSEN] == 0.0f || s->gray || dt_image_is_monochrome(&s->dev->image_storage)
         || (v[TT_TEMPERATURE] == whole->values[TT_TEMPERATURE] && v[TT_TINT] == whole->values[TT_TINT])) return FALSE;
      adjust_put_light(m, params, v, whole->values);
      return TRUE;
    case EXPOSURE:
      _put_exposure(m, params, v[TT_EXPOSURE]);
      return v[TT_EXPOSURE] != 0.0f;
    case COLORS:
    {
      const gboolean on = adjust_settings(s->adjust, TOOL[tool].like, all, m, params);
      _put(m, params, "contrast", _contrast(v[TT_CONTRAST]));
      return on || v[TT_CONTRAST] != 0.0f;
    }
    default: return adjust_settings(s->adjust, TOOL[tool].like, all, m, params);
  }
}

static void _blending(const areas_t *s, const _tool_t tool, const tt_area *a, dt_develop_blend_params_t *b)
{
  const gboolean range = areas_has_range(a);
  if(b->blend_cst != DEVELOP_BLEND_CS_LAB && tool != NOISE) b->blend_cst = DEVELOP_BLEND_CS_RGB_SCENE;
  if(tool != FINDER && tool != HUES && range)
  {
    adjust_same_mask(b, s->copy[a->id][FINDER].module, FALSE);
    return;
  }
  b->mask_mode = DEVELOP_MASK_ENABLED | DEVELOP_MASK_FLEXI;
  b->mask_id = FORMS_OF(a->id) + (tool == HUES ? HUES_GROUP : GROUP);
  // the module that finds a mask for others hands it over with all of this
  if(tool != HUES || !range) b->opacity = a->opacity;
  if(tool != HUES && a->inverted) b->mask_combine |= DEVELOP_COMBINE_MASKS_POS;
  if((tool == FINDER || tool == HUES) && !s->unrefined) b->blur_radius = ADJUST_MASK_BLUR;
}

/* what counts of an area's values in this photo */
static void _effective(const areas_t *s, const tt_area *a, tt_adjust *v)
{
  tt_adjust adjust = a->adjust;
  adjust.values[TT_BLACK_AND_WHITE] = s->gray;
  adjust.values[TT_GRAY_TONE] = 0.0f;
  adjust.lut[0] = adjust.film[0] = '\0';
  for(int p = 0; p < TT_POINTS; p++) adjust.points[p].state = TT_NO_POINT;
  adjust_effective(s->adjust, &adjust, v);
}

void areas_drop_forms(GList **forms)
{
  GList *old = NULL;
  for(GList *l = *forms; l;)
  {
    GList *next = g_list_next(l);
    if(IS_OURS(((dt_masks_form_t *)l->data)->formid))
    {
      *forms = g_list_remove_link(*forms, l);
      old = g_list_concat(l, old);
    }
    l = next;
  }
  g_list_free_full(old, (GDestroyNotify)dt_masks_free_form);
}

void areas_forms_range(int *first, int *last)
{
  *first = FORMS;
  *last = RETOUCH + TT_SPOTS;
}

/* The forms of all areas and of what is retouched in the place of those from before. Returns
 * a bit for each area whose mask is another one now, and the first bit for the retouching. */
static uint32_t _replace_forms(areas_t *s, GList *forms)
{
  dt_develop_t *dev = s->dev;
  uint32_t changed = _hash(dev->forms, RETOUCH) != _hash(forms, RETOUCH);
  for(int id = 1; id <= TT_AREAS; id++)
    if(_hash(dev->forms, FORMS_OF(id) + GROUP) != _hash(forms, FORMS_OF(id) + GROUP)
       || _hash(dev->forms, FORMS_OF(id) + HUES_GROUP) != _hash(forms, FORMS_OF(id) + HUES_GROUP)) changed |= 1u << id;
  dt_pthread_mutex_lock(&dev->history_mutex);
  areas_drop_forms(&dev->forms);
  dev->forms = g_list_concat(dev->forms, forms);
  dt_pthread_mutex_unlock(&dev->history_mutex);
  return changed;
}

gboolean areas_use_forms(const areas_t *s)
{
  for(const GList *l = s->dev->forms; l; l = g_list_next(l))
    if(IS_OURS(((const dt_masks_form_t *)l->data)->formid)) return TRUE;
  return FALSE;
}

gboolean areas_coarse(areas_t *s, const uint32_t areas)
{
  const gboolean changed = s->coarse != areas;
  s->coarse = areas;
  return changed;
}

gboolean areas_is_coarse(const areas_t *s)
{
  return s->coarse != 0;
}

static gboolean _retouch(areas_t *s, const tt_retouch *retouch, const gboolean moved)
{
  dt_iop_module_t *m = s->retouch.module;
  if(!m) return FALSE;
  void *params = bridge_copy(s->retouch.params, m->params_size);
  dt_develop_blend_params_t blend = s->retouch.blend;
  const gboolean enabled = spots_settings(retouch, RETOUCH, m, params);
  if(enabled) blend.mask_id = RETOUCH;
  const gboolean changed = enabled != m->enabled || memcmp(params, m->params, m->params_size)
    || memcmp(&blend, m->blend_params, sizeof(blend)) || (enabled && moved);
  if(changed)
  {
    memcpy(m->params, params, m->params_size);
    if(memcmp(&blend, m->blend_params, sizeof(blend))) dt_iop_commit_blend_params(m, &blend, NULL);
    m->enabled = enabled;
    adjust_commit(s->dev, m, adjust_basis(s->adjust));
  }
  g_free(params);
  return changed;
}

gboolean areas_apply(areas_t *s, const areas_list_t *list, const tt_adjust *effective)
{
  static const areas_list_t none = { 0 };
  if(!list) list = &none;
  s->gray = effective->values[TT_BLACK_AND_WHITE] != 0.0f;
  tt_adjust whole = *effective;
  if(whole.values[TT_WHITE_CHOSEN] == 0.0f)
    for(int c = TT_TEMPERATURE; c <= TT_TINT; c++) whole.values[c] = adjust_start(s->adjust)->values[c];

  // darktable may ask for a mask's pixels from here on
  pthread_mutex_lock(&now.lock);
  areas_free(now.list);
  now.list = areas_copy(list);
  now.photo = s->dev->image_storage.id;
  now.width = s->width;
  now.height = s->height;
  pthread_mutex_unlock(&now.lock);

  GList *forms = NULL;
  uint32_t on[TT_AREAS + 1] = { 0 }; // a bit for each tool
  tt_adjust *v = g_new(tt_adjust, TT_AREAS + 1);
  const tt_area *area[TT_AREAS + 1] = { NULL };
  for(int k = 0; k < list->count; k++)
  {
    const tt_area *a = &list->area[k];
    if(!a->mask_count) continue;
    area[a->id] = a;
    _effective(s, a, &v[a->id]);
    for(int t = 0; areas_works(a) && t < TOOLS; t++)
      if(t != FINDER && _settings(s, t, a, &v[a->id], &whole, NULL, NULL)) on[a->id] |= 1u << t;
    // others need its place and number. Without any it is there for mask() only
    if(areas_has_range(a) && _need(s, a->id, FINDER) && on[a->id]) on[a->id] |= 1u << FINDER;
    for(int t = 0; t < TOOLS; t++)
      if(on[a->id] & (1u << t)) _need(s, a->id, t);
    forms = g_list_concat(forms, _forms_of(s, a));
    if(on[a->id] & (1u << HUES) && s->copy[a->id][HUES].module)
    {
      dt_develop_blend_params_t colorful = s->copy[a->id][HUES].blend;
      adjust_colorful(&colorful);
      forms = g_list_concat(forms, _forms_of_hues(s, a, &colorful));
    }
  }
  const uint32_t masks = _replace_forms(s, g_list_concat(forms, spots_forms(&list->retouch, RETOUCH, s->width, s->height)));

  gboolean changed = _retouch(s, &list->retouch, masks & 1);
  for(int id = 1; id <= TT_AREAS; id++)
    for(int t = 0; t < TOOLS; t++)
    {
      const _copy_t *c = &s->copy[id][t];
      dt_iop_module_t *m = c->module;
      if(!m) continue;
      void *params = bridge_copy(c->params, m->params_size);
      dt_develop_blend_params_t blend = c->blend;
      const gboolean enabled = (on[id] & (1u << t)) != 0; // compared with darktable's below, which is 1
      const gboolean ready = enabled || (t == FINDER && area[id] && areas_has_range(area[id]));
      if(ready)
      {
        _settings(s, t, area[id], &v[id], &whole, m, params);
        _blending(s, t, area[id], &blend);
      }
      if(enabled != m->enabled || memcmp(params, m->params, m->params_size) || memcmp(&blend, m->blend_params, sizeof(blend))
         || (ready && masks & (1u << id) && blend.mask_mode & DEVELOP_MASK_FLEXI))
      {
        memcpy(m->params, params, m->params_size);
        if(memcmp(&blend, m->blend_params, sizeof(blend))) dt_iop_commit_blend_params(m, &blend, NULL);
        m->enabled = enabled;
        adjust_commit(s->dev, m, adjust_basis(s->adjust));
        changed = TRUE;
      }
      g_free(params);
    }
  g_free(v);
  return changed;
}

static gboolean _finds(const areas_t *s, const int id, const _tool_t tool)
{
  const dt_iop_module_t *m = s->copy[id][tool].module;
  return m && m->enabled && (tool == FINDER || tool == HUES);
}

gboolean areas_refines(const areas_t *s)
{
  for(int id = 1; id <= TT_AREAS; id++)
    if(_finds(s, id, FINDER) || _finds(s, id, HUES)) return TRUE;
  return FALSE;
}

gboolean areas_refine(areas_t *s, const gboolean fine)
{
  if(s->unrefined == !fine) return FALSE;
  s->unrefined = !fine;
  gboolean changed = FALSE;
  for(int id = 1; id <= TT_AREAS; id++)
    for(int t = 0; t < TOOLS; t++)
    {
      if(!_finds(s, id, t)) continue;
      dt_iop_module_t *m = s->copy[id][t].module;
      dt_develop_blend_params_t blend = *m->blend_params;
      blend.blur_radius = fine ? ADJUST_MASK_BLUR : 0.0f;
      dt_iop_commit_blend_params(m, &blend, NULL);
      adjust_commit(s->dev, m, adjust_basis(s->adjust));
      changed = TRUE;
    }
  return changed;
}

void *areas_stored_params(const areas_t *s, const areas_list_t *list, dt_iop_module_t *m)
{
  for(int k = 0; k < list->count; k++)
    for(int t = ENDS; t <= CHANNELS; t++)
    {
      const tt_area *a = &list->area[k];
      const _copy_t *c = &s->copy[a->id][t];
      if(c->module != m) continue;
      tt_adjust v;
      _effective(s, a, &v);
      void *params = bridge_copy(c->params, m->params_size);
      adjust_settings(s->adjust, TOOL[t].like, &v, m, params);
      return params;
    }
  return NULL;
}

/* what does this part of an area's adjustments */
static _tool_t _tool_for(const areas_t *s, const tt_area *area, const int part)
{
  if(part == TT_CONTRAST) return COLORS;
  char like[64];
  tt_adjust v;
  _effective(s, area, &v);
  adjust_module(s->adjust, &v, part, like);
  if(!strcmp(like, "channelmixerrgb")) return WHITE;
  for(int t = 0; t < TOOLS; t++)
    if(TOOL[t].like && !strcmp(TOOL[t].like, like)) return t;
  return EXPOSURE;
}

int areas_order(const areas_t *s, const tt_area *area, const tt_curve curve)
{
  const _tool_t tool = _tool_for(s, area, TT_PART_CURVE(curve));
  const dt_iop_module_t *m = s->copy[area->id][tool].module;
  return m ? m->iop_order : _before(s, area->id, tool)->iop_order + 1;
}

void areas_module(const areas_t *s, const tt_area *area, const int part, char name[64])
{
  _tool_t tool = EXPOSURE;
  // the mask counts from the first module that uses it, but what is the first one is not
  // known before it is there
  for(int t = TOOLS - 1; t >= 0 && part < 0; t--)
    if(s->copy[area->id][t].module && s->copy[area->id][t].module->enabled) tool = t;
  if(part >= 0) tool = _tool_for(s, area, part);
  char own[64];
  _name(area->id, tool, own);
  snprintf(name, 64, "%s/%s", TOOL[tool].op, own);
}

gboolean areas_look_around(const areas_t *s, gboolean *far)
{
  static const _tool_t looks[] = { TONES, NOISE, HAZE, DETAILS, SHARPEN };
  gboolean any = FALSE;
  *far = FALSE;
  for(int id = 1; s && id <= TT_AREAS; id++)
    for(size_t k = 0; k < G_N_ELEMENTS(looks); k++)
    {
      dt_iop_module_t *m = s->copy[id][looks[k]].module;
      if(!m || !m->enabled) continue;
      any = TRUE;
      dt_introspection_type_t type;
      const float *large = looks[k] == DETAILS ? bridge_parameter(m, NULL, "gain_coarse", &type) : NULL;
      if(large && *large != 0.0f) *far = TRUE;
    }
  return any;
}

/* ------------------------------------------------------------------ photo */

static int _tool_named(const dt_iop_module_t *m, int *id)
{
  for(int i = 1; i <= TT_AREAS; i++)
    for(int t = 0; t < TOOLS; t++)
    {
      char name[64];
      _name(i, t, name);
      if(strcmp(m->op, TOOL[t].op) || strcmp(m->multi_name, name)) continue;
      *id = i;
      return t;
    }
  return -1;
}

areas_t *areas_begin(const struct adjust_t *a, dt_develop_t *dev)
{
  areas_t *s = g_malloc0(sizeof(areas_t));
  s->adjust = a;
  s->dev = dev;
  const float longest = MAX(MAX(dev->image_storage.width, dev->image_storage.height), 1);
  s->width = dev->image_storage.width / longest;
  s->height = dev->image_storage.height / longest;
  // the copies from the library are there again, with their places
  for(GList *l = dev->iop; l; l = g_list_next(l))
  {
    dt_iop_module_t *m = l->data;
    int id = 0;
    const int tool = m->multi_priority > 0 && g_str_has_prefix(m->multi_name, "area ") ? _tool_named(m, &id) : -1;
    if(tool < 0 || s->copy[id][tool].module) continue;
    dt_iop_reload_defaults(m);
    m->enabled = FALSE;
    _remember(&s->copy[id][tool], m);
  }
  dt_iop_module_t *retouch = bridge_module(dev, AREAS_RETOUCH);
  if(retouch)
  {
    dt_iop_reload_defaults(retouch);
    retouch->enabled = FALSE;
    _remember(&s->retouch, retouch);
  }
  _replace_forms(s, NULL);
  float size[2];
  char *text = areas_text(dev->image_storage.id);
  s->stored = _from_text(text, adjust_start(a), size);
  g_free(text);
  return s;
}

void areas_end(areas_t *s)
{
  if(!s) return;
  pthread_mutex_lock(&now.lock);
  areas_free(now.list);
  now.list = NULL;
  now.photo = NO_IMGID;
  pthread_mutex_unlock(&now.lock);
  for(int id = 1; id <= TT_AREAS; id++)
    for(int t = 0; t < TOOLS; t++) g_free(s->copy[id][t].params);
  g_free(s->retouch.params);
  areas_free(s->stored);
  g_free(s);
  masks_end();
}

const areas_list_t *areas_stored(const areas_t *s)
{
  return s->stored;
}

void areas_picture(const areas_t *s, const tt_area *area, const tt_places *places, const int width, const int height, uint8_t *pixels)
{
  masks_of_t of;
  char name[MASKS_NAME];
  masks_picture_t p = { NULL };
  if(_drawn_from(area, 0, s->width, s->height, &of))
  {
    masks_name(&of, (s->coarse >> area->id) & 1, name);
    p = masks_get(name, &of);
  }
  memset(pixels, 0, (size_t)width * height);
  if(!p.pixels) return;
  const float to_x = p.width / s->width, to_y = p.height / s->height;
  DT_OMP_FOR()
  for(int y = 0; y < height; y++)
  {
    const float row = (y + 0.5f) / height * (TT_PLACES - 1), fy = row - (int)row;
    const float (*above)[2] = places->at + (int)row * TT_PLACES, (*below)[2] = above + TT_PLACES;
    for(int x = 0; x < width; x++)
    {
      const float column = (x + 0.5f) / width * (TT_PLACES - 1), fx = column - (int)column;
      const int k = column;
      float at[2];
      for(int c = 0; c < 2; c++)
        at[c] = (above[k][c] * (1.0f - fx) + above[k + 1][c] * fx) * (1.0f - fy) + (below[k][c] * (1.0f - fx) + below[k + 1][c] * fx) * fy;
      const float u = CLAMP(at[0] * to_x - 0.5f, 0.0f, p.width - 1.0f), w = CLAMP(at[1] * to_y - 0.5f, 0.0f, p.height - 1.0f);
      const int x0 = u, y0 = w, x1 = MIN(x0 + 1, p.width - 1), y1 = MIN(y0 + 1, p.height - 1);
      const uint16_t *m0 = p.pixels + (size_t)y0 * p.width, *m1 = p.pixels + (size_t)y1 * p.width;
      const float gx = u - x0, gy = w - y0;
      const float value = ((m0[x0] * (1.0f - gx) + m0[x1] * gx) * (1.0f - gy) + (m1[x0] * (1.0f - gx) + m1[x1] * gx) * gy) / 257.0f;
      pixels[(size_t)y * width + x] = (area->inverted ? 255.0f - value : value) + 0.5f;
    }
  }
  masks_release(p.pixels);
}

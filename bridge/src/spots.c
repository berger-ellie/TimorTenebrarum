/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

#include "spots.h"
#include "adjust.h"

#include "develop/masks.h"

#include <ctype.h>

static const char *const KINDS[] = { [TT_HEAL] = "heal", [TT_CLONE] = "clone" };

/* ----------------------------------------------------------------- lists */

static float _finite(const float value, const float low, const float high, const float otherwise)
{
  return isfinite(value) ? CLAMP(value, low, high) : otherwise;
}

/* takes over the points, which are the list's own */
static void _add(tt_retouch *to, tt_spot spot, float *points)
{
  if(to->count == TT_SPOTS || spot.count < 1 || !points)
  {
    g_free(points);
    return;
  }
  spot.kind = CLAMP(spot.kind, TT_HEAL, TT_CLONE);
  spot.size = _finite(spot.size, 1e-4f, 0.5f, 0.01f);
  spot.feather = _finite(spot.feather, 0.0f, 100.0f, 50.0f);
  spot.opacity = _finite(spot.opacity, 0.0f, 100.0f, 100.0f);
  for(int c = 0; c < 2; c++) spot.source[c] = _finite(spot.source[c], -10.0f, 10.0f, 0.0f);
  for(int k = 0; k < 2 * spot.count; k++) points[k] = _finite(points[k], -10.0f, 10.0f, 0.0f);
  spot.points = points;
  tt_spot *spots = g_renew(tt_spot, (tt_spot *)to->spots, to->count + 1);
  spots[to->count++] = spot;
  to->spots = spots;
}

tt_retouch spots_copy(const tt_retouch *from)
{
  tt_retouch to = { .on = from && from->on };
  for(int k = 0; from && k < from->count; k++)
  {
    const tt_spot *s = &from->spots[k];
    _add(&to, *s, s->points && s->count > 0 ? bridge_copy(s->points, sizeof(float) * 2 * s->count) : NULL);
  }
  return to;
}

void spots_clear(tt_retouch *retouch)
{
  for(int k = 0; k < retouch->count; k++) g_free((void *)retouch->spots[k].points);
  g_free((void *)retouch->spots);
  *retouch = (tt_retouch){ 0 };
}

static gboolean _same(const tt_spot *a, const tt_spot *b)
{
  return a->kind == b->kind && a->size == b->size && a->feather == b->feather && a->opacity == b->opacity
    && a->source[0] == b->source[0] && a->source[1] == b->source[1] && a->count == b->count
    && !memcmp(a->points, b->points, sizeof(float) * 2 * a->count);
}

gboolean spots_same(const tt_retouch *a, const tt_retouch *b)
{
  if(a->on != b->on || a->count != b->count) return FALSE;
  for(int k = 0; k < a->count; k++)
    if(!_same(&a->spots[k], &b->spots[k])) return FALSE;
  return TRUE;
}

/* ------------------------------------------------------------------ text */

static void _add_numbers(GString *text, const char *name, const float *numbers, const int count)
{
  char number[G_ASCII_DTOSTR_BUF_SIZE];
  g_string_append_printf(text, " %s=", name);
  for(int k = 0; k < count; k++)
  {
    if(k) g_string_append_c(text, ',');
    g_string_append(text, g_ascii_formatd(number, sizeof(number), "%.9g", numbers[k]));
  }
}

/* As in
 *   retouch on=1
 *   spot kind=heal size=0.01 feather=50 opacity=100 source=0.4,0.2 points=0.3,0.2 */
void spots_as_text(const tt_retouch *retouch, GString *text)
{
  if(retouch->count) g_string_append_printf(text, "\nretouch on=%d", retouch->on);
  for(int k = 0; k < retouch->count; k++)
  {
    const tt_spot *s = &retouch->spots[k];
    g_string_append_printf(text, "\nspot kind=%s", KINDS[s->kind]);
    _add_numbers(text, "size", &s->size, 1);
    _add_numbers(text, "feather", &s->feather, 1);
    _add_numbers(text, "opacity", &s->opacity, 1);
    _add_numbers(text, "source", s->source, 2);
    _add_numbers(text, "points", s->points, 2 * s->count);
  }
}

/* the numbers after this name, or none */
static GArray *_numbers(const char *line, const char *name)
{
  GArray *all = g_array_new(FALSE, FALSE, sizeof(float));
  gchar *start = g_strdup_printf(" %s=", name);
  const char *text = strstr(line, start);
  if(text) text += strlen(start);
  while(text && *text && !isspace((unsigned char)*text))
  {
    char *end = NULL;
    const float number = g_ascii_strtod(text, &end);
    if(end == text) break;
    g_array_append_val(all, number);
    if(*end != ',') break;
    text = end + 1;
  }
  g_free(start);
  return all;
}

static float _number(const char *line, const char *name, const int at, const float otherwise)
{
  GArray *all = _numbers(line, name);
  const float number = at < (int)all->len ? g_array_index(all, float, at) : otherwise;
  g_array_free(all, TRUE);
  return number;
}

gboolean spots_from_line(const char *line, tt_retouch *retouch)
{
  if(g_str_has_prefix(line, "retouch "))
  {
    retouch->on = _number(line, "on", 0, 1.0f) != 0.0f;
    return TRUE;
  }
  if(!g_str_has_prefix(line, "spot ")) return FALSE;
  GArray *points = _numbers(line, "points");
  const tt_spot spot = { .kind = strstr(line, " kind=clone") ? TT_CLONE : TT_HEAL,
                         .size = _number(line, "size", 0, 0.01f), .feather = _number(line, "feather", 0, 50.0f),
                         .opacity = _number(line, "opacity", 0, 100.0f),
                         .source = { _number(line, "source", 0, 0.0f), _number(line, "source", 1, 0.0f) },
                         .count = points->len / 2 };
  _add(retouch, spot, (float *)(void *)g_array_free(points, FALSE));
  return TRUE;
}

/* ------------------------------------------------------- darktable's shapes */

static dt_masks_form_t *_circle(const tt_spot *s, const float size, const float width, const float height)
{
  dt_masks_form_t *form = dt_masks_create(DT_MASKS_CIRCLE | DT_MASKS_CLONE);
  dt_masks_point_circle_t *p = calloc(1, sizeof(dt_masks_point_circle_t));
  p->center[0] = s->points[0] / width;
  p->center[1] = s->points[1] / height;
  p->border = size * s->feather / 100.0f;
  p->radius = size - p->border;
  form->points = g_list_append(NULL, p);
  return form;
}

/* a line through all points, as smooth as they allow */
static dt_masks_form_t *_brush(const tt_spot *s, const float size, const float width, const float height)
{
  dt_masks_form_t *form = dt_masks_create(DT_MASKS_BRUSH | DT_MASKS_CLONE);
  for(int k = 0; k < s->count; k++)
  {
    const float *here = s->points + 2 * k, *before = k ? here - 2 : here, *after = k + 1 < s->count ? here + 2 : here;
    const float to_unit[2] = { 1.0f / width, 1.0f / height };
    dt_masks_point_brush_t *p = calloc(1, sizeof(dt_masks_point_brush_t));
    for(int c = 0; c < 2; c++)
    {
      const float step = (after[c] - before[c]) / 6.0f;
      p->corner[c] = here[c] * to_unit[c];
      p->ctrl1[c] = (here[c] - step) * to_unit[c];
      p->ctrl2[c] = (here[c] + step) * to_unit[c];
    }
    p->border[0] = p->border[1] = size;
    p->density = 1.0f;
    p->hardness = 1.0f - s->feather / 100.0f;
    p->state = DT_MASKS_POINT_STATE_USER;
    form->points = g_list_prepend(form->points, p);
  }
  form->points = g_list_reverse(form->points);
  return form;
}

static gboolean _works(const tt_retouch *retouch)
{
  return retouch->on && retouch->count > 0;
}

GList *spots_forms(const tt_retouch *retouch, const dt_mask_id_t first, const float width, const float height)
{
  if(!_works(retouch)) return NULL;
  dt_masks_form_t *group = dt_masks_create(DT_MASKS_GROUP | DT_MASKS_CLONE);
  group->formid = first;
  g_strlcpy(group->name, "timor retouch", sizeof(group->name));
  GList *forms = NULL;
  for(int k = 0; k < retouch->count; k++)
  {
    const tt_spot *s = &retouch->spots[k];
    // darktable measures them by the photo's shorter side
    const float size = s->size / fminf(width, height);
    dt_masks_form_t *form = s->count == 1 ? _circle(s, size, width, height) : _brush(s, size, width, height);
    form->formid = first + 1 + k;
    snprintf(form->name, sizeof(form->name), "timor spot %d", k + 1);
    form->source[0] = s->source[0] / width;
    form->source[1] = s->source[1] / height;
    forms = g_list_prepend(forms, form);

    dt_masks_point_group_t *member = calloc(1, sizeof(dt_masks_point_group_t));
    member->formid = form->formid;
    member->parentid = first;
    member->state = DT_MASKS_STATE_USE | DT_MASKS_STATE_SHOW;
    member->opacity = s->opacity / 100.0f;
    member->group_opacity = 1.0f;
    group->points = g_list_append(group->points, member);
  }
  return g_list_reverse(g_list_prepend(forms, group));
}

static void _put(dt_iop_module_t *m, void *params, const int k, const char *name, const double value)
{
  char full[64];
  snprintf(full, sizeof(full), "rt_forms[%d].%s", k, name);
  dt_introspection_type_t type;
  void *p = bridge_parameter(m, params, full, &type);
  if(p) bridge_write(p, type, value);
}

gboolean spots_settings(const tt_retouch *retouch, const dt_mask_id_t first, dt_iop_module_t *m, void *params)
{
  if(!_works(retouch)) return FALSE;
  for(int k = 0; k < retouch->count; k++)
  {
    _put(m, params, k, "formid", first + 1 + k);
    _put(m, params, k, "algorithm", retouch->spots[k].kind == TT_CLONE ? 1 : 2);
    _put(m, params, k, "distort_mode", 2); // its newest way to follow the lens correction
  }
  return TRUE;
}

/* -------------------------------------------------------- where to take it */

#define SAMPLES 3000   // about how many pixels are compared for each place
#define DIRECTIONS 24
static const float DISTANCES[] = { 2.3f, 3.0f, 4.0f, 5.5f, 7.5f, 10.0f, 14.0f }; // in sizes

typedef struct _sample_t { float x, y, color[3]; gboolean inside; } _sample_t;

/* about as different as it looks */
static gboolean _color(const tt_frame *f, const float x, const float y, float color[3])
{
  if(!(x >= 0.0f && y >= 0.0f && x < f->width && y < f->height)) return FALSE;
  const __fp16 *p = (const __fp16 *)((const uint8_t *)f->pixels + f->bytes_per_row * (int)y) + 4 * (int)x;
  for(int c = 0; c < 3; c++) color[c] = sqrtf(fmaxf(p[c], 0.0f));
  return TRUE;
}

/* how far a place is from the line through the points */
static float _distance(const float *points, const int count, const float x, const float y)
{
  float least = hypotf(x - points[0], y - points[1]);
  for(int k = 0; k + 1 < count; k++)
  {
    const float *a = points + 2 * k, dx = a[2] - a[0], dy = a[3] - a[1], length = dx * dx + dy * dy;
    const float t = length > 0.0f ? CLAMP(((x - a[0]) * dx + (y - a[1]) * dy) / length, 0.0f, 1.0f) : 0.0f;
    least = fminf(least, hypotf(x - a[0] - t * dx, y - a[1] - t * dy));
  }
  return least;
}

static float _difference(const float a[3], const float b[3])
{
  return (fabsf(a[0] - b[0]) + fabsf(a[1] - b[1]) + fabsf(a[2] - b[2])) / 3.0f;
}

/* How badly the place that is this far away would do: what is around it should go on as what
 * is around the spot, and there should be nothing on it. */
static float _cost(const tt_frame *f, const GArray *samples, const float dx, const float dy)
{
  float around[3] = { 0.0f }, there[3] = { 0.0f };
  int ring = 0, inside = 0;
  float colors[2 * SAMPLES][3];
  const int count = MIN((int)samples->len, 2 * SAMPLES);
  for(int k = 0; k < count; k++)
  {
    const _sample_t *s = &g_array_index(samples, _sample_t, k);
    if(!_color(f, s->x + dx, s->y + dy, colors[k])) return INFINITY;
    if(s->inside) { inside++; continue; }
    for(int c = 0; c < 3; c++) { around[c] += s->color[c]; there[c] += colors[k][c]; }
    ring++;
  }
  if(!ring || !inside) return INFINITY;
  float offset[3];
  for(int c = 0; c < 3; c++)
  {
    around[c] /= ring;
    there[c] /= ring;
    offset[c] = there[c] - around[c];
  }
  float other = 0.0f, rough = 0.0f, bump = 0.0f;
  for(int k = 0; k < count; k++)
  {
    const _sample_t *s = &g_array_index(samples, _sample_t, k);
    if(s->inside) { bump += _difference(colors[k], there); continue; }
    const float moved[3] = { colors[k][0] - offset[0], colors[k][1] - offset[1], colors[k][2] - offset[2] };
    other += _difference(moved, s->color);
    rough += _difference(s->color, around);
  }
  const float none[3] = { 0.0f };
  return other / ring + 0.35f * _difference(offset, none) + fmaxf(bump / inside - 1.2f * rough / ring, 0.0f);
}

bool tt_suggest_source(const tt_frame *f, const float size, const float *points, const int32_t count,
                       const float *avoid, const int32_t avoid_count, float move[2])
{
  if(count < 1 || !(size > 0.0f)) return false;
  const float reach = 1.7f * size;
  float box[4] = { INFINITY, INFINITY, -INFINITY, -INFINITY };
  for(int k = 0; k < 2 * count; k++)
  {
    box[k % 2] = fminf(box[k % 2], points[k] - reach);
    box[2 + k % 2] = fmaxf(box[2 + k % 2], points[k] + reach);
  }
  const float step = fmaxf(1.0f, sqrtf((box[2] - box[0]) * (box[3] - box[1]) / SAMPLES));
  GArray *samples = g_array_new(FALSE, FALSE, sizeof(_sample_t));
  for(float y = box[1]; y <= box[3]; y += step)
    for(float x = box[0]; x <= box[2]; x += step)
    {
      const float far = _distance(points, count, x, y);
      _sample_t s = { .x = x, .y = y, .inside = far <= size };
      if((s.inside || (far > 1.1f * size && far <= reach)) && _color(f, x, y, s.color)) g_array_append_val(samples, s);
    }
  float best = INFINITY;
  for(size_t d = 0; d < G_N_ELEMENTS(DISTANCES); d++)
    for(int k = 0; k < DIRECTIONS; k++)
    {
      const float angle = 2.0f * M_PI_F * (k + 0.5f * (d % 2)) / DIRECTIONS, far = fmaxf(DISTANCES[d] * size, 4.0f);
      const float dx = far * cosf(angle), dy = far * sinf(angle);
      // a little farther is as good, but not better
      float cost = 0.002f * DISTANCES[d];
      gboolean free = TRUE;
      for(int i = 0; free && i < count; i++)
      {
        const float x = points[2 * i] + dx, y = points[2 * i + 1] + dy;
        free = _distance(points, count, x, y) >= 2.1f * size;
        for(int a = 0; a < avoid_count; a++)
          if(hypotf(x - avoid[3 * a], y - avoid[3 * a + 1]) < size + avoid[3 * a + 2]) cost += 0.2f / count;
      }
      if(!free || cost >= best) continue;
      cost += _cost(f, samples, dx, dy);
      if(cost >= best) continue;
      best = cost;
      move[0] = dx;
      move[1] = dy;
    }
  g_array_free(samples, TRUE);
  return isfinite(best);
}

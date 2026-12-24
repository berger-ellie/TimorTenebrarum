/*
    What haze removal goes by, found piece by piece.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

#include "haze.h"

#include "common/box_filters.h"
#include "common/iop_profile.h"
#include "common/mipmap_cache.h"
#include "develop/frame.h"
#include "develop/imageop.h"
#include "develop/pixelpipe_hb.h"

#include <float.h>
#include <math.h>
#include <time.h>

/* as in darktable's hazeremoval.c */
#define HAZIEST 0.95f   // the share of the pixels that has less haze
#define BRIGHTEST 0.95f // and of these the one that is darker
#define WINDOW 4.0f     // how far the darkest color around a pixel is looked for, at full size

/* What the modules before it do to a pixel depends on what is around it: this much more is
 * rendered on each side. */
#define AROUND 64
/* darktable's highlights module looks at the whole raw file each time, so small pieces take
 * much longer in all. What is waited for is not the piece, but one of its steps. */
#define PIECE_MS 80.0
/* in pixels of the photo at full size */
#define FIRST_PIECE (1 << 20)
#define SMALLEST_PIECE (1 << 19)
#define LARGEST_PIECE (1 << 23)
#define MOST_SPOTS (6 << 20)

typedef struct spot_t { float dark, color[3]; uint32_t at; } spot_t;

struct haze_search_t
{
  dt_develop_t *dev;
  dt_iop_module_t *haze;
  const dt_iop_module_t *without;
  dt_iop_roi_t all; // what haze removal gets in an export
  int window;
  int left, top, height; // the next piece; the pieces beside each other are as high
  double pixels;         // for the next one, of the photo at full size
  // the pixels that can still be among the haziest
  spot_t *spots;
  size_t count, room;
  float least;    // they are at least this hazy
  uint32_t every; // only each so-many-th pixel counts, if too many are the same
};

static double _now_ms(void)
{
  return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6;
}

static gboolean _is_frame(const dt_iop_module_t *m)
{
  return !strcmp(m->op, "ashift") || !strcmp(m->op, "flip") || !strcmp(m->op, "crop");
}

/* The photo up to the haze removal, or with what turns and crops it, too. */
static gboolean _begin_pipe(const haze_search_t *s, dt_dev_pixelpipe_t *pipe, dt_mipmap_buffer_t *raw,
                            const int width, const int height, const gboolean with_frame)
{
  dt_mipmap_cache_get(raw, s->dev->image_storage.id, DT_MIPMAP_FULL, DT_MIPMAP_BLOCKING, 'r');
  if(!raw->buf || !dt_dev_pixelpipe_init_thumbnail(pipe, width, height))
  {
    dt_mipmap_cache_release(raw);
    return FALSE;
  }
  dt_dev_pixelpipe_set_input(pipe, s->dev, (float *)raw->buf, raw->width, raw->height, raw->iscale);
  dt_dev_pixelpipe_create_nodes(pipe, s->dev);
  dt_dev_pixelpipe_synch_all(pipe, s->dev);
  for(GList *l = pipe->nodes; l; l = g_list_next(l))
  {
    dt_dev_pixelpipe_iop_t *piece = l->data;
    if(piece->module == s->without || (piece->module->iop_order >= s->haze->iop_order && !(with_frame && _is_frame(piece->module))))
      piece->enabled = FALSE;
  }
  dt_dev_pixelpipe_get_dimensions(pipe, s->dev, pipe->iwidth, pipe->iheight, &pipe->processed_width, &pipe->processed_height);
  return TRUE;
}

static void _end_pipe(dt_dev_pixelpipe_t *pipe, dt_mipmap_buffer_t *raw)
{
  dt_dev_pixelpipe_cleanup(pipe);
  dt_mipmap_cache_release(raw);
}

haze_search_t *haze_begin(dt_develop_t *dev, dt_iop_module_t *haze, const int size, const dt_iop_module_t *without)
{
  haze_search_t *s = g_malloc0(sizeof(haze_search_t));
  *s = (haze_search_t){ .dev = dev, .haze = haze, .without = without, .pixels = FIRST_PIECE, .every = 1, .least = -FLT_MAX };
  dt_dev_pixelpipe_t pipe;
  dt_mipmap_buffer_t raw;
  if(!_begin_pipe(s, &pipe, &raw, 1, 1, TRUE)) goto nothing;
  const float scale = size > 0 ? fminf(1.0f, size / (float)MAX(MAX(pipe.processed_width, pipe.processed_height), 1)) : 1.0f;
  s->all = (dt_iop_roi_t){ 0, 0, scale * pipe.processed_width, scale * pipe.processed_height, scale };
  // what the modules after it would ask for
  for(GList *l = g_list_last(pipe.nodes); l; l = g_list_previous(l))
  {
    dt_dev_pixelpipe_iop_t *piece = l->data;
    if(!piece->enabled || piece->module->iop_order <= haze->iop_order) continue;
    const dt_iop_roi_t out = s->all;
    piece->module->modify_roi_in(piece->module, piece, &out, &s->all);
  }
  s->window = 2 + (int)ceilf(WINDOW * CLIP(s->all.scale / pipe.iscale));
  _end_pipe(&pipe, &raw);
  if(s->all.width > 0 && s->all.height > 0) return s;
nothing:
  g_free(s);
  return NULL;
}

/* 4 floats a pixel, in the pipe's memory, or NULL */
static float *_render(dt_dev_pixelpipe_t *pipe, const haze_search_t *s, const dt_iop_roi_t *part)
{
  if(dt_dev_pixelpipe_process(pipe, s->dev, part->x, part->y, part->width, part->height, part->scale, DT_DEVICE_NONE)
     || !pipe->backbuf) return NULL;
  // it is as the last module has left it
  dt_dev_pixelpipe_iop_t *last = NULL;
  for(GList *l = pipe->nodes; l; l = g_list_next(l))
    if(((dt_dev_pixelpipe_iop_t *)l->data)->enabled) last = l->data;
  float *pixels = (float *)pipe->backbuf;
  int space = last ? last->module->output_colorspace(last->module, pipe, last) : IOP_CS_RGB;
  if(space == IOP_CS_LAB)
    dt_ioppr_transform_image_colorspace(last->module, pixels, pixels, part->width, part->height, space, IOP_CS_RGB,
                                        &space, dt_ioppr_get_pipe_work_profile_info(pipe));
  return pixels;
}

/* the value that so many are not smaller than; changes the order */
static float _nth_largest(float *values, const size_t count, const size_t n)
{
  size_t first = 0, last = count, at = count - n;
  while(last - first > 1)
  {
    const float a = values[first], b = values[first + (last - first) / 2], c = values[last - 1];
    const float pivot = MAX(MIN(a, b), MIN(MAX(a, b), c));
    // smaller ones, the same, larger ones
    size_t less = first, i = first, more = last;
    while(i < more)
    {
      const float v = values[i];
      if(v < pivot) { values[i++] = values[less]; values[less++] = v; }
      else if(v > pivot) { values[i] = values[--more]; values[more] = v; }
      else i++;
    }
    if(at < less) last = less;
    else if(at >= more) first = more;
    else return pivot;
  }
  return values[at];
}

/* how many of the pixels are the haziest */
static size_t _most(const haze_search_t *s)
{
  const size_t all = ((size_t)s->all.width * s->all.height + s->every - 1) / s->every;
  return all - (size_t)(all * HAZIEST);
}

/* leaves out what cannot be among them any more */
static void _sift(haze_search_t *s)
{
  size_t most = _most(s);
  if(s->count > most)
  {
    float *dark = g_malloc(sizeof(float) * s->count);
    for(size_t k = 0; k < s->count; k++) dark[k] = s->spots[k].dark;
    s->least = _nth_largest(dark, s->count, most);
    g_free(dark);
  }
  while(TRUE)
  {
    size_t kept = 0;
    for(size_t k = 0; k < s->count; k++)
      if(s->spots[k].dark >= s->least && s->spots[k].at % s->every == 0) s->spots[kept++] = s->spots[k];
    s->count = kept;
    if(kept <= MOST_SPOTS) break;
    s->every *= 2;
  }
}

static void _add(haze_search_t *s, const spot_t spot)
{
  if(s->count == s->room)
  {
    s->room = MAX(2 * s->room, 1 << 16);
    s->spots = g_realloc(s->spots, sizeof(spot_t) * s->room);
  }
  s->spots[s->count++] = spot;
}

/* adds the pixels of a piece, of which only the middle counts */
static void _take(haze_search_t *s, const float *pixels, const dt_iop_roi_t *part, const dt_iop_roi_t *middle)
{
  const size_t size = (size_t)part->width * part->height;
  float *dark = dt_alloc_align_float(size);
  if(!dark) return;
  DT_OMP_FOR()
  for(size_t k = 0; k < size; k++) dark[k] = MIN(MIN(pixels[4 * k], pixels[4 * k + 1]), pixels[4 * k + 2]);
  dt_box_min(dark, part->height, part->width, 1, s->window);
  for(int y = middle->y; y < middle->y + middle->height; y++)
    for(int x = middle->x; x < middle->x + middle->width; x++)
    {
      const size_t k = (size_t)(y - part->y) * part->width + x - part->x;
      if(!(dark[k] >= s->least)) continue;
      const uint32_t at = (uint32_t)(y - s->all.y) * s->all.width + x - s->all.x;
      if(at % s->every) continue;
      _add(s, (spot_t){ dark[k], { pixels[4 * k], pixels[4 * k + 1], pixels[4 * k + 2] }, at });
    }
  dt_free_align(dark);
  if(s->count > 1.25 * _most(s) || s->count > MOST_SPOTS) _sift(s);
}

gboolean haze_is_done(const haze_search_t *s)
{
  return s->top >= s->all.height;
}

float haze_part_done(const haze_search_t *s)
{
  return (s->top + (float)s->height * s->left / s->all.width) / s->all.height;
}

gboolean haze_step(haze_search_t *s)
{
  if(haze_is_done(s)) return TRUE;
  if(!s->left)
  {
    // about as high as wide, and none is much smaller than the others
    const double rows = fmax(1.0, round(s->all.height / fmin(s->all.scale * sqrt(s->pixels), s->all.height)));
    s->height = MIN((int)ceil(s->all.height / rows), s->all.height - s->top);
  }
  const double shown = (double)s->all.scale * s->all.scale;
  int width = CLAMP((int)(shown * s->pixels / s->height), 1, s->all.width - s->left);
  if(s->all.width - s->left - width < width / 2) width = s->all.width - s->left;
  const dt_iop_roi_t middle = { s->all.x + s->left, s->all.y + s->top, width, s->height, s->all.scale };
  const int around = MAX(AROUND, 2 * s->window);
  dt_iop_roi_t part = { MAX(s->all.x, middle.x - around), MAX(s->all.y, middle.y - around), 0, 0, s->all.scale };
  part.width = MIN(s->all.x + s->all.width, middle.x + middle.width + around) - part.x;
  part.height = MIN(s->all.y + s->all.height, middle.y + middle.height + around) - part.y;

  const double start = _now_ms();
  dt_dev_pixelpipe_t pipe;
  dt_mipmap_buffer_t raw;
  if(!_begin_pipe(s, &pipe, &raw, part.width, part.height, FALSE)) return FALSE;
  const float *pixels = _render(&pipe, s, &part);
  if(pixels) _take(s, pixels, &part, &middle);
  _end_pipe(&pipe, &raw);
  if(!pixels) return FALSE;

  s->left += middle.width;
  if(s->left >= s->all.width)
  {
    s->left = 0;
    s->top += s->height;
  }
  const double pixels_now = middle.width * middle.height / shown;
  s->pixels = CLAMP(pixels_now * PIECE_MS / fmax(_now_ms() - start, 1.0), SMALLEST_PIECE, LARGEST_PIECE);
  return TRUE;
}

gboolean haze_found(haze_search_t *s, float found[4])
{
  if(!haze_is_done(s) || !s->count) return FALSE;
  _sift(s);
  float *sums = g_malloc(sizeof(float) * s->count);
  for(size_t k = 0; k < s->count; k++) sums[k] = s->spots[k].color[0] + s->spots[k].color[1] + s->spots[k].color[2];
  const float bright = _nth_largest(sums, s->count, s->count - (size_t)(s->count * BRIGHTEST));
  g_free(sums);
  double color[3] = { 0.0 };
  size_t count = 0;
  for(size_t k = 0; k < s->count; k++)
  {
    const float *c = s->spots[k].color;
    if(!(c[0] + c[1] + c[2] >= bright)) continue;
    for(int i = 0; i < 3; i++) color[i] += c[i];
    count++;
  }
  for(int i = 0; i < 3; i++) found[i] = color[i] / MAX(count, 1);
  found[3] = s->least > 0.0f ? -1.125f * logf(s->least) : logf(FLT_MAX) / 2;
  return TRUE;
}

void haze_end(haze_search_t *s)
{
  if(!s) return;
  g_free(s->spots);
  g_free(s);
}

/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * The model looks at a photo once, which takes a second or a few, and then tells within a
 * moment what is where somebody clicks. What it answers is rough at the edges, so
 * darktable has it look again at what it found, and then moves the edges to those in the
 * photo. The steps here are those of darktable's own object masks (develop/masks/object.c),
 * which cannot be used without its window.
 */

#include "objects.h"
#include "adjust.h"

#include "ai/backend.h"
#include "common/ai/segmentation.h"
#include "common/darktable.h"
#include "common/densecrf.h"
#include "common/distance_transform.h"
#include "common/image.h"

#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <zlib.h>

#define MODEL "mask-object-sam21-small"
#define SELECTED 0.5f    // from here on something belongs to the object
#define EDGE 0.05f       // and down to here to its edge
#define PASSES 2
#define REST_SECONDS 60  // so long after the last click it gives its memory back
#define CLICK 3          // numbers for each

/* ------------------------------------------------------- what was found */

typedef struct object_t
{
  int width, height;
  float place[4];
  uint8_t *packed;       // a byte for each pixel, as zlib makes it smaller
  size_t length;
} object_t;

/* All that this session has seen. They take 5 to 50 KB each, and undo may want any of them. */
static struct { pthread_mutex_t lock; GHashTable *all; } found = { PTHREAD_MUTEX_INITIALIZER };

static void _free_object(gpointer object)
{
  g_free(((object_t *)object)->packed);
  g_free(object);
}

/* It owns the object from here on, whose name is made from what is in it. */
static void _keep_object(object_t *o, char name[TT_NAME])
{
  const int32_t size[2] = { o->width, o->height };
  dt_hash_t hash = dt_hash(DT_INITHASH, size, sizeof(size));
  hash = dt_hash(hash, o->place, sizeof(o->place));
  hash = dt_hash(hash, o->packed, o->length);
  snprintf(name, TT_NAME, "%016" G_GINT64_MODIFIER "x", (guint64)hash);
  pthread_mutex_lock(&found.lock);
  if(!found.all) found.all = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, _free_object);
  if(g_hash_table_contains(found.all, name)) _free_object(o);
  else g_hash_table_insert(found.all, g_strdup(name), o);
  pthread_mutex_unlock(&found.lock);
}

static object_t *_pack(const uint8_t *pixels, const int width, const int height, const float place[4])
{
  uLongf length = compressBound((uLong)width * height);
  uint8_t *packed = g_malloc(length);
  if(compress2(packed, &length, pixels, (uLong)width * height, 6) != Z_OK)
  {
    g_free(packed);
    return NULL;
  }
  object_t *o = g_malloc0(sizeof(object_t));
  *o = (object_t){ width, height, { place[0], place[1], place[2], place[3] }, g_realloc(packed, length), length };
  return o;
}

/* its pixels, for g_free() */
static uint8_t *_unpack(const char *name, object_t *o)
{
  uint8_t *pixels = NULL;
  pthread_mutex_lock(&found.lock);
  const object_t *there = found.all ? g_hash_table_lookup(found.all, name) : NULL;
  if(there)
  {
    *o = *there;
    uLongf length = (uLongf)o->width * o->height;
    pixels = g_malloc(length);
    if(uncompress(pixels, &length, o->packed, o->length) != Z_OK || length != (uLongf)o->width * o->height) g_clear_pointer(&pixels, g_free);
  }
  pthread_mutex_unlock(&found.lock);
  return pixels;
}

void objects_draw(const char *name, const int width, const int height, const float scale, float *out)
{
  object_t o;
  uint8_t *pixels = _unpack(name, &o);
  if(!pixels)
  {
    dt_print(DT_DEBUG_ALWAYS, "[timor] there is no object %s", name);
    return;
  }
  const float per_x = o.width / ((o.place[2] - o.place[0]) * scale), per_y = o.height / ((o.place[3] - o.place[1]) * scale);
  const float left = o.place[0] * scale, top = o.place[1] * scale;
  DT_OMP_FOR()
  for(int y = 0; y < height; y++)
  {
    const float v = CLAMP((y + 0.5f - top) * per_y - 0.5f, 0.0f, o.height - 1.0f);
    const int row = MIN((int)v, MAX(o.height - 2, 0));
    const uint8_t *a = pixels + (size_t)row * o.width, *b = o.height > 1 ? a + o.width : a;
    const float down = v - row;
    for(int x = 0; x < width; x++)
    {
      const float u = CLAMP((x + 0.5f - left) * per_x - 0.5f, 0.0f, o.width - 1.0f);
      const int column = MIN((int)u, MAX(o.width - 2, 0)), next = MIN(column + 1, o.width - 1);
      const float right = u - column;
      const float above = a[column] + (a[next] - a[column]) * right, below = b[column] + (b[next] - b[column]) * right;
      out[(size_t)y * width + x] = (above + (below - above) * down) / 255.0f;
    }
  }
  g_free(pixels);
}

/* As in
 *   object id=0123456789abcdef size=2048,1365 place=0,0,1,0.6666 data=... */
void objects_as_text(const char *name, GString *text)
{
  pthread_mutex_lock(&found.lock);
  const object_t *o = found.all ? g_hash_table_lookup(found.all, name) : NULL;
  if(o)
  {
    g_string_append_printf(text, "\nobject id=%s size=%d,%d place=", name, o->width, o->height);
    for(int k = 0; k < 4; k++)
    {
      char number[G_ASCII_DTOSTR_BUF_SIZE];
      g_string_append_printf(text, "%s%s", k ? "," : "", g_ascii_formatd(number, sizeof(number), "%.9g", o->place[k]));
    }
    char *data = g_base64_encode(o->packed, o->length);
    g_string_append_printf(text, " data=%s", data);
    g_free(data);
  }
  pthread_mutex_unlock(&found.lock);
}

gboolean objects_from_line(const char *line)
{
  if(!g_str_has_prefix(line, "object ")) return FALSE;
  char **parts = g_strsplit(line, " ", -1);
  const char *id = "", *data = NULL;
  object_t o = { 0 };
  int places = 0;
  for(char **p = parts; *p; p++)
  {
    if(g_str_has_prefix(*p, "id=")) id = *p + strlen("id=");
    if(g_str_has_prefix(*p, "data=")) data = *p + strlen("data=");
    if(g_str_has_prefix(*p, "size=")) sscanf(*p, "size=%d,%d", &o.width, &o.height);
    if(!g_str_has_prefix(*p, "place=")) continue;
    char **numbers = g_strsplit(*p + strlen("place="), ",", 4);
    for(; places < 4 && numbers[places]; places++) o.place[places] = g_ascii_strtod(numbers[places], NULL);
    g_strfreev(numbers);
  }
  pthread_mutex_lock(&found.lock);
  const gboolean known = found.all && g_hash_table_contains(found.all, id);
  pthread_mutex_unlock(&found.lock);
  if(!known && data && o.width > 0 && o.width <= 2 * OBJECTS_SIZE && o.height > 0 && o.height <= 2 * OBJECTS_SIZE
     && places == 4 && o.place[2] > o.place[0] && o.place[3] > o.place[1])
  {
    gsize length = 0;
    char name[TT_NAME];
    o.packed = g_base64_decode(data, &length);
    o.length = length;
    _keep_object(bridge_copy(&o, sizeof(o)), name);
    if(strcmp(name, id)) dt_print(DT_DEBUG_ALWAYS, "[timor] object %s is not what it was", id);
  }
  g_strfreev(parts);
  return TRUE;
}

/* -------------------------------------------------- the photo for the model */

static float _shown(const float linear)
{
  const float v = CLAMP(linear, 0.0f, 1.0f);
  return v <= 0.0031308f ? 12.92f * v : 1.055f * powf(v, 1.0f / 2.4f) - 0.055f;
}

/* Where a place in the photo is once that is turned, and back. Both count in pixels of the
 * picture they are in, width and height are of the one before. */
static void _turn(const int turned, const int width, const int height, float *x, float *y)
{
  if(turned & ORIENTATION_FLIP_X) *x = width - *x;
  if(turned & ORIENTATION_FLIP_Y) *y = height - *y;
  if(!(turned & ORIENTATION_SWAP_XY)) return;
  const float was = *x;
  *x = *y;
  *y = was;
}

/* As a camera would show it, more or less, and turned the right way: the model has learned from
 * photos that people had put on the internet. */
static uint8_t *_as_shown(const objects_photo_t *p, int *width, int *height)
{
  const size_t size = (size_t)p->width * p->height;
  const gboolean swap = (p->turned & ORIENTATION_SWAP_XY) != 0;
  const int w = *width = swap ? p->height : p->width, h = *height = swap ? p->width : p->height;
  double sum = 0.0;
  DT_OMP_FOR(reduction(+ : sum))
  for(size_t k = 0; k < size; k++)
  {
    const float *in = p->pixels + 4 * k;
    sum += log(fmaxf(0.2627f * in[0] + 0.6780f * in[1] + 0.0593f * in[2], 1e-4f));
  }
  // so that the middle of it is middle gray, but a dark photo may stay a bit dark
  const float brighter = powf(0.18f / expf(sum / size), 0.8f);
  uint8_t *out = g_malloc(3 * size);
  DT_OMP_FOR()
  for(int y = 0; y < p->height; y++)
    for(int x = 0; x < p->width; x++)
    {
      float at_x = x + 0.5f, at_y = y + 0.5f, v[3];
      const float *in = p->pixels + 4 * ((size_t)y * p->width + x);
      _turn(p->turned, p->width, p->height, &at_x, &at_y);
      uint8_t *to = out + 3 * ((size_t)CLAMP((int)at_y, 0, h - 1) * w + CLAMP((int)at_x, 0, w - 1));
      for(int c = 0; c < 3; c++) v[c] = 1.0f - expf(-1.1f * brighter * fmaxf(in[c], 0.0f));
      to[0] = 255.0f * _shown(1.6605f * v[0] - 0.5876f * v[1] - 0.0728f * v[2]) + 0.5f;
      to[1] = 255.0f * _shown(-0.1246f * v[0] + 1.1329f * v[1] - 0.0083f * v[2]) + 0.5f;
      to[2] = 255.0f * _shown(-0.0182f * v[0] - 0.1006f * v[1] + 1.1187f * v[2]) + 0.5f;
    }
  return out;
}

/* --------------------------------------------------- what the clicks mean */

/* Those pixels that hang together with the ones already in it. next has to_do of them and room for
 * all; labels[k] is what each belongs to, or 0. A pixel belongs to whatever reaches it first. */
static void _grow(const float *mask, int *labels, int *next, int to_do, const int width, const int height, const float from)
{
  for(int k = 0; k < to_do; k++)
  {
    const int p = next[k], x = p % width, y = p / width;
    const int around[4] = { x > 0 ? p - 1 : p, x + 1 < width ? p + 1 : p, y > 0 ? p - width : p, y + 1 < height ? p + width : p };
    for(int n = 0; n < 4; n++)
      if(!labels[around[n]] && mask[around[n]] > from)
      {
        labels[around[n]] = labels[p];
        next[to_do++] = around[n];
      }
  }
}

/* The model also selects a little here and there. Only what was clicked on stays, with its
 * soft edge, or else the largest part. */
static void _only_clicked(float *mask, const int width, const int height, const dt_seg_point_t *clicks, const int count)
{
  const int size = width * height;
  int *labels = g_malloc0(sizeof(int) * size), *next = g_malloc(sizeof(int) * size);
  int parts = 0, largest = 0, most = 0;
  for(int k = 0; k < size; k++)
  {
    if(labels[k] || mask[k] <= SELECTED) continue;
    labels[k] = ++parts;
    next[0] = k;
    _grow(mask, labels, next, 1, width, height, SELECTED);
  }
  int *areas = g_malloc0(sizeof(int) * (parts + 1)), begin = 0;
  for(int k = 0; k < size; k++)
  {
    if(!labels[k]) continue;
    areas[labels[k]]++;
    next[begin++] = k;
  }
  for(int k = 1; k <= parts; k++)
    if(areas[k] > most)
    {
      most = areas[k];
      largest = k;
    }
  _grow(mask, labels, next, begin, width, height, EDGE);

  gboolean *stays = g_malloc0(sizeof(gboolean) * (parts + 1)), any = FALSE;
  for(int k = 0; k < count; k++)
  {
    if(clicks[k].label != 1) continue;
    const int label = labels[CLAMP((int)lrintf(clicks[k].y), 0, height - 1) * width + CLAMP((int)lrintf(clicks[k].x), 0, width - 1)];
    stays[label] = TRUE;
    any |= label != 0;
  }
  if(!any) stays[largest] = TRUE;
  stays[0] = FALSE;
  for(int k = 0; k < size; k++)
    if(!stays[labels[k]]) mask[k] = 0.0f;
  g_free(stays);
  g_free(areas);
  g_free(next);
  g_free(labels);
}

/* How much of what one of two selects the other does, too. */
static float _alike(const float *a, const float *b, const size_t size)
{
  size_t both = 0, any = 0;
  DT_OMP_FOR(reduction(+ : both, any))
  for(size_t k = 0; k < size; k++)
  {
    const int in_a = a[k] > SELECTED, in_b = b[k] > SELECTED;
    both += in_a & in_b;
    any += in_a | in_b;
  }
  return any ? (float)both / any : 1.0f;
}

/* The middle of the widest place in it that is not close to a click, for a click of our own. */
static gboolean _middle(const float *mask, const int width, const int height, const dt_seg_point_t *clicks, const int count, dt_seg_point_t *middle)
{
  const float least = 4.0f, away = 8.0f;
  float *far = dt_alloc_align_float((size_t)width * height), best = least;
  if(!far) return FALSE;
  dt_image_distance_transform(mask, far, width, height, SELECTED, DT_DISTANCE_TRANSFORM_MASK);
  for(int y = 0; y < height; y++)
    for(int x = 0; x < width; x++)
    {
      if(far[(size_t)y * width + x] <= best) continue;
      gboolean close = FALSE;
      for(int k = 0; k < count && !close; k++) close = clicks[k].label == 1 && hypotf(clicks[k].x - x, clicks[k].y - y) < away;
      if(close) continue;
      best = far[(size_t)y * width + x];
      *middle = (dt_seg_point_t){ x, y, 1 };
    }
  dt_free_align(far);
  return best > least;
}

/* A box around it, a bit larger. */
static gboolean _box(const float *mask, const int width, const int height, dt_seg_point_t corners[2])
{
  int left = width, right = -1, top = height, bottom = -1;
  for(int y = 0; y < height; y++)
    for(int x = 0; x < width; x++)
      if(mask[(size_t)y * width + x] > SELECTED)
      {
        left = MIN(left, x);
        right = MAX(right, x);
        top = MIN(top, y);
        bottom = MAX(bottom, y);
      }
  if(right < 0) return FALSE;
  const int more_x = 0.05f * (right - left) + 1, more_y = 0.05f * (bottom - top) + 1;
  corners[0] = (dt_seg_point_t){ MAX(left - more_x, 0), MAX(top - more_y, 0), 2 };
  corners[1] = (dt_seg_point_t){ MIN(right + more_x, width - 1), MIN(bottom + more_y, height - 1), 3 };
  return TRUE;
}

/* Moves its edges to those of the photo, and makes what is inside of them whole. That takes a
 * second for a whole photo, so only what is around the object is looked at. */
static void _to_edges(float *mask, const uint8_t *photo, const int width, const int height)
{
  const int around = 64;
  int left = width, right = -1, top = height, bottom = -1;
  for(int y = 0; y < height; y++)
    for(int x = 0; x < width; x++)
      if(mask[(size_t)y * width + x] > EDGE)
      {
        left = MIN(left, x);
        right = MAX(right, x);
        top = MIN(top, y);
        bottom = MAX(bottom, y);
      }
  if(right < 0) return;
  left = MAX(left - around, 0);
  top = MAX(top - around, 0);
  const int w = MIN(right + around + 1, width) - left, h = MIN(bottom + around + 1, height) - top;
  float *part = g_malloc(sizeof(float) * w * h);
  uint8_t *colors = g_malloc((size_t)3 * w * h);
  for(int y = 0; y < h; y++)
  {
    const size_t from = (size_t)(top + y) * width + left;
    memcpy(part + (size_t)y * w, mask + from, sizeof(float) * w);
    memcpy(colors + (size_t)3 * y * w, photo + 3 * from, 3 * w);
  }
  // the values are darktable's
  dt_dense_crf_binary(part, colors, w, h, 5.0f, 10.0f, 3.0f, 10.0f, 3);
  for(int y = 0; y < h; y++) memcpy(mask + (size_t)(top + y) * width + left, part + (size_t)y * w, sizeof(float) * w);
  g_free(colors);
  g_free(part);
}

/* What they select, a number from 0 to 1 for each pixel; or NULL, also if that is nothing. */
static float *_select(dt_seg_context_t *model, const dt_seg_point_t *clicks, const int count)
{
  int width = 0, height = 0, points = count;
  dt_seg_point_t *all = g_malloc(sizeof(dt_seg_point_t) * (count + 3 * PASSES));
  memcpy(all, clicks, sizeof(dt_seg_point_t) * count);
  gboolean boxed = FALSE;
  for(int k = 0; k < count; k++) boxed |= clicks[k].label > 1;
  const gboolean by_box = boxed;
  // the answer to the same clicks is always the same
  dt_seg_reset_prev_mask(model);
  float *mask = NULL;
  for(int pass = 0; pass < PASSES; pass++)
  {
    float *next = dt_seg_compute_mask(model, all, points, &width, &height);
    if(!next) break;
    const gboolean enough = mask && _alike(mask, next, (size_t)width * height) > 0.99f;
    g_free(mask);
    mask = next;
    if(enough || pass + 1 == PASSES) break;
    const int before = points;
    if(_middle(mask, width, height, all, points, &all[points])) points++;
    if(!boxed && dt_seg_supports_box(model) && _box(mask, width, height, &all[points]))
    {
      points += 2;
      boxed = TRUE;
    }
    if(points == before) break;
  }
  g_free(all);
  if(!mask) return NULL;
  // in a box there may be several parts of one thing
  gboolean on_it = FALSE;
  for(int k = 0; k < count; k++) on_it |= clicks[k].label == 1;
  if(on_it || !by_box) _only_clicked(mask, width, height, clicks, count);
  const uint8_t *photo = dt_seg_get_encoded_rgb(model, NULL, NULL);
  if(photo) _to_edges(mask, photo, width, height);
  dt_seg_point_t corners[2];
  if(!_box(mask, width, height, corners)) g_clear_pointer(&mask, g_free);
  return mask;
}

/* ----------------------------------------------------------- the finder */

static struct
{
  char *folder;
  void (*answer)(void *context, const tt_object *object);
  void *context;
  gboolean tells_times;

  pthread_mutex_t lock; // for everything down to the next comment
  pthread_cond_t wake, idle;
  pthread_t thread;
  gboolean runs, stop, busy;
  int32_t knows;         // the photo it has looked at or is about to
  objects_photo_t photo; // the one to look at next, if it has pixels
  gboolean asked;
  int32_t asked_about;
  float *clicks;
  int count;

  // only its own thread uses the rest
  dt_ai_environment_t *models;
  dt_seg_context_t *model;
  objects_photo_t seen;  // without its pixels
} finder = { .lock = PTHREAD_MUTEX_INITIALIZER, .wake = PTHREAD_COND_INITIALIZER, .idle = PTHREAD_COND_INITIALIZER };

static void _forget_model(void)
{
  dt_seg_free(finder.model);
  finder.model = NULL;
  if(finder.models) dt_ai_env_destroy(finder.models);
  finder.models = NULL;
}

static gboolean _encode(const uint8_t *rgb, const int width, const int height)
{
  if(!finder.models) finder.models = dt_ai_env_init(finder.folder);
  if(!finder.models) return FALSE;
  if(!finder.model) finder.model = dt_seg_load(finder.models, MODEL);
  if(!finder.model) return FALSE;
  dt_seg_reset_encoding(finder.model);
  return dt_seg_encode_image(finder.model, rgb, width, height);
}

static double _now_ms(void)
{
  return g_get_monotonic_time() / 1000.0;
}

/* takes the photo's pixels */
static gboolean _look(objects_photo_t *photo)
{
  const double start = _now_ms();
  int width, height;
  uint8_t *rgb = _as_shown(photo, &width, &height);
  g_clear_pointer(&photo->pixels, g_free);
  finder.seen = *photo;
  gboolean good = _encode(rgb, width, height);
  if(!good && finder.models && dt_ai_env_get_provider(finder.models) != DT_AI_PROVIDER_CPU)
  {
    // what is faster does not work with every model on every machine
    dt_seg_free(finder.model);
    finder.model = NULL;
    dt_ai_env_set_provider(finder.models, DT_AI_PROVIDER_CPU);
    good = _encode(rgb, width, height);
  }
  g_free(rgb);
  if(good) dt_seg_warmup_decoder(finder.model);
  if(finder.tells_times) fprintf(stderr, "%.0f objects: looked at %d x %d in %.1f ms\n", _now_ms(), width, height, _now_ms() - start);
  return good;
}

/* What the clicks select, into name; it is empty if that is nothing. */
static void _find(const float *numbers, const int count, char name[TT_NAME])
{
  const objects_photo_t *p = &finder.seen;
  const double start = _now_ms();
  const gboolean swap = (p->turned & ORIENTATION_SWAP_XY) != 0;
  const int width = swap ? p->height : p->width;
  dt_seg_point_t *clicks = g_malloc(sizeof(dt_seg_point_t) * count);
  int points = 0, corner[2] = { -1, -1 };
  for(int k = 0; k < count; k++)
  {
    const float *n = numbers + CLICK * k;
    float x = (n[0] - p->place[0]) / (p->place[2] - p->place[0]) * p->width, y = (n[1] - p->place[1]) / (p->place[3] - p->place[1]) * p->height;
    // the edge of the photo is in it
    if(!(x > -0.02f * p->width && x < 1.02f * p->width && y > -0.02f * p->height && y < 1.02f * p->height)) continue;
    x = CLAMP(x, 0.5f, p->width - 0.5f);
    y = CLAMP(y, 0.5f, p->height - 0.5f);
    _turn(p->turned, p->width, p->height, &x, &y);
    const int label = CLAMP((int)n[2], TT_CLICK_OUT, TT_CLICK_CORNER);
    if(label == TT_CLICK_CORNER)
    {
      if(corner[1] >= 0) continue; // it can only do one box
      corner[corner[0] >= 0] = points;
    }
    clicks[points++] = (dt_seg_point_t){ x - 0.5f, y - 0.5f, label };
  }
  if(corner[1] >= 0)
  {
    dt_seg_point_t *a = &clicks[corner[0]], *b = &clicks[corner[1]];
    const dt_seg_point_t first = *a, second = *b;
    *a = (dt_seg_point_t){ fminf(first.x, second.x), fminf(first.y, second.y), 2 };
    *b = (dt_seg_point_t){ fmaxf(first.x, second.x), fmaxf(first.y, second.y), 3 };
  }
  else if(corner[0] >= 0) // half a box
    clicks[corner[0]] = clicks[--points];

  float *mask = points ? _select(finder.model, clicks, points) : NULL;
  g_free(clicks);
  if(mask)
  {
    // as the camera recorded it again
    uint8_t *pixels = g_malloc((size_t)p->width * p->height);
    DT_OMP_FOR()
    for(int y = 0; y < p->height; y++)
      for(int x = 0; x < p->width; x++)
      {
        float at_x = x + 0.5f, at_y = y + 0.5f;
        _turn(p->turned, p->width, p->height, &at_x, &at_y);
        pixels[(size_t)y * p->width + x] = 255.0f * CLAMP(mask[(size_t)at_y * width + (size_t)at_x], 0.0f, 1.0f) + 0.5f;
      }
    object_t *o = _pack(pixels, p->width, p->height, p->place);
    if(o) _keep_object(o, name);
    g_free(pixels);
  }
  g_free(mask);
  if(finder.tells_times) fprintf(stderr, "%.0f objects: %d clicks, %.1f ms\n", _now_ms(), count, _now_ms() - start);
}

static void *_run(void *unused)
{
  pthread_setname_np("timor objects");
  pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
  pthread_mutex_lock(&finder.lock);
  while(!finder.stop)
  {
    if(finder.asked)
    {
      objects_photo_t photo = finder.photo;
      const int32_t id = finder.asked_about;
      float *clicks = finder.clicks;
      const int count = finder.count;
      finder.photo.pixels = NULL;
      finder.clicks = NULL;
      finder.asked = FALSE;
      pthread_mutex_unlock(&finder.lock);

      char name[TT_NAME] = "";
      const gboolean good = !photo.pixels || _look(&photo);
      if(good && count) _find(clicks, count, name);
      if(finder.answer)
        finder.answer(finder.context, &(tt_object){ .photo = id, .name = name[0] ? name : NULL, .clicks = clicks, .count = CLICK * count,
                                                    .problem = good ? NULL : "the model for objects could not be used" });
      g_free(clicks);
      pthread_mutex_lock(&finder.lock);
      if(!good && !finder.photo.pixels) finder.knows = NO_IMGID;
      continue;
    }
    finder.busy = FALSE;
    pthread_cond_broadcast(&finder.idle);
    const struct timespec rest = { .tv_sec = REST_SECONDS };
    if(!finder.model)
      pthread_cond_wait(&finder.wake, &finder.lock);
    else if(pthread_cond_timedwait_relative_np(&finder.wake, &finder.lock, &rest) == ETIMEDOUT && !finder.asked)
    {
      finder.knows = NO_IMGID;
      _forget_model();
    }
    finder.busy = finder.asked;
  }
  _forget_model();
  finder.busy = FALSE;
  pthread_cond_broadcast(&finder.idle);
  pthread_mutex_unlock(&finder.lock);
  return NULL;
}

/* called with the lock held */
static void _ask(const int32_t photo, const float *clicks, const int count)
{
  g_free(finder.clicks);
  finder.clicks = bridge_copy(clicks, sizeof(float) * CLICK * count);
  finder.count = count;
  finder.asked_about = photo;
  finder.asked = finder.busy = TRUE;
  if(!finder.runs) finder.runs = !dt_pthread_create(&finder.thread, _run, NULL);
  pthread_cond_signal(&finder.wake);
}

gboolean objects_find(const int32_t photo, const float *clicks, const int count)
{
  pthread_mutex_lock(&finder.lock);
  const gboolean known = finder.knows == photo;
  if(known) _ask(photo, clicks, count);
  pthread_mutex_unlock(&finder.lock);
  return known;
}

void objects_look(const objects_photo_t *photo, const float *clicks, const int count)
{
  pthread_mutex_lock(&finder.lock);
  g_free(finder.photo.pixels);
  finder.photo = *photo;
  finder.knows = photo->id;
  _ask(photo->id, clicks, count);
  pthread_mutex_unlock(&finder.lock);
}

void objects_begin(const char *folder, const tt_callbacks *callbacks, void *context)
{
  finder.folder = g_strdup(folder);
  finder.answer = callbacks->object;
  finder.context = context;
  finder.knows = NO_IMGID;
  finder.tells_times = getenv("TIMOR_TIMES") != NULL;
}

void objects_wait(void)
{
  pthread_mutex_lock(&finder.lock);
  while(finder.busy) pthread_cond_wait(&finder.idle, &finder.lock);
  pthread_mutex_unlock(&finder.lock);
}

void objects_end(void)
{
  pthread_mutex_lock(&finder.lock);
  finder.stop = TRUE;
  pthread_cond_signal(&finder.wake);
  const gboolean runs = finder.runs;
  pthread_mutex_unlock(&finder.lock);
  if(runs) pthread_join(finder.thread, NULL);
  finder.runs = FALSE;
  g_clear_pointer(&finder.photo.pixels, g_free);
  g_clear_pointer(&finder.clicks, g_free);
  g_clear_pointer(&finder.folder, g_free);
  pthread_mutex_lock(&found.lock);
  g_clear_pointer(&found.all, g_hash_table_destroy);
  pthread_mutex_unlock(&found.lock);
}

bool tt_can_find_objects(tt_engine *engine)
{
  char *file = finder.folder ? g_build_filename(finder.folder, MODEL, "encoder.onnx", NULL) : NULL;
  const gboolean there = file && g_file_test(file, G_FILE_TEST_IS_REGULAR);
  g_free(file);
  return there;
}

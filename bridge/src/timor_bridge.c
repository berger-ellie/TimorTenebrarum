/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

#include "timor_bridge.h"
#include "library.h"

#include "common/colorspaces.h"
#include "common/darktable.h"
#include "common/exif.h"
#include "common/image.h"
#include "common/image_cache.h"
#include "common/introspection.h"
#include "common/mipmap_cache.h"
#include "control/conf.h"
#include "control/control.h"
#include "develop/develop.h"
#include "develop/frame.h"
#include "develop/imageop.h"
#include "develop/pixelpipe_cache.h"
#include "develop/pixelpipe_hb.h"
#include "imageio/imageio_common.h"
#include "imageio/imageio_module.h"

#include <arm_neon.h>
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>

// a new value can arrive just after a render has begun and then waits for that
// one and its own: to stay under 100 ms, a step may take less than half of it
#define DEFAULT_BUDGET_MS 45.0
// after a pause the GPU needs about this long to reach its full speed again
#define WAKE_MS 250.0
// a drag may be shown at half or a third of the size; less was not faster
#define SMALLEST 3
#define POOL_SIZE 3
// how much of the memory darktable may use goes to finished steps: one part in
// this many. Its own value is 8, too little for the full size picture of a
// 46 megapixel file, which then has to be made again for every new zoom
#define CACHE_SHARE 4

/* ----------------------------------------------------------------- frames */

/* Frame memory is used again: fresh memory costs time to map every frame. */
typedef struct _pool_t
{
  pthread_mutex_t lock;
  int refs; // the engine and every frame out there
  struct { void *memory; size_t length; } spare[POOL_SIZE];
} _pool_t;

typedef struct _frame_t
{
  tt_frame frame; // first, so that both have the same address
  atomic_int refs;
  _pool_t *pool;
} _frame_t;

static _pool_t *_pool_new(void)
{
  _pool_t *pool = g_malloc0(sizeof(_pool_t));
  pthread_mutex_init(&pool->lock, NULL);
  pool->refs = 1;
  return pool;
}

static void _pool_unref(_pool_t *pool)
{
  pthread_mutex_lock(&pool->lock);
  const int left = --pool->refs;
  pthread_mutex_unlock(&pool->lock);
  if(left) return;
  for(int k = 0; k < POOL_SIZE; k++) free(pool->spare[k].memory);
  pthread_mutex_destroy(&pool->lock);
  g_free(pool);
}

static void *_pool_take(_pool_t *pool, const size_t length)
{
  void *memory = NULL;
  pthread_mutex_lock(&pool->lock);
  for(int k = 0; k < POOL_SIZE && !memory; k++)
    if(pool->spare[k].memory && pool->spare[k].length == length)
    {
      memory = pool->spare[k].memory;
      pool->spare[k].memory = NULL;
    }
  if(!memory) // another size now: what is left from the old one is no use
    for(int k = 0; k < POOL_SIZE; k++)
    {
      free(pool->spare[k].memory);
      pool->spare[k].memory = NULL;
    }
  pthread_mutex_unlock(&pool->lock);
  if(!memory && posix_memalign(&memory, sysconf(_SC_PAGESIZE), length)) memory = NULL;
  return memory;
}

static void _pool_give(_pool_t *pool, void *memory, const size_t length)
{
  pthread_mutex_lock(&pool->lock);
  for(int k = 0; k < POOL_SIZE && memory; k++)
    if(!pool->spare[k].memory)
    {
      pool->spare[k].memory = memory;
      pool->spare[k].length = length;
      memory = NULL;
    }
  pthread_mutex_unlock(&pool->lock);
  free(memory);
}

tt_frame *tt_frame_retain(tt_frame *frame)
{
  if(frame) atomic_fetch_add(&((_frame_t *)frame)->refs, 1);
  return frame;
}

void tt_frame_release(tt_frame *frame)
{
  _frame_t *f = (_frame_t *)frame;
  if(!f || atomic_fetch_sub(&f->refs, 1) != 1) return;
  _pool_give(f->pool, (void *)f->frame.pixels, f->frame.length);
  _pool_unref(f->pool);
  g_free(f);
}

/* darktable's float picture as half floats, clipped to what may be shown */
static tt_frame *_frame_new(_pool_t *pool, dt_frame_t *source, const float headroom)
{
  if(!source || dt_frame_format(source) != DT_FRAME_FLOAT) return NULL;
  const dt_frame_geometry_t *g = dt_frame_geometry(source);
  const size_t width = g->width, height = g->height, page = sysconf(_SC_PAGESIZE);
  // Metal reads rows that start on multiples of 256 bytes on every GPU
  const size_t stride = (width * 4 * sizeof(__fp16) + 255) / 256 * 256;
  const size_t length = (stride * height + page - 1) / page * page;
  uint8_t *out = _pool_take(pool, length);
  if(!out) return NULL;

  const float *in = dt_frame_pixels(source);
  const float32x4_t low = vdupq_n_f32(0.0f), high = vdupq_n_f32(headroom);
  DT_OMP_FOR()
  for(size_t y = 0; y < height; y++)
  {
    const float *src = in + 4 * width * y;
    __fp16 *dst = (__fp16 *)(out + stride * y);
    for(size_t x = 0; x < width; x++, src += 4, dst += 4)
    {
      const float32x4_t v = vminnmq_f32(vmaxnmq_f32(vld1q_f32(src), low), high);
      vst1_f16(dst, vcvt_f16_f32(vsetq_lane_f32(1.0f, v, 3)));
    }
  }

  _frame_t *f = g_malloc0(sizeof(_frame_t));
  atomic_init(&f->refs, 1);
  f->pool = pool;
  pthread_mutex_lock(&pool->lock);
  pool->refs++;
  pthread_mutex_unlock(&pool->lock);
  f->frame = (tt_frame){ .pixels = out, .length = length, .bytes_per_row = stride,
                         .width = width, .height = height,
                         .shown_width = width, .shown_height = height,
                         .headroom = headroom };
  return &f->frame;
}

void tt_frame_brightness(const tt_frame *frame, float *highest, double *share_above_white)
{
  float top = 0.0f;
  size_t above = 0;
  for(int y = 0; y < frame->height; y++)
  {
    const __fp16 *p = (const __fp16 *)((const uint8_t *)frame->pixels + frame->bytes_per_row * y);
    for(int x = 0; x < frame->width; x++, p += 4)
    {
      const float v = fmaxf(p[0], fmaxf(p[1], p[2]));
      top = fmaxf(top, v);
      above += v > 1.0f;
    }
  }
  if(highest) *highest = top;
  if(share_above_white) *share_above_white = above / ((double)frame->width * frame->height);
}

/* ----------------------------------------------------------------- engine */

#define ENABLED "" // the parameter name that stands for the module's switch

typedef struct _change_t
{
  char module[32], parameter[96];
  double value;
} _change_t;

struct tt_engine
{
  tt_callbacks callbacks;
  void *context;
  GPtrArray *arguments; // darktable keeps pointers into them
  double budget_ms;
  pthread_t thread;
  _pool_t *pool;
  library_t *library;

  pthread_mutex_t lock; // for everything down to the next comment
  pthread_cond_t wake, idle;
  gboolean stop, busy, over;
  char *open_path;
  GQueue *files; // what to save, in order: "e" or "s" and the path
  GArray *changes;
  uint64_t change; // the newest one asked for
  tt_view view;
  float headroom;
  gboolean outdated; // the view, the headroom or the photo changed
  gboolean dragging;
  gboolean dragged; // the waiting changes were made during a drag
  gboolean rendering, extra; // extra: nobody needs this render if there is news
  char focus[32];
  dt_develop_t *dev; // the open photo; its parameters are only written under the lock

  // only the engine's thread uses the rest
  dt_develop_t *own_dev; // the one darktable made for itself
  dt_imgid_t imgid;
  uint64_t applied;
  float shown_headroom;
  gboolean showing_reduced; // the last picture was a reduced one
  // for full size [1], half [2] and a third [3]:
  gboolean ready[SMALLEST + 1]; // what a step needs is in the cache
  double step_ms[SMALLEST + 1]; // what a step takes, 0 if not known
  double busy_since, busy_until; // the last stretch of rendering without a pause
  char kept[32];            // the module whose full size input is in the cache
  dt_colorspaces_color_profile_type_t output_type; // the photo's own
  int full_width, full_height;
};

static double _now_ms(void)
{
  return g_get_monotonic_time() / 1000.0;
}

static dt_iop_module_t *_module(dt_develop_t *dev, const char *name)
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
static void *_parameter(dt_iop_module_t *m, const char *name, dt_introspection_type_t *type)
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
  uint8_t *p = valid ? m->get_p(m->params, first->str) : NULL;
  const dt_introspection_field_t *f = p ? m->get_f(first->str) : NULL;
  g_string_free(first, TRUE);
  if(!f) return NULL;
  *type = f->header.type;
  return p + offset;
}

static gboolean _read(const void *p, const dt_introspection_type_t type, double *value)
{
  switch(type)
  {
    case DT_INTROSPECTION_TYPE_FLOAT:  *value = *(const float *)p; return TRUE;
    case DT_INTROSPECTION_TYPE_DOUBLE: *value = *(const double *)p; return TRUE;
    case DT_INTROSPECTION_TYPE_INT:
    case DT_INTROSPECTION_TYPE_BOOL:
    case DT_INTROSPECTION_TYPE_ENUM:   *value = *(const int *)p; return TRUE;
    case DT_INTROSPECTION_TYPE_UINT:   *value = *(const unsigned int *)p; return TRUE;
    default: return FALSE;
  }
}

static gboolean _write(void *p, const dt_introspection_type_t type, const double value)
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

/* What a slider in darktable's own darkroom does with a new value. It also
 * drops the pictures this change makes useless. darktable would keep them in
 * case the old value comes back, but during a drag that fills the memory with
 * old slider positions, until the pictures the next step needs are thrown out. */
static void _commit(dt_develop_t *dev, dt_iop_module_t *m)
{
  dt_dev_pixelpipe_cache_invalidate_later(dev->full.pipe, m->iop_order, "timor: ");
  dt_pthread_mutex_lock(&dev->history_mutex);
  dt_dev_add_history_item_ext(dev, m, m->enabled, FALSE);
  dt_pthread_mutex_unlock(&dev->history_mutex);
}

/* Highlights only go above white if the photo's output profile can hold them,
 * as darktable decides it. So the view uses an HDR profile on an HDR screen. */
static void _set_output_type(dt_develop_t *dev, const dt_colorspaces_color_profile_type_t type)
{
  dt_iop_module_t *m = _module(dev, "colorout");
  dt_introspection_type_t kind;
  int *p = _parameter(m, "type", &kind);
  if(!p || *p == (int)type) return;
  *p = type;
  _commit(dev, m);
}

static void _set_display(tt_engine *e, const float headroom)
{
  const dt_display_output_t output =
    { .image = { .type = DT_COLORSPACE_LIN_REC2020, .intent = DT_INTENT_RELATIVE_COLORIMETRIC,
                 .headroom = headroom },
      .device = { .type = DT_COLORSPACE_SRGB, .intent = DT_INTENT_RELATIVE_COLORIMETRIC,
                  .headroom = 1.0f },
      .format = DT_FRAME_FLOAT };
  dt_colorspaces_set_window_output(DT_COLORSPACE_DISPLAY, &output);
  e->shown_headroom = headroom;
}

/* write the waiting changes into the photo; called with the lock held */
static gboolean _apply(tt_engine *e)
{
  const gboolean any = e->changes->len > 0;
  for(guint i = 0; i < e->changes->len; i++)
  {
    const _change_t *c = &g_array_index(e->changes, _change_t, i);
    dt_iop_module_t *m = _module(e->dev, c->module);
    dt_introspection_type_t type;
    if(!strcmp(c->parameter, ENABLED))
      m->enabled = c->value != 0.0;
    else
    {
      _write(_parameter(m, c->parameter, &type), type, c->value);
      m->enabled = TRUE;
    }
    // one entry for all changes of a module
    const gboolean more = i + 1 < e->changes->len
      && !strcmp(g_array_index(e->changes, _change_t, i + 1).module, c->module);
    if(!more) _commit(e->dev, m);
  }
  g_array_set_size(e->changes, 0);
  e->applied = e->change;
  return any;
}

/* the photo's settings without what only the view uses, into the library */
static void _write_history(tt_engine *e)
{
  pthread_mutex_lock(&e->lock);
  if(_apply(e)) e->outdated = TRUE; // still to be shown
  const gboolean hdr = e->shown_headroom > 1.0f;
  if(hdr) _set_output_type(e->dev, e->output_type);
  pthread_mutex_unlock(&e->lock);
  dt_dev_write_history(e->dev);
  pthread_mutex_lock(&e->lock);
  if(hdr) _set_output_type(e->dev, DT_COLORSPACE_PQ_REC2020);
  pthread_mutex_unlock(&e->lock);
}

/* ask a running render to give up; called with the lock held */
static void _interrupt(tt_engine *e)
{
  if(!e->rendering || !e->dev) return;
  e->dev->gui_leaving = TRUE;
  dt_dev_pixelpipe_set_shutdown(e->dev->full.pipe, DT_DEV_PIXELPIPE_STOP_DATA);
}

static void _close_photo(tt_engine *e)
{
  if(!e->dev) return;
  _write_history(e);
  pthread_mutex_lock(&e->lock);
  dt_develop_t *dev = e->dev;
  e->dev = NULL;
  g_array_set_size(e->changes, 0);
  pthread_mutex_unlock(&e->lock);
  darktable.develop = e->own_dev;
  dt_dev_cleanup(dev);
  g_free(dev);
  dt_mipmap_cache_evict_at_size(e->imgid, DT_MIPMAP_FULL);
  e->imgid = NO_IMGID;
}

static const char *_load_photo(tt_engine *e, const char *path)
{
  const char *problem = NULL;
  const dt_imgid_t imgid = library_add(e->library, path, 0, NULL, &problem);
  if(problem) return problem;

  // load the raw data first: a develop without it cannot be used
  dt_mipmap_buffer_t raw;
  dt_mipmap_cache_get(&raw, imgid, DT_MIPMAP_FULL, DT_MIPMAP_BLOCKING, 'r');
  dt_mipmap_cache_release(&raw);
  library_store_again(e->library, imgid);
  if(!library_loaded(imgid)) return "the picture data could not be read";

  dt_develop_t *dev = g_malloc0(sizeof(dt_develop_t));
  dt_dev_init(dev, TRUE);
  dev->gui_attached = FALSE;
  dev->full.dev = dev;
  darktable.develop = dev;
  dt_dev_load_image(dev, imgid);
  // loading leaves the modules at their defaults: fill in the photo's settings
  dt_dev_pop_history_items_ext(dev, dev->history_end);
  dev->full.pipe->cache.mem_fraction = CACHE_SHARE;
  dt_introspection_type_t type;
  const int *output = _parameter(_module(dev, "colorout"), "type", &type);
  e->output_type = output ? *output : DT_COLORSPACE_SRGB;
  e->imgid = imgid;

  pthread_mutex_lock(&e->lock);
  e->dev = dev;
  e->outdated = TRUE;
  pthread_mutex_unlock(&e->lock);
  return NULL;
}

static void _open(tt_engine *e, const char *path)
{
  _close_photo(e);
  const char *error = _load_photo(e, path);
  tt_photo photo = { 0 };
  if(!error)
  {
    const dt_image_t *image = &e->dev->image_storage;
    photo = (tt_photo){ .width = image->p_width, .height = image->p_height,
                        .camera = image->camera_makermodel };
  }
  if(e->callbacks.opened) e->callbacks.opened(e->context, error ? NULL : &photo, error);
}

/* the same steps as darktable-cli with its default settings */
static const char *_export(tt_engine *e, const char *path)
{
  if(!e->dev) return "no photo is open";
  const char *ending = strrchr(path, '.');
  if(!ending) return "the file name has no ending";
  gchar *name = g_ascii_strdown(ending + 1, -1);
  const char *format_name = !strcmp(name, "jpg") ? "jpeg" : !strcmp(name, "tif") ? "tiff"
                          : !strcmp(name, "jxl") ? "jpegxl" : name;
  dt_imageio_module_format_t *format = dt_imageio_get_format_by_name(format_name);
  g_free(name);
  if(!format) return "this file format is not supported";
  dt_imageio_module_data_t *data = format->get_params(format);
  if(!data) return "the export settings could not be read";
  data->max_width = data->max_height = 0; // no limit
  data->style[0] = '\0';
  data->style_append = 1;

  _write_history(e);
  dt_export_metadata_t metadata = { .flags = dt_lib_export_metadata_get_conf_flags(),
                                    .list = NULL };
  const gboolean failed =
    dt_imageio_export(e->imgid, path, format, data, TRUE, FALSE, FALSE, 1.0, TRUE, FALSE,
                      DT_COLORSPACE_NONE, NULL, DT_INTENT_LAST, NULL, NULL, 1, 1, &metadata);
  format->free_params(format, data);
  if(!failed) dt_image_cache_set_export_timestamp(e->imgid);
  library_store_again(e->library, e->imgid);
  return failed ? "darktable could not write the file" : NULL;
}

static const char *_save_settings(tt_engine *e, const char *path)
{
  if(!e->dev) return "no photo is open";
  _write_history(e);
  return dt_exif_xmp_write(e->imgid, path, TRUE) ? "the settings could not be written" : NULL;
}

/* one picture, or NULL if it was interrupted or failed */
static tt_frame *_render(tt_engine *e, const tt_view *view, const char *focus,
                         const int part)
{
  dt_develop_t *dev = e->dev;
  dt_dev_viewport_t *port = &dev->full;
  const float scale = 1.0f / part;
  port->width = MAX(1, (int)(view->width * scale));
  port->height = MAX(1, (int)(view->height * scale));
  port->ppd = 1.0;
  port->border_size = 0;
  port->color_assessment = FALSE;
  port->closeup = 0;
  port->zoom = view->zoom <= 0.0f ? DT_ZOOM_FIT
             : view->zoom * scale == 1.0f ? DT_ZOOM_1 : DT_ZOOM_FREE;
  port->zoom_scale = view->zoom * scale;
  port->zoom_x = view->center_x * dev->image_storage.width;
  port->zoom_y = view->center_y * dev->image_storage.height;

  // with these two darktable keeps the input of the module that is being
  // changed in its cache, which is what makes the next step fast
  dev->history_last_module = _module(dev, focus);
  dev->gui_attached = TRUE;
  dt_dev_process_image_job(dev, port, port->pipe, -1, DT_DEVICE_NONE);
  dev->gui_attached = FALSE;
  if(port->pipe->status != DT_DEV_PIXELPIPE_VALID) return NULL;

  dt_frame_t *picture = dt_dev_pixelpipe_frame(port->pipe);
  tt_frame *frame = _frame_new(e->pool, picture, e->shown_headroom);
  dt_frame_unref(picture);
  return frame;
}

/* The engine uses its free time for the next drag. A step is fast if the input
 * of its module is in the cache, and it has to be known which size is fast
 * enough. So once the picture is on screen it renders the full size, and the
 * smaller ones until one is fast enough, to
 *   keep the input (_KEEP), unless a render already did,
 *   and time a step (_TIME), without changing anything.
 * The size after the last one is prepared too.
 * None of these is shown, and a new value interrupts them. */
typedef enum _reason_t { _NOTHING, _NEWS, _SETTLE, _KEEP, _TIME } _reason_t;

/* the size for a drag: the largest that is fast enough, as far as is known */
static int _drag_part(const tt_engine *e)
{
  int part = 1;
  while(part < SMALLEST && e->step_ms[part] > e->budget_ms) part++;
  // the first render at a new size is a slow one: not in the middle of a drag
  while(e->dragged && part > 2 && !e->ready[part]) part--;
  return part;
}

static void _forget_steps(tt_engine *e)
{
  e->kept[0] = '\0';
  memset(e->ready, 0, sizeof(e->ready));
  memset(e->step_ms, 0, sizeof(e->step_ms));
}

/* why there is something to render, and at which part of the size; called with
 * the lock held */
static _reason_t _next_render(const tt_engine *e, int *part)
{
  *part = 1;
  if(!e->dev || e->view.width <= 0 || e->view.height <= 0) return _NOTHING;
  if(e->changes->len || e->outdated)
  {
    if(e->dragged) *part = _drag_part(e);
    return _NEWS;
  }
  if(e->dragging) return _NOTHING;
  if(e->showing_reduced) return _SETTLE;
  if(!_module(e->dev, e->focus)) return _NOTHING;
  if(strcmp(e->kept, e->focus)) return _KEEP;
  *part = _drag_part(e);
  if(!e->ready[*part]) return _KEEP;
  if(e->step_ms[*part] == 0.0) return _TIME;
  // the next smaller size, in case steps get slower during the drag
  if(*part == SMALLEST || e->step_ms[*part] < 0.4 * e->budget_ms || e->ready[*part + 1]) return _NOTHING;
  ++*part;
  return _KEEP;
}

/* called with the lock held, which it gives up while it renders */
static void _render_next(tt_engine *e, const _reason_t reason, int part)
{
  char focus[32];
  const gboolean changed = _apply(e);
  const uint64_t change = e->applied;
  const tt_view view = e->view;
  const float headroom = e->headroom;
  const gboolean prepare = reason == _KEEP || reason == _TIME;

  g_strlcpy(focus, e->focus, sizeof(focus));
  if(headroom != e->shown_headroom) _set_display(e, headroom);
  _set_output_type(e->dev, headroom > 1.0f ? DT_COLORSPACE_PQ_REC2020 : e->output_type);
  if(e->outdated || strcmp(focus, e->kept))
  {
    _forget_steps(e); // not true any more
    part = 1;
  }
  if(e->outdated) e->full_width = e->full_height = 0;
  if(prepare) // do the work again from this module on, as a step would
    dt_dev_pixelpipe_cache_invalidate_later(e->dev->full.pipe,
                                            _module(e->dev, focus)->iop_order, "timor: ");
  e->outdated = e->dragged = FALSE;
  e->dev->gui_leaving = FALSE;
  e->rendering = TRUE;
  e->extra = reason != _NEWS;
  pthread_mutex_unlock(&e->lock);

  const double start = _now_ms();
  tt_frame *frame = _render(e, &view, focus, part);
  const double end = _now_ms(), ms = end - start;
  if(start - e->busy_until > WAKE_MS) e->busy_since = start;
  e->busy_until = end;

  if(frame)
  {
    frame->change = change;
    frame->render_ms = ms;
    frame->reduced = part > 1;
    // a render that found its input in the cache shows what a step costs
    if(e->ready[part] && (changed || reason == _TIME))
    {
      double *step = &e->step_ms[part];
      if(*step == 0.0)
        *step = ms;
      else if(start - e->busy_since > WAKE_MS) // one slow step does not count for much
        *step = 0.7 * *step + 0.3 * MIN(ms, 1.5 * *step);
    }
    e->ready[part] = TRUE;
    if(part > 1)
    {
      frame->shown_width = e->full_width ? e->full_width : frame->width * part;
      frame->shown_height = e->full_height ? e->full_height : frame->height * part;
    }
    else
    {
      g_strlcpy(e->kept, focus, sizeof(e->kept));
      e->full_width = frame->width;
      e->full_height = frame->height;
    }
    if(!prepare) e->showing_reduced = part > 1;
  }
  else if(!e->dev->gui_leaving) // it failed: trying the same again would not help
  {
    e->showing_reduced = FALSE;
    e->ready[part] = TRUE;
    if(e->step_ms[part] == 0.0) e->step_ms[part] = 1.0;
    g_strlcpy(e->kept, focus, sizeof(e->kept));
  }
  if(frame && !prepare && e->callbacks.frame)
    e->callbacks.frame(e->context, frame);
  else
    tt_frame_release(frame);

  pthread_mutex_lock(&e->lock);
  e->rendering = e->extra = FALSE;
}

static const char *_start_darktable(tt_engine *e)
{
  if(dt_init(e->arguments->len - 1, (char **)e->arguments->pdata, FALSE, TRUE, NULL))
    return "darktable's engine could not start";
  e->own_dev = darktable.develop;
  _set_display(e, 1.0f);
  return library_begin(e->library);
}

static void *_run(void *data)
{
  tt_engine *e = data;
  pthread_setname_np("timor engine");
  pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
  const char *error = _start_darktable(e);
  if(e->callbacks.started) e->callbacks.started(e->context, error);

  pthread_mutex_lock(&e->lock);
  while(!error && !e->stop)
  {
    int part;
    const _reason_t reason = _next_render(e, &part);
    e->busy = TRUE;
    if(e->open_path)
    {
      char *path = e->open_path;
      e->open_path = NULL;
      pthread_mutex_unlock(&e->lock);
      _open(e, path);
      g_free(path);
      pthread_mutex_lock(&e->lock);
    }
    else if(reason == _NEWS)
      _render_next(e, reason, part);
    else if(!g_queue_is_empty(e->files))
    {
      char *job = g_queue_pop_head(e->files);
      pthread_mutex_unlock(&e->lock);
      const char *problem = job[0] == 'e' ? _export(e, job + 1) : _save_settings(e, job + 1);
      if(e->callbacks.saved) e->callbacks.saved(e->context, job + 1, problem);
      g_free(job);
      pthread_mutex_lock(&e->lock);
    }
    else if(reason != _NOTHING)
      _render_next(e, reason, part);
    else
    {
      e->busy = FALSE;
      pthread_cond_broadcast(&e->idle);
      pthread_cond_wait(&e->wake, &e->lock);
    }
  }
  e->over = TRUE;
  pthread_cond_broadcast(&e->idle);
  pthread_mutex_unlock(&e->lock);

  if(!error)
  {
    _close_photo(e);
    library_end(e->library);
    dt_cleanup();
  }
  return NULL;
}

/* -------------------------------------------------------------- interface */

static gboolean _given(const char *s)
{
  return s && s[0];
}

static void _add(GPtrArray *a, const char *s)
{
  g_ptr_array_add(a, g_strdup(s));
}

static void _add_folder(GPtrArray *a, const char *option, const char *base, const char *rest)
{
  _add(a, option);
  g_ptr_array_add(a, rest ? g_build_filename(base, rest, NULL) : g_strdup(base));
}

tt_engine *tt_start(const tt_config *config, const tt_callbacks *callbacks, void *context)
{
  static atomic_flag used = ATOMIC_FLAG_INIT;
  if(!config || !_given(config->engine_dir) || !_given(config->config_dir)
     || !_given(config->cache_dir) || !_given(config->library))
    return NULL;
  if(atomic_flag_test_and_set(&used)) return NULL;

  tt_engine *e = g_malloc0(sizeof(tt_engine));
  if(callbacks) e->callbacks = *callbacks;
  e->context = context;
  e->budget_ms = config->drag_budget_ms > 0.0 ? config->drag_budget_ms : DEFAULT_BUDGET_MS;
  e->headroom = 1.0f;
  e->imgid = NO_IMGID;
  e->pool = _pool_new();
  e->library = library_new(&e->callbacks, context);
  e->changes = g_array_new(FALSE, FALSE, sizeof(_change_t));
  e->files = g_queue_new();
  pthread_mutex_init(&e->lock, NULL);
  pthread_cond_init(&e->wake, NULL);
  pthread_cond_init(&e->idle, NULL);
  e->busy = TRUE; // until it has started

  GPtrArray *a = e->arguments = g_ptr_array_new_with_free_func(g_free);
  _add(a, "timor");
  _add_folder(a, "--datadir", config->engine_dir, "share/darktable");
  _add_folder(a, "--moduledir", config->engine_dir, "lib/darktable");
  _add_folder(a, "--localedir", config->engine_dir, "share/locale");
  _add_folder(a, "--configdir", config->config_dir, NULL);
  _add_folder(a, "--cachedir", config->cache_dir, NULL);
  _add_folder(a, "--tmpdir", config->cache_dir, NULL);
  _add_folder(a, "--library", config->library, NULL);
  _add(a, "--conf");
  _add(a, "write_sidecar_files=never"); // nothing is written next to the photos
  _add(a, "--conf");
  _add(a, "ignore_sidecar_files=TRUE"); // or read there: needs our patch 0002
  _add(a, "--conf");
  // cameras' own pictures are fine if they are large enough, but at full size
  // only the engine will do; darktable would take a small one even then
  _add(a, "plugins/lighttable/thumbnail_raw_min_level=8K");
  if(config->cpu_only)
    _add(a, "--disable-opencl");
  else
  {
    _add(a, "--conf");
    _add(a, "opencl=TRUE");
  }
  for(const char *const *o = config->options; o && *o; o++) _add(a, *o);
  g_ptr_array_add(a, NULL);

  dt_pthread_create(&e->thread, _run, e);
  return e;
}

void tt_stop(tt_engine *e)
{
  if(!e) return;
  pthread_mutex_lock(&e->lock);
  e->stop = TRUE;
  _interrupt(e);
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
  pthread_join(e->thread, NULL);

  library_free(e->library);
  g_free(e->open_path);
  g_queue_free_full(e->files, g_free);
  g_array_free(e->changes, TRUE);
  g_ptr_array_free(e->arguments, TRUE);
  pthread_mutex_destroy(&e->lock);
  pthread_cond_destroy(&e->wake);
  pthread_cond_destroy(&e->idle);
  _pool_unref(e->pool);
  g_free(e);
}

void tt_open(tt_engine *e, const char *path)
{
  pthread_mutex_lock(&e->lock);
  g_free(e->open_path);
  e->open_path = g_strdup(path);
  _interrupt(e);
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

void tt_set_view(tt_engine *e, const tt_view *view)
{
  pthread_mutex_lock(&e->lock);
  if(memcmp(&e->view, view, sizeof(*view)))
  {
    e->view = *view;
    e->outdated = TRUE;
    if(e->extra) _interrupt(e);
    pthread_cond_signal(&e->wake);
  }
  pthread_mutex_unlock(&e->lock);
}

void tt_set_headroom(tt_engine *e, const float headroom)
{
  pthread_mutex_lock(&e->lock);
  const float wanted = fmaxf(1.0f, headroom);
  if(e->headroom != wanted)
  {
    e->headroom = wanted;
    e->outdated = TRUE;
    if(e->extra) _interrupt(e);
    pthread_cond_signal(&e->wake);
  }
  pthread_mutex_unlock(&e->lock);
}

static uint64_t _change(tt_engine *e, const char *module, const char *parameter, const double value)
{
  uint64_t number = 0;
  pthread_mutex_lock(&e->lock);
  dt_iop_module_t *m = e->open_path ? NULL : _module(e->dev, module);
  dt_introspection_type_t type;
  double old;
  const void *p = m && strcmp(parameter, ENABLED) ? _parameter(m, parameter, &type) : NULL;
  if(m && (!strcmp(parameter, ENABLED) || (p && _read(p, type, &old))))
  {
    _change_t new = { .value = value };
    g_strlcpy(new.module, module, sizeof(new.module));
    g_strlcpy(new.parameter, parameter, sizeof(new.parameter));
    gboolean replaced = FALSE;
    for(guint i = 0; i < e->changes->len && !replaced; i++)
    {
      _change_t *c = &g_array_index(e->changes, _change_t, i);
      replaced = !strcmp(c->module, new.module) && !strcmp(c->parameter, new.parameter);
      if(replaced) c->value = value;
    }
    if(!replaced) g_array_append_val(e->changes, new);
    number = ++e->change;
    g_strlcpy(e->focus, module, sizeof(e->focus));
    e->dragged |= e->dragging;
    if(e->extra) _interrupt(e);
    pthread_cond_signal(&e->wake);
  }
  pthread_mutex_unlock(&e->lock);
  return number;
}

uint64_t tt_set(tt_engine *e, const char *module, const char *parameter, const double value)
{
  return _given(parameter) ? _change(e, module, parameter, value) : 0;
}

uint64_t tt_set_enabled(tt_engine *e, const char *module, const bool enabled)
{
  return _change(e, module, ENABLED, enabled);
}

bool tt_get(tt_engine *e, const char *module, const char *parameter, double *value)
{
  pthread_mutex_lock(&e->lock);
  gboolean found = FALSE;
  for(guint i = 0; i < e->changes->len && !found; i++) // a value on its way counts
  {
    const _change_t *c = &g_array_index(e->changes, _change_t, i);
    found = !strcmp(c->module, module) && !strcmp(c->parameter, parameter);
    if(found) *value = c->value;
  }
  if(!found)
  {
    dt_introspection_type_t type;
    const void *p = _parameter(_module(e->dev, module), parameter, &type);
    found = p && _read(p, type, value);
  }
  pthread_mutex_unlock(&e->lock);
  return found;
}

void tt_focus(tt_engine *e, const char *module)
{
  pthread_mutex_lock(&e->lock);
  g_strlcpy(e->focus, module, sizeof(e->focus));
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

static void _set_dragging(tt_engine *e, const gboolean dragging)
{
  pthread_mutex_lock(&e->lock);
  e->dragging = dragging;
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

void tt_drag_began(tt_engine *e)
{
  _set_dragging(e, TRUE);
}

void tt_drag_ended(tt_engine *e)
{
  _set_dragging(e, FALSE);
}

static void _save(tt_engine *e, const char kind, const char *path)
{
  pthread_mutex_lock(&e->lock);
  g_queue_push_tail(e->files, g_strdup_printf("%c%s", kind, path));
  if(e->extra) _interrupt(e);
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

void tt_export(tt_engine *e, const char *path)
{
  _save(e, 'e', path);
}

void tt_save_settings(tt_engine *e, const char *path)
{
  _save(e, 's', path);
}

void tt_wait(tt_engine *e)
{
  pthread_mutex_lock(&e->lock);
  while(!e->over && (e->busy || e->open_path || !g_queue_is_empty(e->files)
                     || _next_render(e, &(int){ 0 }) != _NOTHING))
    pthread_cond_wait(&e->idle, &e->lock);
  pthread_mutex_unlock(&e->lock);
  library_wait(e->library);
}

library_t *library_of(tt_engine *e)
{
  return e->library;
}

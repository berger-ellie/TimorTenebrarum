/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

#include "timor_bridge.h"
#include "adjust.h"
#include "areas.h"
#include "curves.h"
#include "deliver.h"
#include "film.h"
#include "haze.h"
#include "live_scopes.h"
#include "lens.h"
#include "library.h"
#include "looks.h"
#include "lut.h"
#include "objects.h"
#include "places.h"
#include "spots.h"
#include "upright.h"

#include "common/colorspaces.h"
#include "common/darktable.h"
#include "common/exif.h"
#include "common/image.h"
#include "common/image_cache.h"
#include "common/introspection.h"
#include "common/mipmap_cache.h"
#include "common/opencl.h"
#include "control/conf.h"
#include "control/control.h"
#include "develop/develop.h"
#include "develop/frame.h"
#include "develop/imageop.h"
#include "develop/pixelpipe_cache.h"
#include "develop/pixelpipe_hb.h"
#include "develop/tiling.h"
#include "imageio/imageio_common.h"
#include "imageio/imageio_module.h"

#include <arm_neon.h>
#include <errno.h>
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>

// a new value can arrive just after a render has begun and then waits for that
// one and its own: to stay under 100 ms, a step may take a third of it
#define DEFAULT_BUDGET_MS 32.0
// after a pause the GPU needs about this long to reach its full speed again
#define WAKE_MS 250.0
// a drag may be shown at half or a third of the size; less was not faster
#define SMALLEST 3
// after a change that takes this many times as long as a step may, a drag begins at
// the smallest size
#define SLOW_PHOTO 4.0
// what a step takes at sizes that are not worth a try
#define TOO_SLOW 1e6
// and that much of what it has more pixels at a larger size
#define BY_PIXELS 0.85
// a step takes this much longer while the app draws what changes and counts scopes
#define IN_A_DRAG 1.25
// and this much longer if it was tried while one of the slow modules was still off
#define ONCE_ON 3.5
#define POOL_SIZE 3
// how much of the memory darktable may use goes to finished steps: one part in
// this many. Its own value is 8, too little for the full size picture of a
// 46 megapixel file, which then has to be made again for every new zoom
#define CACHE_SHARE 4
// between two pictures for the scopes in a drag, or twice what the last one took
#define SCOPES_MS 90.0
// if one takes longer than this, the scopes wait until the mouse has rested for a moment
#define SLOW_SCOPES_MS 25.0
#define REST_MS 120.0
// the longer side of the picture that the white balance is taken from
#define SMALL_SIZE 1200
#define CURVE_SIZE 640 // the picture that tells where on a curve each place is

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

/* Where darktable's own warning begins as it comes (src/iop/overexposed.c): one of the colors at
 * 99.99 %, or all of them 12.69 stops under white. It counts in sRGB's curve; this is
 * the light that they stand for. */
#define TOO_BRIGHT 0.9997725f
#define TOO_DARK 1.1713e-5f

/* darktable's float picture as half floats, clipped to what may be shown, with a note of what the
 * photo itself has lost.
 * row: how many pixels there are from one row of in to the next
 * most: the brightest that a color can get in the photo, or 0 if this is no picture of it */
static tt_frame *_frame_new(_pool_t *pool, const float *in, const size_t row, const size_t width, const size_t height,
                            const float headroom, const float most)
{
  const size_t page = sysconf(_SC_PAGESIZE);
  // Metal reads rows that start on multiples of 256 bytes on every GPU
  const size_t stride = (width * 4 * sizeof(__fp16) + 255) / 256 * 256;
  const size_t length = (stride * height + page - 1) / page * page;
  uint8_t *out = _pool_take(pool, length);
  if(!out) return NULL;

  const float32x4_t low = vdupq_n_f32(0.0f), high = vdupq_n_f32(headroom);
  // the photo's colors are sRGB, or in HDR those of the picture
  static const float srgb[3][4] = { { 1.660491f, -0.124550f, -0.018151f }, { -0.587641f, 1.132900f, -0.100579f },
                                    { -0.072850f, -0.008349f, 1.118730f } },
                     same[3][4] = { { 1.0f }, { 0.0f, 1.0f }, { 0.0f, 0.0f, 1.0f } };
  const float (*const to)[4] = headroom > 1.0f ? same : srgb;
  const float32x4_t red = vld1q_f32(to[0]), green = vld1q_f32(to[1]), blue = vld1q_f32(to[2]);
  const float bright = most > 0.0f ? TOO_BRIGHT * most : FLT_MAX, dark = most > 0.0f ? TOO_DARK : -FLT_MAX;
  DT_OMP_FOR()
  for(size_t y = 0; y < height; y++)
  {
    const float *src = in + 4 * row * y;
    __fp16 *dst = (__fp16 *)(out + stride * y);
    for(size_t x = 0; x < width; x++, src += 4, dst += 4)
    {
      const float32x4_t p = vld1q_f32(src), v = vminnmq_f32(vmaxnmq_f32(p, low), high);
      const float strongest = vmaxnmvq_f32(vfmaq_laneq_f32(vfmaq_laneq_f32(vmulq_laneq_f32(red, p, 0), green, p, 1), blue, p, 2));
      vst1_f16(dst, vcvt_f16_f32(vsetq_lane_f32(strongest >= bright ? 2.0f : strongest <= dark ? 0.0f : 1.0f, v, 3)));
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

void tt_frame_clipped(const tt_frame *frame, double *bright, double *dark)
{
  size_t high = 0, low = 0;
  for(int y = 0; y < frame->height; y++)
  {
    const __fp16 *p = (const __fp16 *)((const uint8_t *)frame->pixels + frame->bytes_per_row * y);
    for(int x = 0; x < frame->width; x++, p += 4)
    {
      high += p[3] > 1.5f;
      low += p[3] < 0.5f;
    }
  }
  const double all = (double)frame->width * frame->height;
  if(bright) *bright = high / all;
  if(dark) *dark = low / all;
}

/* ----------------------------------------------------------------- engine */

#define ENABLED "" // the parameter name that stands for the module's switch

typedef struct _change_t
{
  char module[32], parameter[96];
  double value;
} _change_t;

/* a look for many photos, or the way back */
typedef struct _pasting_t
{
  tt_pasting news;
  GArray *photos; // dt_imgid_t; NULL for the way back
  char *look;
  uint32_t panels;
  gboolean after; // the way back: to how they were after the step
} _pasting_t;

/* a small picture of the photo as it is somewhere on its way, 4 floats a pixel */
typedef struct picture_t { float *pixels; int width, height; } picture_t;

/* what a haze removal goes by, see _search_haze() */
typedef struct haze_t
{
  float whole[4];  // the color of the haze and how far one can see; NAN if not known
  uint64_t of;     // of the whole photo with these settings, or 0 if it is about right
  gboolean exact;  // and that at full size
  gboolean seen;   // the last picture has told it,
  gboolean local;  // but only shows a part of the photo
  float exposure;  // when it was found
} haze_t;

/* a part of the photo in its own pixels, and how large it is rendered, see _steady_roi_in() */
typedef struct held_t { double scale, left, top, right, bottom; } held_t;

struct tt_engine
{
  tt_callbacks callbacks;
  void *context;
  GPtrArray *arguments; // darktable keeps pointers into them
  char *luts; // the folder with the copies
  double budget_ms;
  pthread_t thread;
  _pool_t *pool, *overviews;
  library_t *library;

  pthread_mutex_t lock; // for everything down to the next comment
  pthread_cond_t wake, idle;
  gboolean stop, busy, over;
  char *open_path;
  dt_imgid_t open_id; // to open instead of a path
  gboolean close;
  GQueue *files; // what to save, in order: "e" or "s" and the path
  GQueue *pastings; // _pasting_t, in order
  dt_imgid_t *again; // photos to be stored again, see looks_correct_areas()
  int again_count;
  gboolean stop_pasting;
  int32_t steps; // how many there were
  GQueue *works; // of engine_between()
  GArray *changes;
  uint64_t change; // the newest one asked for
  tt_view view;
  float headroom;
  gboolean outdated; // the view, the headroom or the photo changed
  gboolean dragging;
  gboolean dragged; // the waiting changes were made during a drag
  gboolean rendering, extra; // extra: nobody needs this render if there is news
  char focus[64];
  dt_develop_t *dev; // the open photo; its parameters are only written under the lock
  adjust_t *adjust;  // it is as long there as dev
  dt_imgid_t imgid;  // its id
  tt_adjust wanted;  // the user's adjustments
  areas_list_t *areas; // and those for parts of the photo; never NULL while one is open
  gboolean adjusted; // they changed and are not in dev yet
  gboolean unstored; // they are not in the library yet
  gboolean original; // show the photo without them
  gboolean whole;    // and with what is around the crop
  gboolean find_white, find_upright;
  int scopes_kinds;
  gboolean scopes_due; // they are not from darktable's own picture for them yet
  float white_x, white_y;
  int shown_range; // the point color whose range is shown, or -1
  int shown_mask;      // the area whose mask is shown, or -1
  gboolean watch_masks; // the window shows a small picture of every area's
  gboolean mask_due;    // they have changed since the window heard of them
  gboolean mask_rough;  // the one it shows was made quickly for a drag
  double mask_at, mask_ms; // when the last one with a range was made, and how long it took
  uint32_t masks_due;   // one bit for each area
  uint32_t moving;      // the areas whose masks are being changed by a drag, too
  uint32_t curves;     // the ones the window shows, one bit each
  uint32_t curves_due; // the window does not know what they are now
  int curves_area;     // the area they belong to, or 0 for the photo
  dt_imgid_t curves_of; // the photo it has heard about
  gboolean find_color;
  float color_x, color_y;
  float *clicks; // for tt_find_object(), or NULL; three numbers for each
  int click_count;

  // only the engine's thread uses the rest
  tt_places places; // as the window knows them, or without a photo
  dt_develop_t *own_dev; // the one darktable made for itself
  gboolean zoomed; // the picture shown is a part
  gboolean unwritten; // settings from tt_set() are not in the library yet
  gboolean has_original; // dev is without the user's adjustments now
  gboolean uncropped;    // and without the crop
  tt_adjust shown;       // the adjustments that are in dev
  scopes_t *scopes;
  gboolean tells_times;  // of every render, for tests: TIMOR_TIMES in the environment
  double scopes_at, scopes_ms; // when darktable's picture for them was made
  double scopes_step_ms;       // and how long it takes in a drag of the control in focus, or 0
  tt_frame scopes_about;
  uint64_t geometry; // where in the photo each place of the picture is, see adjust_geometry()
  // while the photo is being straightened, see _steady_roi_in()
  gboolean steady, asked;  // this render is for that; the module has asked for its picture
  int part;                // of the size
  gboolean was_steady;     // the last one was
  held_t held[SMALLEST + 1]; // for each size
  picture_t plain; // the photo before white balance, or nothing
  float plain_dehaze; // how much haze was removed from it
  haze_t haze[TT_AREAS + 1]; // of the photo, and by the id of those of the areas
  // that is being looked for
  struct { haze_search_t *search; const dt_iop_module_t *module; int area; uint64_t of; gboolean exact; double ms; } hazy;
  uint64_t applied;
  float shown_headroom;
  gboolean showing_reduced; // the last picture was a reduced one
  // for full size [1], half [2] and a third [3]:
  gboolean ready[SMALLEST + 1]; // what a step needs is in the cache
  double step_ms[SMALLEST + 1]; // what a step takes, 0 if not known
  int usual_part;           // what the last drag needed, for this photo
  struct { int order, on; double ms[SMALLEST + 1]; } known[32]; // see _recall_steps()
  int steps_known;
  double busy_since, busy_until; // the last stretch of rendering without a pause
  char kept[64];            // the module whose full size input is in the cache
  dt_colorspaces_color_profile_type_t output_type; // the photo's own
  int full_width, full_height;
  int full_of[2];       // for a finished photo of this size
  gboolean whole_photo; // Single's picture is being made, see bridge_whole_photo()
};

static double _now_ms(void)
{
  return g_get_monotonic_time() / 1000.0;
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

/* Highlights only go above white if the photo's output profile can hold them,
 * as darktable decides it. So the view uses an HDR profile on an HDR screen. */
static void _set_output_type(tt_engine *e, const dt_colorspaces_color_profile_type_t type)
{
  dt_iop_module_t *m = bridge_module(e->dev, "colorout");
  dt_introspection_type_t kind;
  int *p = bridge_parameter(m, NULL, "type", &kind);
  if(!p || *p == (int)type) return;
  *p = type;
  adjust_commit(e->dev, m, adjust_basis(e->adjust));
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

/* The user's adjustments into darktable's modules, or only their frame. */
static gboolean _adjust(tt_engine *e, const gboolean original, const gboolean whole)
{
  adjust_view(e->adjust, e->wanted.values[TT_HDR] != 0.0f && e->headroom > 1.0f, e->shown_range, whole);
  tt_adjust values = original ? *adjust_start(e->adjust) : e->wanted;
  for(int c = TT_FRAME; c <= TT_CROP_Y; c++) values.values[c] = e->wanted.values[c];
  e->uncropped = whole;
  e->shown = values;
  return adjust_apply(e->adjust, &values, original ? NULL : e->areas);
}

/* write the waiting changes into the photo; called with the lock held */
static gboolean _apply(tt_engine *e, const gboolean original)
{
  gboolean any = e->changes->len > 0;
  if(any) e->unwritten = TRUE;
  for(guint i = 0; i < e->changes->len; i++)
  {
    const _change_t *c = &g_array_index(e->changes, _change_t, i);
    dt_iop_module_t *m = bridge_module(e->dev, c->module);
    dt_introspection_type_t type;
    if(!strcmp(c->parameter, ENABLED))
      m->enabled = c->value != 0.0;
    else
    {
      bridge_write(bridge_parameter(m, NULL, c->parameter, &type), type, c->value);
      m->enabled = TRUE;
    }
    // one entry for all changes of a module
    const gboolean more = i + 1 < e->changes->len
      && !strcmp(g_array_index(e->changes, _change_t, i + 1).module, c->module);
    if(!more) adjust_commit(e->dev, m, adjust_basis(e->adjust));
  }
  g_array_set_size(e->changes, 0);
  // the view's own part first, as what follows is made for it
  const gboolean hdr = e->wanted.values[TT_HDR] != 0.0f && e->headroom > 1.0f;
  const gboolean seen = adjust_view(e->adjust, hdr, e->shown_range, e->whole), sized = areas_coarse(adjust_areas(e->adjust), e->moving);
  const gboolean leaned = adjust_lean(e->adjust, e->steady);
  if(seen || sized || e->adjusted || original != e->has_original)
    any |= _adjust(e, original, e->whole);
  else if(leaned)
    _adjust(e, original, e->whole); // nobody can see that
  const uint64_t geometry = adjust_geometry(e->adjust);
  if(geometry != e->geometry)
  {
    // it is another picture now, with a size of its own
    e->geometry = geometry;
    e->full_width = e->full_height = 0;
    g_clear_pointer(&e->plain.pixels, g_free);
  }
  e->has_original = original;
  // seen from the original, they are still to come
  if(!original) e->adjusted = FALSE;
  e->applied = e->change;
  return any;
}

/* the photo's settings into the library, if there is anything new */
static void _write_history(tt_engine *e)
{
  pthread_mutex_lock(&e->lock);
  e->moving = 0;
  e->steady = FALSE;
  if(_apply(e, FALSE)) e->outdated = TRUE; // still to be shown
  const gboolean any = e->unstored || e->unwritten;
  const tt_adjust values = e->wanted;
  areas_list_t *areas = areas_copy(e->areas);
  e->unstored = FALSE;
  if(any && adjust_refine(e->adjust, TRUE)) memset(e->ready, 0, sizeof(e->ready));
  // while the crop is changed, the view is without it
  const gboolean whole = any && e->whole;
  if(whole) _adjust(e, FALSE, FALSE);
  pthread_mutex_unlock(&e->lock);
  gboolean edited = FALSE;
  const char *problem = any ? adjust_store(e->adjust, &values, areas, &edited) : NULL;
  areas_free(areas);
  if(!any) return;
  if(whole)
  {
    pthread_mutex_lock(&e->lock);
    _adjust(e, FALSE, TRUE);
    pthread_mutex_unlock(&e->lock);
  }
  e->unwritten = problem != NULL;
  dt_mipmap_cache_remove(e->imgid); // thumbnails that show it as it was
  if(e->callbacks.adjusted) e->callbacks.adjusted(e->context, e->imgid, edited, problem);
}

/* ask a running render to give up; called with the lock held */
static void _interrupt(tt_engine *e)
{
  if(!e->rendering || !e->dev) return;
  e->dev->gui_leaving = TRUE;
  dt_dev_pixelpipe_set_shutdown(e->dev->full.pipe, DT_DEV_PIXELPIPE_STOP_DATA);
}

static void _end_search(tt_engine *e);

static void _close_photo(tt_engine *e)
{
  if(!e->dev) return;
  _write_history(e);
  pthread_mutex_lock(&e->lock);
  dt_develop_t *dev = e->dev;
  adjust_t *adjust = e->adjust;
  const dt_imgid_t id = e->imgid;
  _end_search(e);
  e->dev = NULL;
  e->adjust = NULL;
  e->imgid = NO_IMGID;
  e->adjusted = e->unstored = e->original = e->whole = e->find_white = e->find_upright = e->find_color = e->scopes_due = FALSE;
  g_clear_pointer(&e->clicks, g_free);
  e->shown_range = e->shown_mask = -1;
  e->curves_area = 0;
  e->mask_due = e->mask_rough = FALSE;
  e->masks_due = e->moving = 0;
  g_clear_pointer(&e->areas, areas_free);
  e->places.photo = NO_IMGID;
  e->curves_of = NO_IMGID;
  g_array_set_size(e->changes, 0);
  pthread_mutex_unlock(&e->lock);
  darktable.develop = e->own_dev;
  if(e->scopes) scopes_clear(e->scopes);
  adjust_end(adjust);
  dt_dev_cleanup(dev);
  g_free(dev);
  g_free(e->plain.pixels);
  e->plain.pixels = NULL;
  e->unwritten = e->has_original = FALSE;
  library_set_open(e->library, NO_IMGID);
  dt_mipmap_cache_evict_at_size(id, DT_MIPMAP_FULL);
}

/* NULL if the picture data could not be read */
static dt_develop_t *_load_dev(tt_engine *e, const dt_imgid_t imgid)
{
  // load the raw data first: a develop without it cannot be used
  dt_mipmap_buffer_t raw;
  dt_mipmap_cache_get(&raw, imgid, DT_MIPMAP_FULL, DT_MIPMAP_BLOCKING, 'r');
  dt_mipmap_cache_release(&raw);
  library_store_again(e->library, imgid);
  if(!library_loaded(imgid)) return NULL;

  dt_develop_t *dev = g_malloc0(sizeof(dt_develop_t));
  dt_dev_init(dev, TRUE);
  dev->gui_attached = FALSE;
  dev->full.dev = dev;
  darktable.develop = dev;
  dt_dev_load_image(dev, imgid);
  if(getenv("TIMOR_CLIPPING")) // for a test: darktable's own warning in the view, by the same rule as ours
  {
    dev->overexposed.enabled = TRUE;
    dev->overexposed.mode = DT_CLIPPING_PREVIEW_ANYRGB;
    dev->overexposed.colorscheme = DT_DEV_OVEREXPOSED_REDBLUE;
  }
  return dev;
}

static tt_engine *the_engine; // there is only one

/* Straightening and perspective ask the steps before them for just the part of the photo that
 * they need, at the size it is shown. Both are a little different for every angle, so darktable
 * would read the raw file anew for each step of a drag. During a drag they get the same picture
 * all the time instead, a little larger than needed. Released, everything is as darktable does
 * it, and so is all that is saved or exported. */
#define HELD_AROUND 0.12 // of what is needed, on each side
#define HELD_LARGER 1.25 // than it is shown: enough for 9 degrees more
#define HELD_LARGEST 1.8 // it is still good enough if it is that much larger

static void _steady_roi_in(dt_iop_module_t *self, dt_dev_pixelpipe_iop_t *piece, const dt_iop_roi_t *const roi_out,
                           dt_iop_roi_t *roi_in)
{
  self->so->modify_roi_in(self, piece, roi_out, roi_in);
  tt_engine *e = the_engine;
  if(!e || !e->steady || !e->dev || piece->pipe != e->dev->full.pipe) return;
  const double scale = roi_in->scale, width = piece->buf_in.width, height = piece->buf_in.height;
  const double left = roi_in->x / scale, top = roi_in->y / scale;
  const double right = (roi_in->x + roi_in->width) / scale, bottom = (roi_in->y + roi_in->height) / scale;
  held_t *h = &e->held[e->part];
  if(e->asked) // for a tile: this part of the same picture
  {
    const int x = h->left * h->scale, y = h->top * h->scale;
    const int width_of_it = (int)floor(fmin(width, h->right) * h->scale), height_of_it = (int)floor(fmin(height, h->bottom) * h->scale);
    roi_in->scale = h->scale;
    roi_in->x = MAX(x, (int)floor(left * h->scale));
    roi_in->y = MAX(y, (int)floor(top * h->scale));
    roi_in->width = MIN(width_of_it, (int)ceil(right * h->scale)) - roi_in->x;
    roi_in->height = MIN(height_of_it, (int)ceil(bottom * h->scale)) - roi_in->y;
    return;
  }
  e->asked = TRUE;
  if(h->scale < scale || h->scale > HELD_LARGEST * scale || h->left > left || h->top > top || h->right < right || h->bottom < bottom)
  {
    const double x = HELD_AROUND * (right - left), y = HELD_AROUND * (bottom - top);
    h->scale = fmax(scale, fmin(1.0, HELD_LARGER * scale));
    h->left = fmax(0.0, left - x);
    h->top = fmax(0.0, top - y);
    // what cannot be there does not have to be
    h->right = right + x >= width ? INFINITY : right + x;
    h->bottom = bottom + y >= height ? INFINITY : bottom + y;
  }
  roi_in->scale = h->scale;
  roi_in->x = h->left * h->scale;
  roi_in->y = h->top * h->scale;
  roi_in->width = (int)floor(fmin(width, h->right) * h->scale) - roi_in->x;
  roi_in->height = (int)floor(fmin(height, h->bottom) * h->scale) - roi_in->y;
}

/* The film's view of what is around the part that is shown, see film_around(). Exports have the whole photo. */
static int _film_around(dt_iop_module_t *self, const dt_dev_pixelpipe_iop_t *piece, const float scale)
{
  dt_introspection_type_t type;
  const float *film = bridge_parameter(self, NULL, "film_format_mm", &type);
  const gboolean *mist = bridge_parameter(self, NULL, "diffusion_on", &type);
  if(!film || !mist || !the_engine || !the_engine->dev || piece->pipe != the_engine->dev->full.pipe) return -1;
  return film_around(*film, *mist, scale * MAX(piece->buf_in.width, piece->buf_in.height));
}

static void _film_roi_in(dt_iop_module_t *self, dt_dev_pixelpipe_iop_t *piece, const dt_iop_roi_t *const roi_out,
                         dt_iop_roi_t *roi_in)
{
  self->so->modify_roi_in(self, piece, roi_out, roi_in);
  const int around = _film_around(self, piece, roi_out->scale);
  if(around < 0) return;
  const int left = MAX(roi_in->x, roi_out->x - around), top = MAX(roi_in->y, roi_out->y - around);
  const int right = MIN(roi_in->x + roi_in->width, roi_out->x + roi_out->width + around);
  const int bottom = MIN(roi_in->y + roi_in->height, roi_out->y + roi_out->height + around);
  roi_in->x = left;
  roi_in->y = top;
  roi_in->width = right - left;
  roi_in->height = bottom - top;
}

static void _film_tiles(dt_iop_module_t *self, dt_dev_pixelpipe_iop_t *piece, const dt_iop_roi_t *roi_in,
                        const dt_iop_roi_t *roi_out, dt_develop_tiling_t *tiling)
{
  self->so->tiling_callback(self, piece, roi_in, roi_out, tiling);
  const int around = _film_around(self, piece, roi_in->scale);
  if(around >= 0) tiling->overlap = MIN(tiling->overlap, (unsigned)around);
}

/* A photo that is turned is mirrored about whole pixels of the size it is shown in, so where its places are
 * depends on that size. darktable goes by the size of the last time it turned the pixels, which is another
 * one if the turned picture was still in memory: areas and spots were up to 3 pixels beside their place then. */
static void _turn_as_shown(const dt_iop_module_t *self, dt_dev_pixelpipe_iop_t *piece)
{
  dt_dev_viewport_t *port = &self->dev->full;
  if(piece->pipe == port->pipe && port->pipe->processed_width > 0)
    piece->processed_roi_out.scale = dt_dev_get_zoom_scale(port, port->zoom, 1, FALSE);
}

static gboolean _turned(dt_iop_module_t *self, dt_dev_pixelpipe_iop_t *piece, float *const restrict points, const size_t count)
{
  _turn_as_shown(self, piece);
  return self->so->distort_transform(self, piece, points, count);
}

static gboolean _turned_back(dt_iop_module_t *self, dt_dev_pixelpipe_iop_t *piece, float *const restrict points, const size_t count)
{
  _turn_as_shown(self, piece);
  return self->so->distort_backtransform(self, piece, points, count);
}

#define NOT_READ "the picture data could not be read"
static const char *_load_photo(tt_engine *e, const char *path, dt_imgid_t imgid)
{
  const char *problem = NULL;
  if(path) imgid = library_add(e->library, path, 0, NULL, &problem);
  if(problem) return problem;

  library_rest(e->library);
  library_set_open(e->library, imgid);
  dt_develop_t *dev = _load_dev(e, imgid);
  if(!dev)
  {
    library_set_open(e->library, NO_IMGID);
    return NOT_READ;
  }
  // loading leaves the modules at their defaults: fill in what darktable chose for
  // the photo, and the user's adjustments
  adjust_t *adjust = adjust_begin(dev);
  const areas_list_t *areas = areas_stored(adjust_areas(adjust));
  adjust_apply(adjust, adjust_stored(adjust), areas);
  e->shown = *adjust_stored(adjust);
  e->uncropped = FALSE;
  e->geometry = adjust_geometry(adjust);
  dev->full.pipe->cache.mem_fraction = CACHE_SHARE;
  dt_iop_module_t *perspective = bridge_module(dev, "ashift");
  if(perspective) perspective->modify_roi_in = _steady_roi_in;
  dt_iop_module_t *turn = bridge_module(dev, "flip");
  if(turn)
  {
    turn->distort_transform = _turned;
    turn->distort_backtransform = _turned_back;
  }
  dt_iop_module_t *film = bridge_module(dev, "spektrafilm");
  if(film)
  {
    film->modify_roi_in = _film_roi_in;
    film->tiling_callback = _film_tiles;
  }
  e->steady = e->was_steady = FALSE;
  memset(e->held, 0, sizeof(e->held));
  for(int k = 0; k <= TT_AREAS; k++) e->haze[k] = (haze_t){ .whole = { 0.0f, 0.0f, 0.0f, NAN } };
  dt_introspection_type_t type;
  const int *output = bridge_parameter(bridge_module(dev, "colorout"), NULL, "type", &type);
  e->output_type = output ? *output : DT_COLORSPACE_SRGB;

  pthread_mutex_lock(&e->lock);
  e->dev = dev;
  e->adjust = adjust;
  e->imgid = imgid;
  e->usual_part = 1;
  e->wanted = *adjust_stored(adjust);
  e->areas = areas_copy(areas);
  e->outdated = TRUE;
  pthread_mutex_unlock(&e->lock);
  return NULL;
}

static void _open(tt_engine *e, const char *path, const dt_imgid_t id)
{
  _close_photo(e);
  const char *error = _load_photo(e, path, id);
  tt_photo photo = { 0 };
  char lens[TT_NAME];
  if(!error)
  {
    const dt_image_t *image = &e->dev->image_storage;
    photo = (tt_photo){ .id = e->imgid, .width = image->p_width, .height = image->p_height,
                        .camera = image->camera_makermodel,
                        .raw = dt_image_is_rawprepare_supported(image),
                        .monochrome = dt_image_is_monochrome(image),
                        .sheet = *adjust_sheet(e->adjust),
                        .lens = lens_find(bridge_module(e->dev, "lens"), lens), .lens_name = lens,
                        .focal_length = image->exif_focal_length, .aperture = image->exif_aperture,
                        .adjust = *adjust_stored(e->adjust), .start = *adjust_start(e->adjust),
                        .areas = e->areas->area, .area_count = e->areas->count, .retouch = e->areas->retouch };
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
  return failed ? "The file could not be written." : NULL;
}

static const char *_save_settings(tt_engine *e, const char *path)
{
  if(!e->dev) return "no photo is open";
  _write_history(e);
  return dt_exif_xmp_write(e->imgid, path, TRUE) ? "the settings could not be written" : NULL;
}

/* the module that is being changed. A copy may not be there yet: then the first one
 * that comes after its place, as that gets the same picture */
static dt_iop_module_t *_module_of(tt_engine *e, const char *focus)
{
  dt_iop_module_t *m = bridge_module(e->dev, focus);
  const int order = m ? 0 : adjust_place(e->adjust, focus);
  for(GList *l = order ? e->dev->iop : NULL; l && !m; l = g_list_next(l))
  {
    dt_iop_module_t *other = l->data;
    if(other->enabled && other->iop_order >= order) m = other;
  }
  return m;
}

/* The middle of the pixel at this place. darktable gets the place through the photo's
 * geometry and back, a little off, and cuts off what is behind the point: without this a
 * place right between two pixels could end up one pixel away from where the frame says it is. */
static float _middle_of_pixel(const float at, const int whole)
{
  return whole > 0 ? (floor((double)at * whole) + 0.5) / whole : at;
}

/* Where a place of the finished photo is in the file's picture. In a tilted photo the way
 * there and the way back do not quite fit together, by up to half a pixel, and darktable
 * will go back from here: so it is this way back that has to end at the place. */
static void _to_file(tt_engine *e, float place[2])
{
  dt_dev_pixelpipe_t *pipe = e->dev->full.pipe;
  float aim[2] = { place[0], place[1] };
  for(int k = 0; k < 3; k++)
  {
    float there[2] = { aim[0], aim[1] };
    dt_dev_distort_backtransform_plus(e->dev, pipe, 0, DT_DEV_TRANSFORM_DIR_ALL_GEOMETRY, there, 1);
    float back[2] = { there[0], there[1] };
    dt_dev_distort_transform_plus(e->dev, pipe, 0, DT_DEV_TRANSFORM_DIR_ALL_GEOMETRY, back, 1);
    const float off_x = back[0] - place[0], off_y = back[1] - place[1];
    if(k == 2 || (fabsf(off_x) < 0.05f && fabsf(off_y) < 0.05f))
    {
      place[0] = there[0];
      place[1] = there[1];
      return;
    }
    aim[0] -= off_x;
    aim[1] -= off_y;
  }
}

/* The brightest that a color can get in a picture from here, or 0 if it does not show the photo.
 * In HDR, Smooth and AgX end where the screen does, and a brighter screen moves both, so there it
 * is that. Filmic, a film and a LUT only know white. Without any of these the colors are those of
 * the file, and it is the brightest that one can have. */
static float _brightest(const tt_engine *e, const dt_dev_pixelpipe_t *pipe)
{
  if(e->shown_range >= 0) return 0.0f;
  const tt_adjust *a = &e->shown;
  if(e->shown_headroom <= 1.0f || a->values[TT_TONE] == TT_FILMIC || a->film[0]
     || (a->lut[0] && a->values[TT_LUT_STRENGTH] == 100.0f)) return 1.0f;
  return a->values[TT_TONE] == TT_AS_IN_FILE ? dt_ioppr_profile_headroom(DT_COLORSPACE_PQ_REC2020) : pipe->output_headroom;
}

/* one picture, or NULL if it was interrupted or failed */
static tt_frame *_render(tt_engine *e, const tt_view *view, const gboolean whole, const char *focus,
                         const int part)
{
  dt_develop_t *dev = e->dev;
  dt_dev_viewport_t *port = &dev->full;
  const float scale = 1.0f / part;
  const int most_width = MAX(1, (int)(view->width * scale)), most_height = MAX(1, (int)(view->height * scale));
  // some modules look at what is around each pixel, which the view's rim would not have
  const int around = view->zoom > 0.0f ? ceilf(adjust_around(e->adjust) * view->zoom * scale) : 0;
  port->width = most_width + 2 * around;
  port->height = most_height + 2 * around;
  port->ppd = 1.0;
  port->border_size = 0;
  port->color_assessment = FALSE;
  port->closeup = 0;
  port->zoom = view->zoom <= 0.0f ? DT_ZOOM_FIT
             : view->zoom * scale == 1.0f ? DT_ZOOM_1 : DT_ZOOM_FREE;
  port->zoom_scale = view->zoom * scale;
  // the last changes may have made it another picture, with another size
  if(view->zoom > 0.0f && port->pipe->changed != DT_DEV_PIPE_UNCHANGED && port->pipe->processed_width)
  {
    dev->gui_attached = dev->overexposed.enabled; // only in a test, and else its warning would stay off
    dt_dev_pixelpipe_change(port->pipe, dev);
    dev->gui_attached = FALSE;
  }
  // darktable wants the center as a place in the file's picture, which may be
  // turned another way
  const float middle_x = _middle_of_pixel(view->center_x, view->zoom * scale * port->pipe->processed_width),
              middle_y = _middle_of_pixel(view->center_y, view->zoom * scale * port->pipe->processed_height);
  float center[2] = { middle_x * port->pipe->processed_width,
                      middle_y * port->pipe->processed_height };
  if(view->zoom > 0.0f) _to_file(e, center);
  port->zoom_x = center[0];
  port->zoom_y = center[1];

  // with these two darktable keeps the input of the module that is being
  // changed in its cache, which is what makes the next step fast. A module that is
  // still off has none, but the next one that is on gets the same picture
  dt_iop_module_t *next = _module_of(e, focus);
  for(GList *l = next && !next->enabled ? dev->iop : NULL; l; l = g_list_next(l))
  {
    dt_iop_module_t *m = l->data;
    if(!m->enabled || m->iop_order < next->iop_order) continue;
    next = m;
    break;
  }
  dev->history_last_module = adjust_begins_at(e->adjust, next);
  dev->gui_attached = TRUE;
  const double start = _now_ms();
  dt_dev_process_image_job(dev, port, port->pipe, -1, DT_DEVICE_NONE);
  const double end = _now_ms();
  dev->gui_attached = FALSE;
  if(port->pipe->status != DT_DEV_PIXELPIPE_VALID) return NULL;

  dt_frame_t *picture = dt_dev_pixelpipe_frame(port->pipe);
  const gboolean good = picture && dt_frame_format(picture) == DT_FRAME_FLOAT;
  const dt_frame_geometry_t *g = good ? dt_frame_geometry(picture) : NULL;
  tt_frame *frame = NULL;
  if(good)
  {
    // as dt_dev_process_image_job() places it. the picture's own zoom_pos cannot be
    // turned back: turned photos round it by the scale of the picture before
    const float x = view->zoom > 0.0f ? middle_x : 0.5f, y = view->zoom > 0.0f ? middle_y : 0.5f;
    const int whole_width = g->scale * port->pipe->processed_width, whole_height = g->scale * port->pipe->processed_height;
    const int width = MIN(most_width, g->width), height = MIN(most_height, g->height);
#define FROM(whole, at, size) CLAMP((int)((whole) * (at) - (size) / 2), 0, MAX(0, (whole) - (int)(size)))
    const int left = FROM(whole_width, x, width), top = FROM(whole_height, y, height);
    const int skip = CLAMP(left - FROM(whole_width, x, g->width), 0, (int)g->width - width);
    const int skip_rows = CLAMP(top - FROM(whole_height, y, g->height), 0, (int)g->height - height);
    frame = _frame_new(e->pool, (const float *)dt_frame_pixels(picture) + 4 * ((size_t)skip_rows * g->width + skip),
                       g->width, width, height, e->shown_headroom, _brightest(e, port->pipe));
    if(!frame) return dt_frame_unref(picture), NULL;
    frame->modules_ms = end - start;
    frame->photo = e->imgid;
    frame->original = e->has_original;
    frame->uncropped = whole;
    frame->full_width = port->pipe->processed_width;
    frame->full_height = port->pipe->processed_height;
    frame->whole_width = whole_width;
    frame->whole_height = whole_height;
    frame->left = left;
    frame->top = top;
  }
  dt_frame_unref(picture);
  return frame;
}

/* the modules that decide what is kept of the photo */
static gboolean _is_frame(const dt_iop_module_t *m)
{
  return !strcmp(m->op, "ashift") || !strcmp(m->op, "flip") || !strcmp(m->op, "crop");
}

/* a mask that a module of this pipe has found, one float for each pixel */
static picture_t _mask_in(const dt_dev_pixelpipe_t *pipe, const dt_iop_module_t *m)
{
  for(GList *l = pipe->nodes; l; l = g_list_next(l))
  {
    const dt_dev_pixelpipe_iop_t *piece = l->data;
    const float *mask = piece->module == m ? g_hash_table_lookup(piece->raster_masks, GINT_TO_POINTER(BLEND_RASTER_ID)) : NULL;
    const int width = piece->processed_roi_out.width, height = piece->processed_roi_out.height;
    if(mask && width > 0 && height > 0) return (picture_t){ bridge_copy(mask, sizeof(float) * width * height), width, height };
  }
  return (picture_t){ NULL };
}

/* The photo as the module at this place in the order gets it, the longer side with this many
 * pixels. Exposure and the tone equalizer can be left out. With a module, it is only
 * wanted for that one to run: if it finds an area's mask, this is what is returned, and a
 * haze removal keeps what it finds for itself. With a place it is not turned, straightened or
 * cropped, and that gets which part of what the camera recorded it is, as masks count.
 * A rough one begins with the small raw picture that darktable's own preview has. */
static picture_t _picture_with(tt_engine *e, const int order, const gboolean lights, const int size, const dt_iop_module_t *only,
                               float place[4], const gboolean rough)
{
  const gboolean haze = only && dt_iop_module_is(only, "hazeremoval"), mask = only && !haze;
  picture_t picture = { NULL };
  // the render that was asked to give up for this one has done so
  pthread_mutex_lock(&e->lock);
  e->dev->gui_leaving = FALSE;
  pthread_mutex_unlock(&e->lock);
  dt_mipmap_buffer_t raw;
  dt_mipmap_cache_get(&raw, e->imgid, rough ? DT_MIPMAP_F : DT_MIPMAP_FULL, DT_MIPMAP_BLOCKING, 'r');
  dt_dev_pixelpipe_t pipe;
  // straightened and not cropped it can have more pixels than the file
  tt_outline o;
  tt_outline_of(adjust_sheet(e->adjust), &e->shown, &o);
  const size_t most = MAX((size_t)e->dev->image_storage.width * e->dev->image_storage.height, (size_t)o.whole_width * o.whole_height);
  const int rows = MIN((size_t)size, most / size + 1);
  if(raw.buf && dt_dev_pixelpipe_init_thumbnail(&pipe, size, rows))
  {
    dt_dev_pixelpipe_set_input(&pipe, e->dev, (float *)raw.buf, raw.width, raw.height, raw.iscale);
    dt_dev_pixelpipe_create_nodes(&pipe, e->dev);
    dt_dev_pixelpipe_synch_all(&pipe, e->dev);
    pipe.store_all_raster_masks = mask;
    for(GList *l = pipe.nodes; l; l = g_list_next(l))
    {
      dt_dev_pixelpipe_iop_t *piece = l->data;
      // haze is looked for in what is kept of the photo, as in an export
      if((piece->module->iop_order >= order && !(haze && _is_frame(piece->module)))
         || (!lights && (dt_iop_module_is(piece->module, "exposure") || dt_iop_module_is(piece->module, "toneequal")))
         // rawprepare cuts off what is not picture, and has to
         || (place && (piece->module->operation_tags() & IOP_TAG_DISTORT) && !dt_iop_module_is(piece->module, "rawprepare"))
         || (place && dt_iop_module_is(piece->module, "lens"))
         || (dt_iop_module_is(piece->module, "ashift") && adjust_is_level(e->adjust)))
        piece->enabled = FALSE;
      if(piece->module != only) continue;
      piece->enabled = TRUE;
      if(!mask) continue;
      dt_develop_blend_params_t *blend = piece->blendop_data;
      blend->opacity = 100.0f; // what is selected, not how much it counts
      blend->blur_radius = ADJUST_MASK_BLUR; // which the last picture for the view may have done without
    }
    dt_dev_pixelpipe_get_dimensions(&pipe, e->dev, pipe.iwidth, pipe.iheight,
                                    &pipe.processed_width, &pipe.processed_height);
    const float scale = fminf(1.0f, size / (float)MAX(pipe.processed_width, pipe.processed_height));
    if(place)
    {
      memcpy(place, (float[]){ 0.0f, 0.0f, pipe.processed_width, pipe.processed_height }, sizeof(float) * 4);
      dt_dev_distort_backtransform_plus(e->dev, &pipe, 0, DT_DEV_TRANSFORM_DIR_ALL, place, 2);
      for(int k = 0; k < 4; k++) place[k] /= MAX(pipe.iwidth, pipe.iheight);
    }
    const int width = scale * pipe.processed_width, height = scale * pipe.processed_height;
    if(!rough) bridge_large_picture(1); // it begins with all of the raw picture
    const gboolean done = width > 0 && height > 0
      && !dt_dev_pixelpipe_process(&pipe, e->dev, 0, 0, width, height, scale, DT_DEVICE_NONE) && pipe.backbuf;
    if(!rough) bridge_large_picture(-1);
    if(done && mask) picture = _mask_in(&pipe, only);
    else if(done && !only)
    {
      picture = (picture_t){ bridge_copy(pipe.backbuf, sizeof(float) * 4 * width * height), width, height };
      // it is as the last module has left it
      dt_dev_pixelpipe_iop_t *last = NULL;
      for(GList *l = pipe.nodes; l; l = g_list_next(l))
        if(((dt_dev_pixelpipe_iop_t *)l->data)->enabled) last = l->data;
      const int space = last ? last->module->output_colorspace(last->module, &pipe, last) : IOP_CS_RGB;
      if(space == IOP_CS_LAB)
      {
        int now = space;
        dt_ioppr_transform_image_colorspace(last->module, picture.pixels, picture.pixels, width, height, space, IOP_CS_RGB,
                                            &now, dt_ioppr_get_pipe_work_profile_info(&pipe));
      }
    }
    dt_dev_pixelpipe_cleanup(&pipe);
  }
  dt_mipmap_cache_release(&raw);
  return picture;
}

static picture_t _picture_before(tt_engine *e, const int order, const gboolean lights, const int size, const dt_iop_module_t *only)
{
  return _picture_with(e, order, lights, size, only, NULL, FALSE);
}

/* Haze removal looks for the haziest part of the photo, and from that decides about all of
 * it. In an export that is the whole photo at full size, but the view has a smaller picture of
 * it, where small bright points are gone, or only a part, which is why darktable's looks
 * different there. Here the module gets what was found in the whole photo (our patch 0004).
 * To find that takes up to a few seconds, so it is done in pieces when nothing else is going
 * on. Until then it goes by what is about the same: what it was before the last change, or
 * what it finds in the view if that has the whole photo. In a drag it stays as it is. */
#define HAZE_SIZE 2000

/* the photo's own haze removal, or that of the area with this id */
static dt_iop_module_t *_haze_module(const tt_engine *e, const int area)
{
  if(!e->dev) return NULL;
  return area ? areas_haze_of(adjust_areas(e->adjust), area) : bridge_module(e->dev, "hazeremoval");
}

/* that this module gets the photo with */
static float _exposure(const tt_engine *e, const dt_iop_module_t *before)
{
  dt_iop_module_t *m = bridge_module(e->dev, "exposure");
  dt_introspection_type_t type;
  const float *stops = m && m->enabled && m->iop_order < before->iop_order ? bridge_parameter(m, NULL, "exposure", &type) : NULL;
  return stops ? *stops : 0.0f;
}

/* a number for everything that decides what the haze looks like; never 0 */
static uint64_t _before_haze(const tt_engine *e, const dt_iop_module_t *haze)
{
  dt_hash_t hash = DT_INITHASH;
  for(GList *l = e->dev->iop; l; l = g_list_next(l))
  {
    const dt_iop_module_t *m = l->data;
    if(!m->enabled || (m->iop_order >= haze->iop_order && !_is_frame(m))) continue;
    if(adjust_is_level(e->adjust) && dt_iop_module_is(m, "ashift")) continue;
    hash = dt_hash(hash, m->op, strlen(m->op));
    hash = dt_hash(hash, m->params, m->params_size);
    if(dt_iop_module_is(m, "hazeremoval") && m->data) hash = dt_hash(hash, m->data, sizeof(e->haze[0].whole));
    dt_develop_blend_params_t blend = *m->blend_params;
    blend.blur_radius = 0.0f; // see adjust_refine()
    hash = dt_hash(hash, &blend, sizeof(blend));
    dt_masks_form_t *form = m->blend_params->mask_mode & DEVELOP_MASK_FLEXI
      ? dt_masks_get_from_id_ext(e->dev->forms, m->blend_params->mask_id) : NULL;
    if(form) hash = dt_masks_group_hash_ext(hash, form, e->dev->forms);
  }
  return MAX(hash, 1);
}

/* before a picture for the view */
static void _prepare_haze(tt_engine *e, const tt_view *view, const gboolean dragged)
{
  for(int k = 0; k <= TT_AREAS; k++)
  {
    haze_t *h = &e->haze[k];
    dt_iop_module_t *m = _haze_module(e, k);
    h->seen = FALSE;
    if(!m) continue;
    m->data = h->whole;
    if(!m->enabled || h->of == _before_haze(e, m)) continue;
    const float exposure = _exposure(e, m);
    if(h->local && !dragged)
    {
      h->whole[3] = NAN;
      h->local = FALSE;
    }
    if(!isnan(h->whole[3]))
      for(int c = 0; c < 3; c++) h->whole[c] *= exp2f(exposure - h->exposure);
    else if(view->zoom > 0.0f && !dragged)
      _picture_before(e, m->iop_order + 1, TRUE, SMALL_SIZE, m);
    else
    {
      h->seen = TRUE;
      h->local = view->zoom > 0.0f;
    }
    h->of = 0;
    h->exact = FALSE;
    h->exposure = exposure;
  }
}

/* The whole photo at a good size tells it, too, and has just been rendered. */
static void _keep_haze(tt_engine *e, const tt_frame *frame)
{
  const dt_image_t *image = &e->dev->image_storage;
  if(e->uncropped || MAX(frame->width, frame->height) < MIN(HAZE_SIZE, MAX(image->width, image->height))) return;
  for(int k = 0; k <= TT_AREAS; k++)
  {
    const dt_iop_module_t *m = _haze_module(e, k);
    haze_t *h = &e->haze[k];
    if(h->seen && m && !isnan(h->whole[3])) h->of = _before_haze(e, m);
  }
}

/* Whose haze has to be looked for, or -1, and whether at full size. Called with the lock held. */
static int _haze_waits(const tt_engine *e, gboolean *exact)
{
  // the whole photo is there to be cropped: what is kept of it is only known afterwards
  if(e->dragging || e->whole) return -1;
  for(int k = 0; k <= TT_AREAS; k++)
  {
    const dt_iop_module_t *m = _haze_module(e, k);
    if(!m) continue;
    const gboolean next = !k && !e->has_original && !strcmp(e->focus, m->op);
    // someone is adjusting the photo, and could want it: then it is there for the first drag
    const gboolean ahead = !k && !e->has_original && (e->focus[0] || e->scopes_kinds);
    if(!m->enabled && !next && !ahead) continue;
    const gboolean known = e->haze[k].of == _before_haze(e, m);
    if(known && (e->haze[k].exact || (!m->enabled && !next))) continue;
    *exact = m->enabled || (known && next);
    return k;
  }
  return -1;
}

static void _end_search(tt_engine *e)
{
  haze_end(e->hazy.search);
  memset(&e->hazy, 0, sizeof(e->hazy));
}

/* The next piece of it; what is new in between comes first. Called with the lock held. */
static void _search_haze(tt_engine *e)
{
  gboolean exact = FALSE;
  const int area = _haze_waits(e, &exact);
  dt_iop_module_t *m = _haze_module(e, area);
  haze_t *h = &e->haze[area];
  const uint64_t of = _before_haze(e, m);
  if(e->hazy.module != m || e->hazy.area != area || e->hazy.of != of || e->hazy.exact != exact) _end_search(e);
  // what was asked to give up for this has done so
  e->dev->gui_leaving = FALSE;
  e->rendering = e->extra = TRUE;
  pthread_mutex_unlock(&e->lock);
  const double start = _now_ms();
  gboolean fine = TRUE;
  if(e->hazy.search)
    fine = haze_step(e->hazy.search);
  else
  {
    const dt_iop_module_t *level = adjust_is_level(e->adjust) ? bridge_module(e->dev, "ashift") : NULL;
    e->hazy.search = haze_begin(e->dev, m, exact ? 0 : HAZE_SIZE, level);
    e->hazy.module = m;
    e->hazy.area = area;
    e->hazy.of = of;
    e->hazy.exact = exact;
    fine = e->hazy.search != NULL;
  }
  float found[4];
  const gboolean done = fine && haze_is_done(e->hazy.search), any = done && haze_found(e->hazy.search, found);
  const double ms = _now_ms() - start;
  e->hazy.ms += ms;
  if(e->tells_times)
    fprintf(stderr, "%.0f haze: %.1f ms, %s, %.0f %% done%s after %.0f ms\n", _now_ms(), ms, exact ? "exact" : "small",
            e->hazy.search ? 100.0 * haze_part_done(e->hazy.search) : 0.0, fine ? "" : ", interrupted", e->hazy.ms);
  pthread_mutex_lock(&e->lock);
  e->rendering = e->extra = FALSE;
  if(fine ? !done : e->dev->gui_leaving) return; // to be continued
  // if it failed, trying the same again would not help
  const gboolean changed = any && memcmp(h->whole, found, sizeof(found));
  if(any) memcpy(h->whole, found, sizeof(found));
  if(any) h->local = FALSE;
  h->of = of;
  h->exact = exact || !any;
  h->exposure = _exposure(e, m);
  _end_search(e);
  if(!m->enabled || !changed) return;
  // The pictures in the cache do not know about it. The next one is like that after a drag.
  dt_dev_pixelpipe_cache_invalidate_later(e->dev->full.pipe, m->iop_order, "timor: ");
  dt_dev_pixelpipe_cache_invalidate_later(e->dev->preview_pipe, m->iop_order, "timor: ");
  memset(e->ready, 0, sizeof(e->ready));
  e->kept[0] = '\0';
  e->showing_reduced = e->scopes_due = TRUE;
}

/* the colors around a place that goes from 0 to 1, added up */
static void _look(const picture_t *p, const float x, const float y, float sum[3])
{
  const int column = CLAMP((int)(x * p->width), 1, p->width - 2);
  const int row = CLAMP((int)(y * p->height), 1, p->height - 2);
  sum[0] = sum[1] = sum[2] = 0.0f;
  for(int i = row - 1; i <= row + 1; i++)
    for(int j = column - 1; j <= column + 1; j++)
      for(int c = 0; c < 3; c++) sum[c] += fmaxf(p->pixels[4 * (i * p->width + j) + c], 0.0f);
}

/* What is neutral before the white balance tells the color of the light. Exposure and the
 * tone equalizer do not change colors and are left out, so one picture is enough until
 * another amount of haze is removed. */
static void _find_white(tt_engine *e, const float at_x, const float at_y)
{
  float x = 0.0f, y = 0.0f, temperature = 0.0f, tint = 0.0f, sum[3];
  dt_iop_module_t *haze = _haze_module(e, 0);
  dt_introspection_type_t type;
  const float *strength = haze && haze->enabled ? bridge_parameter(haze, NULL, "strength", &type) : NULL;
  const float dehaze = strength ? *strength : 0.0f;
  if(e->plain.pixels && e->plain_dehaze != dehaze) g_clear_pointer(&e->plain.pixels, g_free);
  e->plain_dehaze = dehaze;
  if(!e->plain.pixels) e->plain = _picture_before(e, bridge_module(e->dev, "channelmixerrgb")->iop_order, FALSE, SMALL_SIZE, NULL);
  const picture_t *p = &e->plain;
  gboolean found = p->pixels != NULL;
  if(found && at_x < 0.0f)
    found = adjust_find_light(e->dev, p->pixels, p->width, p->height, &x, &y);
  else if(found)
  {
    _look(p, at_x, at_y, sum);
    found = adjust_light_of(e->dev, sum, &x, &y);
  }
  if(found) tt_xy_to_white(x, y, &temperature, &tint);
  if(e->callbacks.white) e->callbacks.white(e->context, e->imgid, found, temperature, tint);
}

/* The lines are looked for before anything is straightened, so it does not matter what is
 * set already. */
#define LINES_SIZE 1600

static void _find_upright(tt_engine *e)
{
  float straighten = 0.0f, vertical = 0.0f, horizontal = 0.0f;
  dt_iop_module_t *m = bridge_module(e->dev, "ashift");
  picture_t p = m ? _picture_before(e, m->iop_order, TRUE, LINES_SIZE, NULL) : (picture_t){ NULL };
  const gboolean found = p.pixels && upright_find(adjust_sheet(e->adjust), &e->shown, p.pixels, p.width, p.height, &straighten, &vertical, &horizontal);
  g_free(p.pixels);
  if(e->callbacks.upright) e->callbacks.upright(e->context, e->imgid, found, straighten, vertical, horizontal);
}

static void _find_color(tt_engine *e, const float x, const float y)
{
  picture_t p = _picture_before(e, adjust_order(e->adjust, TT_CURVES), TRUE, SMALL_SIZE, NULL);
  float hue = 0.0f, chroma = 0.0f, lightness = 0.0f, sum[3];
  gboolean found = p.pixels != NULL;
  if(found)
  {
    _look(&p, x, y, sum);
    for(int c = 0; c < 3; c++) sum[c] /= 9.0f;
    found = curves_find_color(e->dev, sum, &hue, &chroma, &lightness);
  }
  g_free(p.pixels);
  if(e->callbacks.color) e->callbacks.color(e->context, e->imgid, found, hue, chroma, lightness);
}

/* What was clicked on. The model gets the photo in the light of its white balance and exposure,
 * but as the camera recorded it, as masks are. */
static void _find_object(tt_engine *e, const float *clicks, const int count)
{
  if(objects_find(e->imgid, clicks, count)) return;
  objects_photo_t photo = { .id = e->imgid, .turned = dt_image_orientation(&e->dev->image_storage) };
  const picture_t p = _picture_with(e, bridge_module(e->dev, "channelmixerrgb")->iop_order + 1, TRUE, OBJECTS_SIZE, NULL, photo.place, FALSE);
  photo.pixels = p.pixels;
  photo.width = p.width;
  photo.height = p.height;
  if(p.pixels) objects_look(&photo, clicks, count);
  else if(e->callbacks.object)
    e->callbacks.object(e->context, &(tt_object){ .photo = e->imgid, .clicks = clicks, .count = 3 * count, .problem = "the photo could not be rendered" });
}

/* --------------------------------------------------------- masks of areas */

#define MASK_SIZE 1600       // the longer side of the picture for tt_show_mask()
#define MASK_SIZE_RANGE 1024 // and if darktable has to look at the photo for it
#define MASK_SIZE_SMALL 160  // for tt_watch_masks()
#define MASK_MS 90.0         // at least this between two with a range while it is dragged

/* After a picture for the view, whose pipe knows what is where. */
static void _tell_places(tt_engine *e)
{
  dt_dev_pixelpipe_t *pipe = e->dev->full.pipe;
  const float longest = MAX(pipe->iwidth, pipe->iheight);
  if(!e->callbacks.places || pipe->processed_width <= 0 || pipe->processed_height <= 0 || longest <= 0.0f) return;
  tt_places places = { .photo = e->imgid, .width = pipe->iwidth / longest, .height = pipe->iheight / longest };
  for(int row = 0; row < TT_PLACES; row++)
    for(int column = 0; column < TT_PLACES; column++)
    {
      float *at = places.at[row * TT_PLACES + column];
      at[0] = pipe->processed_width * column / (TT_PLACES - 1.0f);
      at[1] = pipe->processed_height * row / (TT_PLACES - 1.0f);
    }
  if(!dt_dev_distort_backtransform_plus(e->dev, pipe, 0, DT_DEV_TRANSFORM_DIR_ALL, &places.at[0][0], TT_PLACES * TT_PLACES)) return;
  for(int k = 0; k < TT_PLACES * TT_PLACES; k++)
    for(int c = 0; c < 2; c++) places.at[k][c] /= longest;
  if(!memcmp(&places, &e->places, sizeof(places))) return;
  e->places = places;
  e->masks_due = ~0u;
  e->mask_due = e->shown_mask > 0;
  e->callbacks.places(e->context, &places);
}

static const tt_area *_area(const areas_list_t *list, const int id)
{
  for(int k = 0; list && k < list->count; k++)
    if(list->area[k].id == id) return &list->area[k];
  return NULL;
}

/* An area's mask over the photo as shown, a byte for each pixel, for g_free(); or NULL.
 * rough as in _picture_with(), for ranges. */
static uint8_t *_mask_of(tt_engine *e, const tt_area *area, const int size, const gboolean rough, int *width, int *height)
{
  const areas_t *areas = adjust_areas(e->adjust);
  uint8_t *pixels = NULL;
  if(!areas_has_range(area))
  {
    const dt_dev_pixelpipe_t *pipe = e->dev->full.pipe;
    const float scale = (float)size / MAX(pipe->processed_width, pipe->processed_height);
    *width = MAX(1, scale * pipe->processed_width);
    *height = MAX(1, scale * pipe->processed_height);
    pixels = g_malloc((size_t)*width * *height);
    areas_picture(areas, area, &e->places, *width, *height, pixels);
    return pixels;
  }
  dt_iop_module_t *finder = areas_mask_of(areas, area->id);
  if(!finder) return NULL;
  picture_t found = _picture_with(e, finder->iop_order + 1, TRUE, size, finder, NULL, rough);
  *width = found.width;
  *height = found.height;
  if(found.pixels) pixels = g_malloc((size_t)*width * *height);
  // it comes with the area's opacity, which is no part of where the area is
  const float scale = area->opacity > 0.0f ? 100.0f / area->opacity : 0.0f;
  for(size_t k = 0; pixels && k < (size_t)*width * *height; k++)
    pixels[k] = CLAMP(found.pixels[k] * scale, 0.0f, 1.0f) * 255.0f + 0.5f;
  g_free(found.pixels);
  return pixels;
}

/* A mask with a range takes a render of the whole photo: 0.15 s, and with an X-Trans sensor 0.37 s, almost
 * all of it to make colors out of the sensor's pattern. In a drag it would never be done before the next
 * step, so there it begins with darktable's small raw picture, takes 0.04 s and cannot be interrupted. It
 * is a little different at hard edges, so the exact one follows after the drag.
 * Called with the lock held, which it gives up in between. */
static void _tell_mask(tt_engine *e, const int id, const gboolean small)
{
  const tt_area *area = _area(e->areas, id);
  if(!area) return;
  areas_list_t *copy = areas_from(area, 1);
  const uint64_t change = e->change;
  const gboolean range = areas_has_range(area);
  const gboolean rough = range && !small && e->dragging;
  const int size = small ? MASK_SIZE_SMALL : range ? MASK_SIZE_RANGE : MASK_SIZE;
  if(range)
  {
    e->rendering = TRUE;
    e->extra = !rough;
  }
  pthread_mutex_unlock(&e->lock);

  const double start = _now_ms();
  int width = 0, height = 0;
  uint8_t *pixels = _mask_of(e, &copy->area[0], size, rough, &width, &height);
  if(e->tells_times) fprintf(stderr, "%.0f mask: area %d, %d x %d%s, %.1f ms\n", _now_ms(), id, width, height, rough ? ", rough" : "", _now_ms() - start);
  if(pixels && e->callbacks.mask)
    e->callbacks.mask(e->context, &(tt_mask_picture){ .photo = e->imgid, .area = id, .change = change, .small = small,
                                                      .pixels = pixels, .width = width, .height = height });
  g_free(pixels);
  areas_free(copy);
  pthread_mutex_lock(&e->lock);
  if(!range) return;
  e->rendering = e->extra = FALSE;
  if(!small)
  {
    e->mask_rough = rough;
    e->mask_at = _now_ms();
    e->mask_ms = e->mask_at - start;
  }
  if(!pixels && e->dev->gui_leaving) // it was interrupted
  {
    if(small) e->masks_due |= 1u << id; else e->mask_due = TRUE;
  }
}

/* The mask with as many pixels as the picture it belongs to. Both show the same, but their sizes
 * are not rounded in the same way, and a rough picture can have less than was asked for. */
static uint8_t *_mask_for(uint8_t *mask, const int width, const int height, const picture_t *p)
{
  if(!mask || (width == p->width && height == p->height)) return mask;
  uint8_t *fitting = g_malloc((size_t)p->width * p->height);
  for(int y = 0; y < p->height; y++)
    for(int x = 0; x < p->width; x++)
      fitting[(size_t)y * p->width + x] = mask[(size_t)((y + 0.5) * height / p->height) * width + (int)((x + 0.5) * width / p->width)];
  g_free(mask);
  return fitting;
}

/* called with the lock held, which it gives up in between */
static void _tell_curve(tt_engine *e, const tt_curve curve)
{
  const tt_area *area = _area(e->areas, e->curves_area);
  areas_list_t *copy = areas_from(area, 1);
  const int preserve = roundf((area ? &area->adjust : &e->wanted)->values[TT_PRESERVE_COLOR]);
  const int order = area ? areas_order(adjust_areas(e->adjust), area, curve) : adjust_order(e->adjust, curve);
  pthread_mutex_unlock(&e->lock);

  // An X-Trans sensor's whole picture keeps the GPU busy for 0.3 seconds, and a drag that begins then
  // has to wait. The small one is enough unless little of it is left, which does not take long.
  tt_outline o;
  tt_outline_of(adjust_sheet(e->adjust), &e->shown, &o);
  const gboolean rough = e->dev->image_storage.buf_dsc.filters == 9u
                         && 2 * MAX(o.width, o.height) >= MAX(o.whole_width, o.whole_height);
  picture_t p = _picture_with(e, order, TRUE, CURVE_SIZE, NULL, NULL, rough);
  if(p.pixels)
  {
    // only what is in the area counts for its histogram
    int width = p.width, height = p.height;
    uint8_t *mask = copy->count && copy->area[0].mask_count && e->places.photo == e->imgid
      ? _mask_of(e, &copy->area[0], CURVE_SIZE, rough, &width, &height) : NULL;
    mask = _mask_for(mask, width, height, &p);
    const float top = curve > TT_CURVE_BLUE ? 1.0f : e->shown_headroom > 1.0f ? TT_CURVE_TOP : 1.0f;
    const float scale = curve <= TT_CURVE_BLUE ? adjust_scale(e->adjust) : 1.0f;
    float *places = g_malloc(sizeof(float) * p.width * p.height), histogram[TT_CURVE_STEPS];
    curves_find_places(e->dev, curve, preserve, p.pixels, (size_t)p.width * p.height, mask, scale, top, places, histogram);
    e->callbacks.curve(e->context, &(tt_curve_photo){ .photo = e->imgid, .area = copy->count ? copy->area[0].id : 0, .curve = curve,
                                                      .from = 0.0f, .to = top, .histogram = histogram, .places = places,
                                                      .width = p.width, .height = p.height });
    g_free(places);
    g_free(mask);
  }
  g_free(p.pixels);
  areas_free(copy);
  pthread_mutex_lock(&e->lock);
}

/* whether the window should hear about the mask it shows, and before the photo itself if
 * that is no work; called with the lock held, as the next one */
static gboolean _mask_waits(const tt_engine *e, const gboolean first)
{
  // after a drag the exact one is still to come, whatever ended it
  const gboolean due = e->mask_due || (e->mask_rough && !e->dragging);
  const tt_area *a = due && e->dev && e->places.photo == e->imgid ? _area(e->areas, e->shown_mask) : NULL;
  return a && a->mask_count && (!first || !areas_has_range(a));
}

/* whether one with a range gets its turn between two steps of a drag */
static gboolean _mask_is_late(const tt_engine *e)
{
  return e->dragging && _mask_waits(e, FALSE) && _now_ms() - e->mask_at > MAX(MASK_MS, 2.0 * e->mask_ms);
}

/* the next area whose small picture is out of date, or 0 */
static int _small_mask_waits(const tt_engine *e)
{
  if(!e->watch_masks || e->dragging || !e->dev || e->places.photo != e->imgid) return 0;
  for(int k = 0; k < e->areas->count; k++)
    if(e->areas->area[k].mask_count && e->masks_due & (1u << e->areas->area[k].id)) return e->areas->area[k].id;
  return 0;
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
  if(!e->dragged) return part;
  // the first render at a new size is a slow one: not in the middle of a drag
  // unless the size before it is too slow by far
  while(part > 2 && !e->ready[part] && e->step_ms[part - 1] < 1.25 * e->budget_ms) part--;
  // a drag is no time to try a size when a smaller one is known to do
  for(int smaller = part + 1; e->step_ms[part] == 0.0 && smaller <= SMALLEST; smaller++)
    if(e->ready[smaller] && e->step_ms[smaller] > 0.0 && e->step_ms[smaller] <= e->budget_ms) return smaller;
  return part;
}

static int _modules_on(const tt_engine *e)
{
  int on = 0;
  for(const GList *l = e->dev->iop; l; l = g_list_next(l)) on += ((const dt_iop_module_t *)l->data)->enabled;
  return on;
}

/* What is known about the steps of this module, or that can be told from others: one
 * that comes earlier takes at least as long as one that comes later, since all that
 * is behind it has to be done again. What was measured with much less work on the photo,
 * or much more, says nothing now. */
static void _recall_steps(tt_engine *e, const dt_iop_module_t *module)
{
  const int on = _modules_on(e);
  for(int part = 1; module && part <= SMALLEST; part++)
  {
    double least = 0.0, most = TOO_SLOW;
    for(int k = 0; k < e->steps_known; k++)
    {
      const double ms = abs(e->known[k].on - on) > 2 ? 0.0 : e->known[k].ms[part];
      if(ms > 0.0 && e->known[k].order >= module->iop_order) least = MAX(least, ms);
      if(ms > 0.0 && e->known[k].order <= module->iop_order) most = MIN(most, ms);
    }
    if(least > e->budget_ms) e->step_ms[part] = least;
    else if(most <= e->budget_ms) e->step_ms[part] = most;
  }
}

static void _remember_step(tt_engine *e, const dt_iop_module_t *module, const int part)
{
  if(!module) return;
  int k = 0;
  while(k < e->steps_known && e->known[k].order != module->iop_order) k++;
  if(k == G_N_ELEMENTS(e->known)) return;
  if(k == e->steps_known)
  {
    memset(&e->known[k], 0, sizeof(e->known[k]));
    e->known[k].order = module->iop_order;
    e->steps_known++;
  }
  const int on = _modules_on(e);
  if(abs(e->known[k].on - on) > 2) memset(e->known[k].ms, 0, sizeof(e->known[k].ms));
  e->known[k].on = on;
  e->known[k].ms[part] = e->step_ms[part];
}

/* a size that was only thought too slow is worth a try if the one below it has so
 * much time left */
static void _allow_larger(tt_engine *e)
{
  for(int part = SMALLEST; part > 1; part--)
  {
    const double ms = BY_PIXELS * part * part / ((part - 1) * (part - 1)) * e->step_ms[part];
    if(ms > 0.0 && ms < e->budget_ms && e->step_ms[part - 1] == TOO_SLOW) e->step_ms[part - 1] = 0.0;
  }
}

static void _forget_steps(tt_engine *e, const dt_iop_module_t *next)
{
  e->kept[0] = '\0';
  memset(e->ready, 0, sizeof(e->ready));
  memset(e->step_ms, 0, sizeof(e->step_ms));
  e->scopes_step_ms = 0.0;
  if(e->outdated) e->steps_known = 0;
  _recall_steps(e, next);
  // it takes long to find out by trying all sizes, and the mouse does not wait
  for(int part = 1; part < e->usual_part; part++)
    if(e->step_ms[part] == 0.0) e->step_ms[part] = TOO_SLOW;
  _allow_larger(e);
}

/* whether a picture of this size shows that masks are blurred */
static gboolean _is_fine(const tt_engine *e, const int part)
{
  const dt_dev_pixelpipe_t *pipe = e->dev->full.pipe;
  if(part == 1 || pipe->processed_width <= 0 || pipe->processed_height <= 0) return TRUE;
  const float scale = e->view.zoom > 0.0f ? e->view.zoom
    : MIN((float)e->view.width / pipe->processed_width, (float)e->view.height / pipe->processed_height);
  return ADJUST_MASK_BLUR * scale / part >= 1.0f;
}

/* why there is something to render, and at which part of the size; called with
 * the lock held */
static _reason_t _next_render(const tt_engine *e, int *part)
{
  *part = 1;
  if(!e->dev || e->view.width <= 0 || e->view.height <= 0) return _NOTHING;
  if(e->changes->len || e->outdated || (e->adjusted && !e->original) || e->original != e->has_original
     || (!e->original && areas_is_coarse(adjust_areas(e->adjust)) && !e->moving))
  {
    if(e->dragged) *part = _drag_part(e);
    return _NEWS;
  }
  if(e->dragging) return _NOTHING;
  if(e->showing_reduced) return _SETTLE;
  if(!e->focus[0]) return _NOTHING;
  if(strcmp(e->kept, e->focus)) return _KEEP;
  *part = _drag_part(e);
  if(!e->ready[*part]) return _KEEP;
  if(e->step_ms[*part] == 0.0) return _TIME;
  // the next smaller size, in case steps get slower during the drag
  if(*part == SMALLEST || e->step_ms[*part] < 0.4 * e->budget_ms || e->ready[*part + 1]
     || adjust_uses_masks(e->adjust)
     || (adjust_refines(e->adjust) && _is_fine(e, *part) != _is_fine(e, *part + 1))) return _NOTHING;
  ++*part;
  return _KEEP;
}

static gboolean _starts_slowly(const dt_iop_module_t *m)
{
  return m && !m->enabled && (!strcmp(m->op, "contrastntexture") || !strcmp(m->op, "hazeremoval") || !strcmp(m->op, "denoiseprofile"));
}

/* the part of a picture of the whole photo that is in the crop */
static void _keep_crop(const tt_engine *e, tt_frame *frame)
{
  tt_outline o;
  tt_outline_of(adjust_sheet(e->adjust), &e->shown, &o);
  const float across = (float)frame->width / o.whole_width, down = (float)frame->height / o.whole_height;
  const int left = CLAMP((int)roundf(o.left * across), 0, frame->width - 1), top = CLAMP((int)roundf(o.top * down), 0, frame->height - 1);
  frame->pixels = (const char *)frame->pixels + top * frame->bytes_per_row + left * 4 * sizeof(__fp16);
  frame->width = CLAMP((int)roundf(o.width * across), 1, frame->width - left);
  frame->height = CLAMP((int)roundf(o.height * down), 1, frame->height - top);
}

/* called with the lock held, which it gives up while it renders */
static void _render_next(tt_engine *e, const _reason_t reason, int part)
{
  char focus[64];
  const gboolean prepare = reason == _KEEP || reason == _TIME, dragged = e->dragged;
  const gboolean straightens = !strcmp(e->focus, "ashift"), steady = straightens && (prepare || dragged);
  e->steady = steady;
  e->asked = FALSE;
  const gboolean changed = _apply(e, e->original);
  const uint64_t change = e->applied;
  for(int k = 0; changed && k < e->areas->count; k++)
  {
    // a range is found in the photo as it is now
    const tt_area *a = &e->areas->area[k];
    if(!areas_has_range(a)) continue;
    e->masks_due |= 1u << a->id;
    e->mask_due |= a->id == e->shown_mask;
  }
  if(changed || e->curves_of != e->imgid) e->curves_due = e->curves;
  e->curves_of = e->imgid;
  const float headroom = e->wanted.values[TT_HDR] != 0.0f ? e->headroom : 1.0f;
  tt_view view = e->view;
  const gboolean whole = e->whole;
  if(whole) view.zoom = 0.0f; // it is there to be seen around the crop
  const int kinds = e->scopes_kinds;

  g_strlcpy(focus, e->focus, sizeof(focus));
  if(headroom != e->shown_headroom) _set_display(e, headroom);
  _set_output_type(e, headroom > 1.0f ? DT_COLORSPACE_PQ_REC2020 : e->output_type);
  if(e->outdated || strcmp(focus, e->kept))
  {
    _forget_steps(e, _module_of(e, focus)); // not true any more
    part = !e->outdated && (prepare || dragged) ? _drag_part(e) : 1;
  }
  // other sizes were kept with the other masks
  if(adjust_refine(e->adjust, _is_fine(e, part))) memset(e->ready, 0, sizeof(e->ready));
  if(e->outdated) e->full_width = e->full_height = 0;
  dt_iop_module_t *next = prepare ? _module_of(e, focus) : NULL;
  if(next) // do the work again from this module on, as a step would
    dt_dev_pixelpipe_cache_invalidate_later(e->dev->full.pipe, next->iop_order, "timor: ");
  // what was made during such a drag is only about right, and the cache does not know
  if(e->was_steady && !steady)
    dt_dev_pixelpipe_cache_invalidate_later(e->dev->full.pipe, bridge_module(e->dev, "ashift")->iop_order, "timor: ");
  e->was_steady = steady;
  e->part = part;
  e->outdated = e->dragged = FALSE;
  // the size of the finished photo is only known after its first picture
  if(view.zoom > 0.0f && !e->dev->full.pipe->processed_width)
  {
    view.zoom = 0.0f;
    e->outdated = TRUE;
  }
  e->dev->gui_leaving = FALSE;
  e->rendering = TRUE;
  e->extra = reason != _NEWS;
  pthread_mutex_unlock(&e->lock);

  const double start = _now_ms(), began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
  _prepare_haze(e, &view, dragged || prepare);
  const gboolean large = view.zoom > 0.0f && part == 1; // with what is needed around it
  if(large) bridge_large_picture(1);
  tt_frame *frame = _render(e, &view, whole, focus, part);
  if(large) bridge_large_picture(-1);
  const double end = _now_ms(), ms = end - start;
  if(start - e->busy_until > WAKE_MS) e->busy_since = start;
  e->busy_until = end;

  if(frame)
  {
    frame->change = change;
    frame->render_ms = ms;
    frame->began = began;
    if(e->tells_times)
      fprintf(stderr, "%.0f render: %s, 1/%d, %.1f ms, modules %.1f, %s\n", end,
              (const char *[]){ "", "change", "after a drag", "prepare", "try" }[reason], part, ms, frame->modules_ms, focus);
    frame->reduced = part > 1 || steady;
    // a render that found its input in the cache shows what a step costs
    double *step = &e->step_ms[part];
    const gboolean is_step = steady || !straightens;
    if(is_step && e->ready[part] && (changed || reason == _TIME))
    {
      if(*step == 0.0)
        *step = reason == _TIME ? (_starts_slowly(_module_of(e, focus)) ? ONCE_ON : IN_A_DRAG) * ms : ms;
      else if(start - e->busy_since > WAKE_MS) // one slow step does not count for much
        *step = 0.7 * *step + 0.3 * MIN(ms, 1.5 * *step);
      _remember_step(e, _module_of(e, focus), part);
    }
    if(adjust_uses_masks(e->adjust)) memset(e->ready, 0, sizeof(e->ready)); // the other sizes are gone
    if(is_step) e->ready[part] = TRUE;
    // a photo with a lot of work on it: the first drag of it should not have to find
    // out. If that was too careful, trying the size tells
    if(is_step && changed && part == 1 && ms > SLOW_PHOTO * e->budget_ms) e->usual_part = SMALLEST;
    else if(dragged) e->usual_part = part;
    // half the size has a fourth of the pixels: nor does it help if the full size takes that long
    if(e->step_ms[1] > SLOW_PHOTO * e->budget_ms && e->step_ms[1] < TOO_SLOW && e->step_ms[2] == 0.0) e->step_ms[2] = TOO_SLOW;
    _allow_larger(e);
    g_strlcpy(e->kept, focus, sizeof(e->kept));
    if(part > 1)
    {
      const gboolean is_new = e->full_of[0] != frame->full_width || e->full_of[1] != frame->full_height; // straightened, say
      if(view.zoom <= 0.0f ? !e->full_width || is_new : e->full_width && is_new)
      {
        // as large as darktable will make it
        const double fit = view.zoom > 0.0f ? view.zoom : fmin((double)view.width / frame->full_width, (double)view.height / frame->full_height);
        e->full_width = MIN(view.width, (int)(fit * frame->full_width + 1e-3));
        e->full_height = MIN(view.height, (int)(fit * frame->full_height + 1e-3));
      }
      frame->shown_width = e->full_width ? e->full_width : frame->width * part;
      frame->shown_height = e->full_height ? e->full_height : frame->height * part;
      const float larger = (float)frame->shown_width / frame->width;
      frame->left = roundf(frame->left * larger);
      frame->top = roundf(frame->top * larger);
      frame->whole_width = view.zoom > 0.0f ? roundf(frame->whole_width * larger) : frame->shown_width;
      frame->whole_height = view.zoom > 0.0f ? roundf(frame->whole_height * larger) : frame->shown_height;
    }
    else
    {
      e->full_width = frame->width;
      e->full_height = frame->height;
    }
    e->full_of[0] = frame->full_width;
    e->full_of[1] = frame->full_height;
    if(!prepare) e->showing_reduced = frame->reduced;
    if(part == 1 && !steady && view.zoom <= 0.0f) _keep_haze(e, frame);
  }
  else if(!e->dev->gui_leaving) // it failed: trying the same again would not help
  {
    e->showing_reduced = FALSE;
    e->ready[part] = TRUE;
    if(e->step_ms[part] == 0.0) e->step_ms[part] = 1.0;
    g_strlcpy(e->kept, focus, sizeof(e->kept));
  }
  if(frame && !prepare) _tell_places(e);
  // at once from this picture if it is the whole photo, exactly a little later
  // while a range is shown, the colors are not the photo's
  const gboolean has_scopes = frame && !prepare && e->scopes && e->shown_range < 0;
  if(has_scopes && kinds && view.zoom <= 0.0f)
  {
    tt_frame kept = *frame;
    if(whole) _keep_crop(e, &kept);
    scopes_show(e->scopes, &kept);
  }
  // darktable would count what is around the crop
  const gboolean scopes_due = has_scopes && !whole;
  if(frame && !prepare && e->callbacks.frame)
    e->callbacks.frame(e->context, frame);
  else
    tt_frame_release(frame);

  pthread_mutex_lock(&e->lock);
  if(scopes_due) e->scopes_due = TRUE;
  e->zoomed = view.zoom > 0.0f;
  e->rendering = e->extra = FALSE;
}

/* darktable hands over what its scopes would show */
static void _scopes_picture(struct dt_lib_module_t *module, const float *const pixels,
                            const int width, const int height,
                            const dt_iop_order_iccprofile_info_t *const from,
                            const dt_iop_order_iccprofile_info_t *const to)
{
  tt_engine *e = the_engine;
  scopes_show_pixels(e->scopes, pixels, width, height, from->type, &e->scopes_about);
  // the same picture tells the window what is next to the part it shows
  tt_frame *frame = e->zoomed && e->callbacks.frame ? _frame_new(e->overviews, pixels, width, width, height, e->shown_headroom,
                                                                     _brightest(e, e->dev->preview_pipe)) : NULL;
  if(!frame) return;
  frame->photo = e->scopes_about.photo;
  frame->change = e->scopes_about.change;
  frame->original = e->scopes_about.original;
  frame->overview = TRUE;
  frame->full_width = e->dev->full.pipe->processed_width;
  frame->full_height = e->dev->full.pipe->processed_height;
  frame->whole_width = width;
  frame->whole_height = height;
  e->callbacks.frame(e->context, frame);
}

/* Render the photo as darktable does for its scopes: the whole, about 1440 x 900.
 * Called with the lock held. */
static void _render_scopes(tt_engine *e)
{
  e->dev->gui_leaving = FALSE;
  e->rendering = TRUE;
  e->extra = !e->dragging;
  e->scopes_about.photo = e->imgid;
  e->scopes_about.original = e->has_original;
  e->scopes_about.headroom = e->shown_headroom;
  e->scopes_about.change = e->applied;
  pthread_mutex_unlock(&e->lock);
  // the job takes this small copy of the raw data only if it is there
  dt_mipmap_buffer_t small;
  dt_mipmap_cache_get(&small, e->imgid, DT_MIPMAP_F, DT_MIPMAP_BLOCKING, 'r');
  dt_mipmap_cache_release(&small);
  e->dev->gui_attached = TRUE;
  const double start = _now_ms();
  dt_dev_process_image_job(e->dev, NULL, e->dev->preview_pipe, -1, DT_DEVICE_NONE);
  e->dev->gui_attached = FALSE;
  pthread_mutex_lock(&e->lock);
  e->scopes_ms = _now_ms() - start;
  if(e->dragging || e->scopes_step_ms == 0.0) e->scopes_step_ms = e->scopes_ms;
  if(e->tells_times) fprintf(stderr, "%.0f scopes: %.1f ms\n", _now_ms(), e->scopes_ms);
  // a wish that came in between may have stopped it
  if(!e->dev->gui_leaving) e->scopes_due = FALSE;
  e->rendering = e->extra = FALSE;
  e->scopes_at = _now_ms();
}

/* ------------------------------------------------------ many photos at once */

/* these adjustments for the open photo, and into the library */
static void _set_open(tt_engine *e, const tt_adjust *values)
{
  pthread_mutex_lock(&e->lock);
  if(values->values[TT_HDR] != e->wanted.values[TT_HDR]) e->outdated = TRUE;
  e->wanted = *values;
  e->adjusted = e->unstored = TRUE;
  e->change++;
  pthread_mutex_unlock(&e->lock);
  _write_history(e);
}

/* a photo that is not the open one, to change its adjustments */
static dt_develop_t *_borrow(tt_engine *e, const dt_imgid_t id, adjust_t **adjust)
{
  dt_develop_t *dev = _load_dev(e, id);
  if(dev) *adjust = adjust_begin(dev);
  return dev;
}

static void _give_back(tt_engine *e, dt_develop_t *dev, adjust_t *adjust)
{
  const dt_imgid_t id = dev->image_storage.id;
  darktable.develop = e->dev ? e->dev : e->own_dev;
  adjust_end(adjust);
  dt_dev_cleanup(dev);
  g_free(dev);
  dt_mipmap_cache_evict_at_size(id, DT_MIPMAP_FULL);
}

/* The photo's adjustments and areas as they are, stored in the way that they are now; called without
 * the lock. If its file can't be read, the next start tries again. */
static void _store_again(tt_engine *e, const dt_imgid_t id)
{
  if(e->dev && id == e->imgid)
  {
    e->unwritten = TRUE;
    _write_history(e);
    if(!e->unwritten) looks_stored_again(id);
    return;
  }
  library_rest(e->library);
  adjust_t *adjust;
  dt_develop_t *dev = _borrow(e, id, &adjust);
  if(!dev) return;
  const tt_adjust values = *adjust_stored(adjust);
  areas_list_t *areas = areas_copy(areas_stored(adjust_areas(adjust)));
  gboolean edited = FALSE;
  adjust_apply(adjust, &values, areas);
  adjust_refine(adjust, TRUE);
  const char *problem = adjust_store(adjust, &values, areas, &edited);
  areas_free(areas);
  _give_back(e, dev, adjust);
  if(problem) return;
  looks_stored_again(id);
  dt_mipmap_cache_remove(id);
  if(e->callbacks.adjusted) e->callbacks.adjusted(e->context, id, edited, NULL);
}

static const char *_paste_into(tt_engine *e, const _pasting_t *p, const dt_imgid_t id, gboolean *changed)
{
  *changed = FALSE;
  const int step = p->news.step;
  if(e->dev && id == e->imgid)
  {
    _write_history(e); // what it was before must be in the library
    tt_adjust to;
    pthread_mutex_lock(&e->lock);
    const tt_adjust now = e->wanted;
    pthread_mutex_unlock(&e->lock);
    adjust_paste(e->adjust, &now, p->look, p->panels, &to);
    if(!memcmp(&to, &now, sizeof(to))) return NULL;
    if(!looks_keep(step, FALSE, id)) return "the library could not be read";
    _set_open(e, &to);
    if(e->unwritten) return "the library could not be written";
    looks_keep(step, TRUE, id);
    *changed = TRUE;
    return NULL;
  }

  adjust_t *adjust;
  dt_develop_t *dev = _borrow(e, id, &adjust);
  const char *problem = dev ? NULL : NOT_READ;
  if(dev)
  {
    const tt_adjust now = *adjust_stored(adjust);
    tt_adjust to;
    // an area belongs to its photo: it stays
    areas_list_t *areas = areas_copy(areas_stored(adjust_areas(adjust)));
    adjust_paste(adjust, &now, p->look, p->panels, &to);
    if(memcmp(&to, &now, sizeof(to)))
    {
      gboolean edited = FALSE;
      if(!looks_keep(step, FALSE, id)) problem = "the library could not be read";
      else
      {
        adjust_apply(adjust, &to, areas);
        adjust_refine(adjust, TRUE);
        problem = adjust_store(adjust, &to, areas, &edited);
      }
      if(!problem)
      {
        looks_keep(step, TRUE, id);
        *changed = TRUE;
        dt_mipmap_cache_remove(id);
        if(e->callbacks.adjusted) e->callbacks.adjusted(e->context, id, edited, NULL);
      }
    }
    areas_free(areas);
    _give_back(e, dev, adjust);
  }
  else dt_mipmap_cache_evict_at_size(id, DT_MIPMAP_FULL);
  return problem;
}

static void _tell_pasting(tt_engine *e, const tt_pasting *news)
{
  if(e->callbacks.pasting) e->callbacks.pasting(e->context, news);
}

/* The way back takes only a moment: the library still knows how all of them were. */
static void _restore_looks(tt_engine *e, _pasting_t *p)
{
  tt_pasting *news = &p->news;
  int count = 0;
  dt_imgid_t *photos = looks_photos(news->step, p->after, &count);
  // the open one gets its adjustments as if the user had made them
  char *look = e->dev ? looks_kept(news->step, p->after, e->imgid) : NULL;
  if(look) _write_history(e);
  if(!looks_restore(news->step, p->after, look ? e->imgid : NO_IMGID))
    news->problem = "the library could not be written";
  else
  {
    if(look)
    {
      tt_adjust values;
      adjust_from_look(e->adjust, look, &values);
      _set_open(e, &values);
    }
    for(int k = 0; k < count; k++)
    {
      if(look && photos[k] == e->imgid) continue;
      dt_mipmap_cache_remove(photos[k]);
      if(e->callbacks.adjusted) e->callbacks.adjusted(e->context, photos[k], looks_edited(photos[k]), NULL);
    }
    news->photos_changed = count;
  }
  news->done = news->total = count;
  news->photo = look ? e->imgid : 0;
  news->changed = look != NULL && !news->problem;
  news->open = news->changed ? &e->wanted : NULL;
  news->failed = news->problem != NULL ? count : 0;
  news->finished = true;
  _tell_pasting(e, news);
  g_free(look);
  g_free(photos);
}

static void _pasting_free(void *data)
{
  _pasting_t *p = data;
  if(p->photos) g_array_free(p->photos, TRUE);
  g_free(p->look);
  g_free(p);
}

/* the next photo; called without the lock */
static void _paste_next(tt_engine *e)
{
  pthread_mutex_lock(&e->lock);
  _pasting_t *p = g_queue_peek_head(e->pastings);
  const gboolean stop = e->stop_pasting && p->photos;
  e->stop_pasting = FALSE;
  pthread_mutex_unlock(&e->lock);
  tt_pasting *news = &p->news;
  if(!p->photos) _restore_looks(e, p);
  else if(stop || news->done >= news->total)
  {
    news->finished = true;
    news->photo = 0;
    news->changed = false;
    news->open = NULL;
    news->problem = NULL;
    _tell_pasting(e, news);
  }
  else
  {
    library_rest(e->library);
    gboolean changed;
    news->photo = g_array_index(p->photos, dt_imgid_t, news->done);
    news->problem = _paste_into(e, p, news->photo, &changed);
    news->changed = changed;
    news->open = changed && e->dev && news->photo == e->imgid ? &e->wanted : NULL;
    news->done++;
    news->photos_changed += changed;
    news->failed += news->problem != NULL;
    news->finished = news->done == news->total;
    _tell_pasting(e, news);
  }
  if(!news->finished) return;
  pthread_mutex_lock(&e->lock);
  g_queue_remove(e->pastings, p);
  pthread_mutex_unlock(&e->lock);
  _pasting_free(p);
}

/* darktable's own option not to wait for the GPU after every module: with many modules
 * most of a small picture's time is waiting. But then the buffers of all modules can be
 * there at once, and for a large picture that is more memory than there is. Exports
 * always wait, and what else is large says so here: 1 before it, -1 after it. */
void bridge_large_picture(const int more)
{
  static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
  static int count = 0;
  dt_opencl_t *cl = darktable.opencl;
  pthread_mutex_lock(&lock);
  count += more;
  for(int i = 0; cl && cl->inited && i < cl->num_devs; i++) cl->dev[i].asyncmode = count == 0;
  pthread_mutex_unlock(&lock);
}

/* Around Single's picture of all the photo's pixels. Of two pictures that need the GPU at the same
 * time darktable makes the later one on the CPU, all of it, which took 16 seconds instead of 4. So
 * this one waits until the GPU is free, and the search for the haze stops meanwhile: nobody sees it. */
void bridge_whole_photo(const gboolean begins)
{
  dt_opencl_t *cl = darktable.opencl;
  tt_engine *e = the_engine;
  pthread_mutex_lock(&e->lock);
  e->whole_photo = begins;
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
  if(!cl || !cl->inited) return;
  dt_pthread_mutex_lock(&cl->lock);
  cl->mandatory[3] = begins; // for thumbnails, which this is one of
  dt_pthread_mutex_unlock(&cl->lock);
}

static const char *_start_darktable(tt_engine *e)
{
  if(dt_init(e->arguments->len - 1, (char **)e->arguments->pdata, FALSE, TRUE, NULL))
    return "The part that develops photos could not start.";
  bridge_large_picture(0);
  e->own_dev = darktable.develop;
  the_engine = e;
  _set_display(e, 1.0f);
  if(e->callbacks.scopes)
  {
    e->scopes = scopes_begin(e->callbacks.scopes, e->context);
    // where darktable's window would sit
    darktable.lib = g_malloc0(sizeof(dt_lib_t));
    darktable.lib->proxy.histogram.process = _scopes_picture;
  }
  film_begin();
  // the same folder as the films', see film_folder()
  char *models = g_build_filename(g_get_user_data_dir(), "darktable", "models", NULL);
  objects_begin(models, &e->callbacks, e->context);
  g_free(models);
  areas_begin_masks();
  lens_begin();
  return library_begin(e->library);
}

/* whether another photo is on its way; called with the lock held */
static gboolean _leaving(const tt_engine *e)
{
  return e->open_path || dt_is_valid_imgid(e->open_id) || e->close;
}

static gboolean _curve_waits(const tt_engine *e)
{
  return e->curves_due && e->dev && !e->dragging && !e->original && e->callbacks.curve;
}

/* whether a drag at 100 % has changed what the scopes show; called with the lock held */
static gboolean _scopes_wait(const tt_engine *e)
{
  return e->scopes_due && e->scopes_kinds && e->dragging && e->zoomed;
}

/* not known in the first drag of a control: then rather a smooth drag */
static gboolean _scopes_are_fast(const tt_engine *e)
{
  return e->scopes_step_ms > 0.0 && e->scopes_step_ms <= SLOW_SCOPES_MS;
}

typedef struct _work_t { void (*work)(void *context); void *context; } _work_t;

/* called with the lock held */
static void _work(tt_engine *e)
{
  _work_t *next = g_queue_pop_head(e->works);
  pthread_mutex_unlock(&e->lock);
  next->work(next->context);
  g_free(next);
  pthread_mutex_lock(&e->lock);
}

static void *_run(void *data)
{
  tt_engine *e = data;
  pthread_setname_np("timor engine");
  pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
  const char *error = _start_darktable(e);
  int again_count = 0;
  dt_imgid_t *again = error ? NULL : looks_again(&again_count);
  pthread_mutex_lock(&e->lock);
  e->again = again;
  e->again_count = again_count;
  pthread_mutex_unlock(&e->lock);
  if(e->callbacks.started) e->callbacks.started(e->context, error);

  pthread_mutex_lock(&e->lock);
  while(!error && !e->stop)
  {
    int part;
    const _reason_t reason = _next_render(e, &part);
    e->busy = TRUE;
    if(_leaving(e))
    {
      char *path = e->open_path;
      const dt_imgid_t id = e->open_id;
      e->open_path = NULL;
      e->open_id = NO_IMGID;
      e->close = FALSE;
      pthread_mutex_unlock(&e->lock);
      if(path || dt_is_valid_imgid(id)) _open(e, path, id);
      else _close_photo(e);
      g_free(path);
      pthread_mutex_lock(&e->lock);
    }
    // zoomed in they cost a render of their own: a few times a second in a drag
    else if(_scopes_wait(e) && _scopes_are_fast(e) && _now_ms() - e->scopes_at > MAX(SCOPES_MS, 2.0 * e->scopes_ms))
      _render_scopes(e);
    // after a drag the sharp photo comes before the exact mask
    else if(_mask_waits(e, TRUE) || (reason != _NEWS && reason != _SETTLE && _mask_waits(e, FALSE)) || _mask_is_late(e))
    {
      e->mask_due = e->mask_rough = FALSE;
      _tell_mask(e, e->shown_mask, FALSE);
    }
    else if(reason == _NEWS)
      _render_next(e, reason, part);
    else if(e->unstored && !e->dragging)
    {
      pthread_mutex_unlock(&e->lock);
      _write_history(e);
      pthread_mutex_lock(&e->lock);
    }
    // after a drag the sharp photo comes before the exact scopes
    else if(e->scopes_due && e->scopes_kinds && !e->dragging && e->dev && reason != _SETTLE)
      _render_scopes(e);
    else if(e->find_color && e->dev)
    {
      const float x = e->color_x, y = e->color_y;
      e->find_color = FALSE;
      pthread_mutex_unlock(&e->lock);
      _find_color(e, x, y);
      pthread_mutex_lock(&e->lock);
    }
    else if(e->clicks && e->dev)
    {
      float *clicks = e->clicks;
      const int count = e->click_count;
      e->clicks = NULL;
      pthread_mutex_unlock(&e->lock);
      _find_object(e, clicks, count);
      g_free(clicks);
      pthread_mutex_lock(&e->lock);
    }
    else if(e->find_white && e->dev)
    {
      const float x = e->white_x, y = e->white_y;
      e->find_white = FALSE;
      pthread_mutex_unlock(&e->lock);
      _find_white(e, x, y);
      pthread_mutex_lock(&e->lock);
    }
    else if(e->find_upright && e->dev)
    {
      e->find_upright = FALSE;
      pthread_mutex_unlock(&e->lock);
      _find_upright(e);
      pthread_mutex_lock(&e->lock);
    }
    // the sharp picture after a drag and what the next drag needs come first
    else if(reason == _SETTLE || (reason == _KEEP && strcmp(e->kept, e->focus)))
      _render_next(e, reason, part);
    else if(_small_mask_waits(e))
    {
      const int area = _small_mask_waits(e);
      e->masks_due &= ~(1u << area);
      _tell_mask(e, area, TRUE);
    }
    else if(_curve_waits(e))
    {
      const tt_curve curve = __builtin_ctz(e->curves_due);
      e->curves_due &= ~(1u << curve);
      _tell_curve(e, curve);
    }
    else if(!g_queue_is_empty(e->pastings) && !e->dragging)
    {
      pthread_mutex_unlock(&e->lock);
      _paste_next(e);
      pthread_mutex_lock(&e->lock);
    }
    else if(e->again_count && !e->dragging)
    {
      const dt_imgid_t id = e->again[--e->again_count];
      pthread_mutex_unlock(&e->lock);
      _store_again(e, id);
      pthread_mutex_lock(&e->lock);
    }
    else if(!g_queue_is_empty(e->files))
    {
      char *job = g_queue_pop_head(e->files);
      pthread_mutex_unlock(&e->lock);
      const char *problem = job[0] == 'e' ? _export(e, job + 1) : _save_settings(e, job + 1);
      if(e->callbacks.saved) e->callbacks.saved(e->context, job + 1, problem);
      g_free(job);
      pthread_mutex_lock(&e->lock);
    }
    else if(!g_queue_is_empty(e->works))
      _work(e);
    else if(reason != _NOTHING)
      _render_next(e, reason, part);
    else if(e->dev && _haze_waits(e, &(gboolean){ FALSE }) >= 0)
    {
      if(e->whole_photo) pthread_cond_wait(&e->wake, &e->lock);
      else _search_haze(e);
    }
    else if(_scopes_wait(e) && !_scopes_are_fast(e))
    {
      const double left = REST_MS - (_now_ms() - e->busy_until);
      const struct timespec time = { .tv_nsec = MAX(left, 0.0) * 1e6 };
      if(left <= 0.0 || pthread_cond_timedwait_relative_np(&e->wake, &e->lock, &time) == ETIMEDOUT) _render_scopes(e);
    }
    else
    {
      e->busy = FALSE;
      pthread_cond_broadcast(&e->idle);
      pthread_cond_wait(&e->wake, &e->lock);
    }
  }
  while(!error && !g_queue_is_empty(e->works)) _work(e);
  e->over = TRUE;
  pthread_cond_broadcast(&e->idle);
  pthread_mutex_unlock(&e->lock);

  if(!error)
  {
    _close_photo(e);
    objects_end();
    scopes_end(e->scopes);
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
  e->change = 1; // 0 says that a change was refused
  e->budget_ms = config->drag_budget_ms > 0.0 ? config->drag_budget_ms : DEFAULT_BUDGET_MS;
  e->headroom = 1.0f;
  e->shown_range = e->shown_mask = -1;
  e->curves_area = 0;
  e->imgid = NO_IMGID;
  e->pool = _pool_new();
  e->overviews = _pool_new();
  e->library = library_new(&e->callbacks, context);
  e->changes = g_array_new(FALSE, FALSE, sizeof(_change_t));
  e->files = g_queue_new();
  e->pastings = g_queue_new();
  e->works = g_queue_new();
  pthread_mutex_init(&e->lock, NULL);
  pthread_cond_init(&e->wake, NULL);
  pthread_cond_init(&e->idle, NULL);
  e->busy = TRUE; // until it has started

  // darktable would look for the films' data in the user's own folder
  char *data = g_build_filename(config->engine_dir, "share", "timor-data", NULL);
  film_folder(data);
  places_folder(data);
  g_free(data);

  deliver_profiles(config->config_dir);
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
  // with no sidecar files, darktable takes over who made a photo and whose it is only if told to
  static const char *const taken[] = { "creator", "publisher", "title", "description", "rights" };
  for(size_t k = 0; k < G_N_ELEMENTS(taken); k++)
  {
    _add(a, "--conf");
    g_ptr_array_add(a, g_strdup_printf("plugins/lighttable/metadata/%s_flag=4", taken[k])); // imported
  }
  _add(a, "--conf");
  // cameras' own pictures are fine if they are large enough, but at full size
  // only the engine will do; darktable would take a small one even then
  _add(a, "plugins/lighttable/thumbnail_raw_min_level=8K");
  _add(a, "--conf");
  _add(a, "plugins/ai/enabled=TRUE"); // for objects; it never downloads anything by itself
  _add(a, "--conf");
  _add(a, "plugins/ai/provider=CPU"); // on an M4, CoreML takes 5 to 15 s and 8 GB for a photo, this 1 s and 2 GB
  e->luts = g_build_filename(config->config_dir, "luts", NULL);
  _add(a, "--conf");
  g_ptr_array_add(a, g_strconcat("plugins/darkroom/lut3d/def_path=", e->luts, NULL));
  if(config->cpu_only)
    _add(a, "--disable-opencl");
  else
  {
    _add(a, "--conf");
    _add(a, "opencl=TRUE");
  }
  for(const char *const *o = config->options; o && *o; o++) _add(a, *o);
  const char *times = getenv("TIMOR_TIMES"); // "modules" for each of darktable's, too
  e->tells_times = times != NULL;
  if(times && !strcmp(times, "modules"))
  {
    _add(a, "-d");
    _add(a, "perf");
  }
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
  g_queue_free_full(e->pastings, _pasting_free);
  g_free(e->again);
  g_queue_free_full(e->works, g_free);
  g_free(e->clicks);
  g_array_free(e->changes, TRUE);
  g_ptr_array_free(e->arguments, TRUE);
  g_free(e->luts);
  film_end();
  lens_end();
  pthread_mutex_destroy(&e->lock);
  pthread_cond_destroy(&e->wake);
  pthread_cond_destroy(&e->idle);
  _pool_unref(e->pool);
  _pool_unref(e->overviews);
  g_free(e);
}

static void _leave(tt_engine *e, const char *path, const dt_imgid_t id)
{
  pthread_mutex_lock(&e->lock);
  g_free(e->open_path);
  e->open_path = g_strdup(path);
  e->open_id = id;
  e->close = !path && !dt_is_valid_imgid(id);
  _interrupt(e);
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

void tt_open(tt_engine *e, const char *path)
{
  _leave(e, path, NO_IMGID);
}

void tt_open_photo(tt_engine *e, const int32_t id)
{
  _leave(e, NULL, id);
}

void tt_close(tt_engine *e)
{
  _leave(e, NULL, NO_IMGID);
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

void tt_lenses(tt_engine *e, const int32_t photo, void (*each)(void *context, const tt_lens *lens), void *context)
{
  dt_image_t *stored = dt_image_cache_get(photo, 'r');
  if(!stored) return;
  dt_image_t image = *stored;
  dt_image_cache_read_release(stored);
  lens_each(&image, each, context);
}

const char *tt_add_lut(tt_engine *e, const char *path, char name[TT_NAME])
{
  return lut_add(e->luts, path, name);
}

const tt_stock *tt_film(tt_engine *e, const int number)
{
  return e ? film_at(number) : NULL;
}

const tt_stock *tt_film_paper(tt_engine *e, const char *film)
{
  const tt_stock *s = e ? film_find(film, FALSE) : NULL;
  return s && !s->slide ? film_paper(s) : NULL;
}

bool tt_has_lut(tt_engine *e, const char *name)
{
  return lut_exists(e->luts, name);
}

bool tt_lut(tt_engine *e, const int number, char name[TT_NAME])
{
  return lut_at(e->luts, number, name);
}

uint64_t tt_set_adjust(tt_engine *e, const int32_t photo, const tt_adjust *values)
{
  uint64_t number = 0;
  tt_adjust valid = *values, *adjust = &valid;
  adjust_valid(adjust);
  pthread_mutex_lock(&e->lock);
  if(e->dev && e->imgid == photo && !_leaving(e))
  {
    const int c = adjust_first_difference(adjust, &e->wanted);
    number = e->change;
    if(c >= 0)
    {
      if(adjust->values[TT_HDR] != e->wanted.values[TT_HDR]) e->outdated = TRUE;
      e->wanted = *adjust;
      e->adjusted = e->unstored = TRUE;
      number = ++e->change;
      adjust_module(e->adjust, adjust, c, e->focus);
      e->dragged |= e->dragging;
      library_rest(e->library);
      if(e->extra) _interrupt(e);
      pthread_cond_signal(&e->wake);
    }
  }
  pthread_mutex_unlock(&e->lock);
  return number;
}

void tt_focus_control(tt_engine *e, const int32_t part)
{
  pthread_mutex_lock(&e->lock);
  if(e->adjust && part >= 0 && part < TT_PARTS)
  {
    adjust_module(e->adjust, &e->wanted, part, e->focus);
    library_rest(e->library); // a drag may come
    pthread_cond_signal(&e->wake);
  }
  pthread_mutex_unlock(&e->lock);
}

/* called with the lock held; list becomes the engine's, and the one before the caller's */
static uint64_t _new_areas(tt_engine *e, areas_list_t **list)
{
  areas_list_t *before = e->areas;
  e->areas = *list;
  *list = before;
  e->adjusted = e->unstored = TRUE;
  e->dragged |= e->dragging;
  library_rest(e->library);
  if(e->extra) _interrupt(e);
  pthread_cond_signal(&e->wake);
  return ++e->change;
}

uint64_t tt_set_areas(tt_engine *e, const int32_t photo, const tt_area *areas, const int32_t count)
{
  uint64_t number = 0;
  areas_list_t *list = areas_from(areas, count);
  pthread_mutex_lock(&e->lock);
  if(e->dev && e->imgid == photo && !_leaving(e))
  {
    number = e->change;
    list->retouch = spots_copy(&e->areas->retouch);
    if(!areas_same(list, e->areas))
    {
      // the next change will probably be to the same thing as this one
      const areas_t *s = adjust_areas(e->adjust);
      for(int k = 0; k < list->count; k++)
      {
        const tt_area *new = &list->area[k], *old = _area(e->areas, new->id);
        const int part = old ? adjust_first_difference(&new->adjust, &old->adjust) : -1;
        if(old && part < 0 && areas_same_area(new, old)) continue;
        areas_module(s, new, part, e->focus);
        if(!old || !areas_same_masks(new, old))
        {
          e->masks_due |= 1u << new->id;
          if(e->dragging) e->moving |= 1u << new->id;
          e->mask_due |= new->id == e->shown_mask;
        }
      }
      number = _new_areas(e, &list);
    }
  }
  pthread_mutex_unlock(&e->lock);
  areas_free(list);
  return number;
}

uint64_t tt_set_retouch(tt_engine *e, const int32_t photo, const tt_retouch *retouch)
{
  uint64_t number = 0;
  areas_list_t *list = NULL;
  pthread_mutex_lock(&e->lock);
  if(e->dev && e->imgid == photo && !_leaving(e))
  {
    number = e->change;
    list = areas_from(e->areas->area, e->areas->count);
    list->retouch = spots_copy(retouch);
    if(!areas_same(list, e->areas))
    {
      g_strlcpy(e->focus, AREAS_RETOUCH, sizeof(e->focus));
      number = _new_areas(e, &list);
    }
  }
  pthread_mutex_unlock(&e->lock);
  areas_free(list);
  return number;
}

void tt_focus_area(tt_engine *e, const int32_t area, const int32_t part)
{
  pthread_mutex_lock(&e->lock);
  const tt_area *a = e->adjust && part < TT_PARTS ? _area(e->areas, area) : NULL;
  if(a)
  {
    areas_module(adjust_areas(e->adjust), a, part, e->focus);
    library_rest(e->library);
    pthread_cond_signal(&e->wake);
  }
  pthread_mutex_unlock(&e->lock);
}

void tt_show_mask(tt_engine *e, const int32_t area)
{
  pthread_mutex_lock(&e->lock);
  e->shown_mask = area;
  e->mask_due = area > 0;
  e->mask_rough = FALSE;
  if(e->extra) _interrupt(e);
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

void tt_watch_masks(tt_engine *e, const bool watch)
{
  pthread_mutex_lock(&e->lock);
  if(watch && !e->watch_masks) e->masks_due = ~0u;
  e->watch_masks = watch;
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

void tt_watch_area_curves(tt_engine *e, const int32_t area)
{
  pthread_mutex_lock(&e->lock);
  if(area != e->curves_area) e->curves_due = e->curves;
  e->curves_area = area;
  if(e->extra) _interrupt(e);
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

void tt_set_scopes(tt_engine *e, const int32_t kinds)
{
  pthread_mutex_lock(&e->lock);
  // there may be no picture for them yet, and who asks wants to hear something
  if(kinds && e->dev) e->outdated = TRUE;
  e->scopes_kinds = kinds;
  if(e->scopes) scopes_choose(e->scopes, kinds);
  if(e->extra) _interrupt(e);
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

void tt_show_original(tt_engine *e, const bool original)
{
  pthread_mutex_lock(&e->lock);
  e->original = original;
  if(e->extra) _interrupt(e);
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

void tt_show_whole(tt_engine *e, const bool whole)
{
  pthread_mutex_lock(&e->lock);
  if(e->dev && e->whole != whole)
  {
    e->whole = whole;
    e->outdated = TRUE;
    if(e->extra) _interrupt(e);
    pthread_cond_signal(&e->wake);
  }
  pthread_mutex_unlock(&e->lock);
}

void tt_find_upright(tt_engine *e)
{
  pthread_mutex_lock(&e->lock);
  e->find_upright = TRUE;
  if(e->extra) _interrupt(e);
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

void tt_find_white(tt_engine *e, const float x, const float y)
{
  pthread_mutex_lock(&e->lock);
  e->find_white = TRUE;
  e->white_x = x;
  e->white_y = y;
  if(e->extra) _interrupt(e);
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

void tt_watch_curves(tt_engine *e, const uint32_t curves)
{
  pthread_mutex_lock(&e->lock);
  const uint32_t valid = curves & ((1u << TT_CURVES) - 1);
  e->curves_due = (e->curves_due | ~e->curves) & valid;
  e->curves = valid;
  if(e->extra) _interrupt(e);
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

void tt_find_color(tt_engine *e, const float x, const float y)
{
  pthread_mutex_lock(&e->lock);
  e->find_color = TRUE;
  e->color_x = x;
  e->color_y = y;
  if(e->extra) _interrupt(e);
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

void tt_find_object(tt_engine *e, const float *clicks, const int32_t count)
{
  pthread_mutex_lock(&e->lock);
  g_free(e->clicks);
  e->click_count = MAX(count, 0) / 3;
  e->clicks = g_malloc(sizeof(float) * 3 * e->click_count + 1); // it is there even without any
  if(e->click_count) memcpy(e->clicks, clicks, sizeof(float) * 3 * e->click_count);
  if(e->extra) _interrupt(e);
  pthread_cond_signal(&e->wake);
  pthread_mutex_unlock(&e->lock);
}

void tt_show_range(tt_engine *e, const int32_t point)
{
  pthread_mutex_lock(&e->lock);
  const int wanted = point >= 0 && point < TT_POINTS ? point : -1;
  if(wanted != e->shown_range)
  {
    e->shown_range = wanted;
    e->adjusted = TRUE; // but it is nothing to store
    if(e->extra) _interrupt(e);
    pthread_cond_signal(&e->wake);
  }
  pthread_mutex_unlock(&e->lock);
}

static uint64_t _change(tt_engine *e, const char *module, const char *parameter, const double value)
{
  uint64_t number = 0;
  pthread_mutex_lock(&e->lock);
  dt_iop_module_t *m = _leaving(e) ? NULL : bridge_module(e->dev, module);
  dt_introspection_type_t type;
  double old;
  const void *p = m && strcmp(parameter, ENABLED) ? bridge_parameter(m, NULL, parameter, &type) : NULL;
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
    const void *p = bridge_parameter(bridge_module(e->dev, module), NULL, parameter, &type);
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
  if(!dragging) e->moving = 0;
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

char *tt_copy_look(tt_engine *e, const int32_t photo)
{
  char *look = NULL;
  pthread_mutex_lock(&e->lock);
  const gboolean open = e->dev && e->imgid == photo && !_leaving(e);
  if(open) look = adjust_look(e->adjust, &e->wanted);
  pthread_mutex_unlock(&e->lock);
  if(!open) look = adjust_stored_look(photo);
  char *mine = strdup(look ? look : "");
  g_free(look);
  return mine;
}

static void _add_pasting(tt_engine *e, _pasting_t *p)
{
  g_queue_push_tail(e->pastings, p);
  if(e->extra) _interrupt(e);
  pthread_cond_signal(&e->wake);
}

int32_t tt_paste_look(tt_engine *e, const int32_t *ids, const int32_t count, const char *look, const uint32_t panels)
{
  _pasting_t *p = g_malloc0(sizeof(_pasting_t));
  p->photos = g_array_new(FALSE, FALSE, sizeof(dt_imgid_t));
  g_array_append_vals(p->photos, ids, count);
  p->look = g_strdup(look);
  p->panels = panels;
  p->news.total = count;
  pthread_mutex_lock(&e->lock);
  const int32_t step = p->news.step = ++e->steps;
  _add_pasting(e, p);
  pthread_mutex_unlock(&e->lock);
  return step;
}

void tt_stop_pasting(tt_engine *e)
{
  pthread_mutex_lock(&e->lock);
  const _pasting_t *p = g_queue_peek_head(e->pastings);
  e->stop_pasting = p && p->photos;
  pthread_mutex_unlock(&e->lock);
}

void tt_restore_looks(tt_engine *e, const int32_t step, const bool after)
{
  _pasting_t *p = g_malloc0(sizeof(_pasting_t));
  p->news.step = step;
  p->after = after;
  pthread_mutex_lock(&e->lock);
  _add_pasting(e, p);
  pthread_mutex_unlock(&e->lock);
}

void tt_forget_looks(tt_engine *e, const int32_t step)
{
  (void)e;
  looks_forget(step);
}

void tt_wait(tt_engine *e)
{
  pthread_mutex_lock(&e->lock);
  while(!e->over && (e->busy || _leaving(e) || !g_queue_is_empty(e->files) || !g_queue_is_empty(e->works)
                     || ((!g_queue_is_empty(e->pastings) || e->again_count) && !e->dragging)
                     || (e->unstored && !e->dragging) || ((e->find_white || e->find_upright) && e->dev)
                     || (e->find_color && e->dev) || (e->clicks && e->dev) || _curve_waits(e) || _mask_waits(e, FALSE) || _small_mask_waits(e)
                     || (e->scopes_due && e->scopes_kinds && !e->dragging)
                     || _next_render(e, &(int){ 0 }) != _NOTHING))
    pthread_cond_wait(&e->idle, &e->lock);
  pthread_mutex_unlock(&e->lock);
  if(e->scopes) scopes_wait(e->scopes);
  objects_wait();
  library_wait(e->library);
}

bool engine_between(tt_engine *e, void (*work)(void *context), void *context)
{
  pthread_mutex_lock(&e->lock);
  const gboolean open = !e->stop && !e->over;
  if(open)
  {
    _work_t *next = g_malloc(sizeof(_work_t));
    *next = (_work_t){ work, context };
    g_queue_push_tail(e->works, next);
    if(e->extra) _interrupt(e);
    pthread_cond_signal(&e->wake);
  }
  pthread_mutex_unlock(&e->lock);
  return open;
}

void engine_write_history(tt_engine *e)
{
  if(e->dev) _write_history(e);
}

library_t *library_of(tt_engine *e)
{
  return e->library;
}

/*
    Timor bridge: histogram, waveform and vectorscope.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* darktable's own functions make these: its sources are included below as they are,
 * so the numbers are the same. They belong to its window and expect a few things
 * from it, which they get here from a stand-in. What the functions need besides
 * the picture is a color profile: darktable's default for its scopes, sRGB.
 *
 * In HDR a scale that ends at white would hide what matters. There, histogram and
 * waveform get the brightness by the PQ curve, which has even steps for the eye,
 * from black to 16 times white. The vectorscope is about color only and stays.
 */

#include "live_scopes.h"

#include "bauhaus/bauhaus.h"
#include "common/atomic.h"
#include "common/color_harmony.h"
#include "common/color_ryb.h"
#include "common/darktable.h"
#include "common/histogram.h"
#include "common/image_cache.h"
#include "common/math.h"
#include "common/mipmap_cache.h"
#include "develop/develop.h"
#include "develop/imageop_math.h"
#include "dtgtk/paint.h"
#include "gui/accelerators.h"
#include "gui/draw.h"
#include "gui/gtk.h"
#include "libs/colorpicker.h"
#include "libs/lib.h"

#include <pthread.h>

static darktable_t stand_in;
#define darktable stand_in
#include "libs/scopes/histogram.c"
#undef BLACK_POINT_REGION // each has its own
#include "libs/scopes/waveform.c"
#include "libs/scopes/vectorscope.c"
#undef darktable

// these two are in its panel. Only what draws there calls them, and that is never used
void lib_histogram_draw_bkgd(const dt_scopes_mode_t *const self, cairo_t *cr, const int width, const int height) {}
void lib_histogram_update_tooltip(const dt_scopes_t *const scopes) {}

// what white is in the PQ curve, where 1 is 10000 nits
#define WHITE_NITS 203.0f
#define TOP 16.0f
// about as large as the picture that darktable takes for its scopes
#define LONG_SIDE 1440
#define SHORT_SIDE 900

struct scopes_t
{
  pthread_t thread;
  pthread_mutex_t lock;
  pthread_cond_t wake, idle;
  gboolean stop, busy, news;
  int kinds;
  // the last picture; its colors before any conversion
  float *pixels;
  int width, height;
  dt_colorspaces_color_profile_type_t profile;
  tt_frame about;

  void (*done)(void *, const tt_scopes *);
  void *context;
  dt_develop_t *dev; // only for its list of profiles
  dt_scopes_t scopes;
};

static float _pq(const float times_white)
{
  const float m1 = 2610.0f / 16384.0f, m2 = 2523.0f / 32.0f;
  const float c1 = 3424.0f / 4096.0f, c2 = 2413.0f / 128.0f, c3 = 2392.0f / 128.0f;
  const float p = powf(times_white * WHITE_NITS / 10000.0f, m1);
  return powf((c1 + c2 * p) / (1.0f + c3 * p), m2);
}

static const dt_iop_order_iccprofile_info_t *_profile(scopes_t *s, const dt_colorspaces_color_profile_type_t type)
{
  return dt_ioppr_add_profile_info_to_list(s->dev, type, "", DT_INTENT_RELATIVE_COLORIMETRIC);
}

static void _make(scopes_t *s, const float *pixels, const int width, const int height,
                  const dt_colorspaces_color_profile_type_t from, const int kinds, tt_scopes *out)
{
  const dt_iop_order_iccprofile_info_t *srgb = _profile(s, DT_COLORSPACE_SRGB);
  dt_scopes_mode_t *modes = s->scopes.modes;
  const dt_scopes_hist_t *h = modes[DT_SCOPES_MODE_HISTOGRAM].data;
  const dt_scopes_wave_t *w = modes[DT_SCOPES_MODE_WAVEFORM].data;
  dt_scopes_vec_t *v = modes[DT_SCOPES_MODE_VECTORSCOPE].data;
  dt_histogram_roi_t roi = { .width = width, .height = height };
  float *shown = dt_alloc_align_float((size_t)4 * width * height);
  if(!shown) return;

  if(kinds & (TT_VECTORSCOPE | (out->hdr ? 0 : TT_HISTOGRAM | TT_WAVEFORM)))
    dt_ioppr_transform_image_colorspace_rgb(pixels, shown, width, height, _profile(s, from), srgb, "scopes");
  if(kinds & TT_VECTORSCOPE)
  {
    modes[DT_SCOPES_MODE_VECTORSCOPE].functions->process(&modes[DT_SCOPES_MODE_VECTORSCOPE], shown, &roi, srgb);
    out->vectorscope = v->vectorscope_graph;
    out->vectorscope_colors = v->vectorscope_bkgd;
    out->vectorscope_size = v->vectorscope_diameter_px;
    out->vectorscope_reach = v->vectorscope_radius;
    for(int k = 0; k < TT_RING; k++)
      for(int c = 0; c < 2; c++)
        out->ring[k][c] = v->hue_ring[k / VECTORSCOPE_HUES][k % VECTORSCOPE_HUES][c] / v->vectorscope_radius;
    for(int k = 0; k < 3; k++)
      out->circles[k] = 100.0f * (k + 1) <= v->vectorscope_radius
        ? baselog(100.0f * (k + 1), v->vectorscope_radius) / v->vectorscope_radius : 0.0f;
  }
  if(out->hdr && kinds & (TT_HISTOGRAM | TT_WAVEFORM))
  {
    const float end = 1.0f / _pq(TOP);
    DT_OMP_FOR()
    for(size_t k = 0; k < (size_t)4 * width * height; k++)
      shown[k] = k % 4 == 3 ? 1.0f : end * _pq(fmaxf(pixels[k], 0.0f));
  }
  if(kinds & TT_HISTOGRAM)
  {
    modes[DT_SCOPES_MODE_HISTOGRAM].functions->process(&modes[DT_SCOPES_MODE_HISTOGRAM], shown, &roi, srgb);
    out->histogram = h->histogram;
    out->histogram_highest = h->histogram_max;
  }
  if(kinds & TT_WAVEFORM)
  {
    modes[DT_SCOPES_MODE_WAVEFORM].functions->process(&modes[DT_SCOPES_MODE_WAVEFORM], shown, &roi, srgb);
    for(int c = 0; c < 3; c++) out->waveform[c] = w->waveform_img[c];
    out->waveform_width = w->waveform_bins;
    out->waveform_height = w->waveform_tones;
    out->waveform_bytes_per_row = cairo_format_stride_for_width(CAIRO_FORMAT_A8, w->waveform_bins);
    out->waveform_top = 8.0f / 9.0f;
  }
  dt_free_align(shown);
}

static void *_run(void *data)
{
  scopes_t *s = data;
  pthread_setname_np("timor scopes");
  pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
  pthread_mutex_lock(&s->lock);
  while(!s->stop)
  {
    if(!s->news || !s->kinds || !s->pixels)
    {
      s->busy = s->news = FALSE;
      pthread_cond_broadcast(&s->idle);
      pthread_cond_wait(&s->wake, &s->lock);
      continue;
    }
    // take the picture away; it comes back if there is no newer one by then
    float *pixels = s->pixels;
    s->pixels = NULL;
    s->busy = TRUE;
    s->news = FALSE;
    const int width = s->width, height = s->height, kinds = s->kinds;
    const dt_colorspaces_color_profile_type_t profile = s->profile;
    const gboolean hdr = s->about.headroom > 1.0f;
    tt_scopes out = { .photo = s->about.photo, .change = s->about.change, .original = s->about.original,
                      .kinds = kinds, .hdr = hdr, .top = hdr ? TOP : 1.0f, .white = hdr ? _pq(1.0f) / _pq(TOP) : 1.0f };
    pthread_mutex_unlock(&s->lock);
    _make(s, pixels, width, height, profile, kinds, &out);
    s->done(s->context, &out);
    pthread_mutex_lock(&s->lock);
    if(s->pixels || !s->about.photo) dt_free_align(pixels);
    else s->pixels = pixels;
  }
  pthread_mutex_unlock(&s->lock);
  return NULL;
}

scopes_t *scopes_begin(void (*done)(void *, const tt_scopes *), void *context)
{
  scopes_t *s = g_malloc0(sizeof(scopes_t));
  pthread_mutex_init(&s->lock, NULL);
  pthread_cond_init(&s->wake, NULL);
  pthread_cond_init(&s->idle, NULL);
  s->done = done;
  s->context = context;
  s->dev = g_malloc0(sizeof(dt_develop_t));

  stand_in = darktable;
  stand_in.develop = s->dev;
  stand_in.lib = g_malloc0(sizeof(dt_lib_t));
  stand_in.lib->proxy.colorpicker.primary_sample = g_malloc0(sizeof(dt_colorpicker_sample_t));
  static const struct { int mode; const dt_scopes_functions_t *functions; } used[] = {
    { DT_SCOPES_MODE_HISTOGRAM, &dt_scopes_functions_histogram }, { DT_SCOPES_MODE_WAVEFORM, &dt_scopes_functions_waveform },
    { DT_SCOPES_MODE_VECTORSCOPE, &dt_scopes_functions_vectorscope } };
  for(int k = 0; k < 3; k++)
  {
    dt_scopes_mode_t *m = &s->scopes.modes[used[k].mode];
    m->scopes = &s->scopes;
    m->functions = used[k].functions;
    m->functions->gui_init(m, &s->scopes);
  }
  // darktable's defaults, whatever an old settings file says
  ((dt_scopes_wave_t *)s->scopes.modes[DT_SCOPES_MODE_WAVEFORM].data)->orient = DT_WAVE_ORIENT_HORI;
  dt_scopes_vec_t *v = s->scopes.modes[DT_SCOPES_MODE_VECTORSCOPE].data;
  v->vectorscope_type = DT_SCOPES_VEC_VECTORSCOPE_CIELUV;
  v->vectorscope_scale = DT_SCOPES_VEC_SCALE_LOGARITHMIC;

  dt_pthread_create(&s->thread, _run, s);
  return s;
}

void scopes_end(scopes_t *s)
{
  if(!s) return;
  pthread_mutex_lock(&s->lock);
  s->stop = TRUE;
  pthread_cond_signal(&s->wake);
  pthread_mutex_unlock(&s->lock);
  pthread_join(s->thread, NULL);
  dt_free_align(s->pixels);
  // the rest is small and the program is about to end
}

void scopes_choose(scopes_t *s, const int kinds)
{
  pthread_mutex_lock(&s->lock);
  if(kinds & ~s->kinds) s->news = TRUE;
  s->kinds = kinds;
  if(s->news) s->busy = TRUE;
  pthread_cond_signal(&s->wake);
  pthread_mutex_unlock(&s->lock);
}

static void _give(scopes_t *s, float *pixels, const int width, const int height,
                  const dt_colorspaces_color_profile_type_t profile, const tt_frame *about)
{
  pthread_mutex_lock(&s->lock);
  dt_free_align(s->pixels);
  s->pixels = pixels;
  s->width = width;
  s->height = height;
  s->profile = profile;
  s->about = *about;
  s->news = s->busy = TRUE;
  pthread_cond_signal(&s->wake);
  pthread_mutex_unlock(&s->lock);
}

void scopes_show(scopes_t *s, const tt_frame *frame)
{
  // averages of so many pixels in both directions
  const int part = MAX(1, MAX((frame->width + LONG_SIDE - 1) / LONG_SIDE, (frame->height + SHORT_SIDE - 1) / SHORT_SIDE));
  const int width = frame->width / part, height = frame->height / part;
  if(width < 1 || height < 1) return;
  float *small = dt_alloc_align_float((size_t)4 * width * height);
  if(!small) return;
  const float share = 1.0f / (part * part);
  DT_OMP_FOR()
  for(int y = 0; y < height; y++)
  {
    float *out = small + (size_t)4 * width * y;
    memset(out, 0, sizeof(float) * 4 * width);
    for(int row = 0; row < part; row++)
    {
      const __fp16 *in = (const __fp16 *)((const char *)frame->pixels + (y * part + row) * frame->bytes_per_row);
      for(int x = 0; x < width; x++)
        for(int column = 0; column < part; column++, in += 4)
          for_each_channel(c) out[4 * x + c] += share * in[c];
    }
  }
  _give(s, small, width, height, DT_COLORSPACE_LIN_REC2020, frame);
}

void scopes_show_pixels(scopes_t *s, const float *pixels, const int width, const int height,
                        const dt_colorspaces_color_profile_type_t profile, const tt_frame *about)
{
  float *copy = dt_alloc_align_float((size_t)4 * width * height);
  if(!copy) return;
  memcpy(copy, pixels, sizeof(float) * 4 * width * height);
  _give(s, copy, width, height, profile, about);
}

void scopes_clear(scopes_t *s)
{
  pthread_mutex_lock(&s->lock);
  dt_free_align(s->pixels);
  s->pixels = NULL;
  s->news = FALSE;
  s->about = (tt_frame){ 0 };
  pthread_mutex_unlock(&s->lock);
}

void scopes_wait(scopes_t *s)
{
  pthread_mutex_lock(&s->lock);
  while(s->busy && !s->stop) pthread_cond_wait(&s->idle, &s->lock);
  pthread_mutex_unlock(&s->lock);
}

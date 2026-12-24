/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * darktable corrects lenses only if somebody turns that on, photo by photo. Here it is on
 * from the start for raw files with a lens that something is known about, as one of the
 * settings that darktable gives every new photo. So it is there in exports and small
 * pictures too, and also if the photo was never opened.
 *
 * It only counts when darktable sees a photo for the first time. Photos that already have
 * settings keep what they have. Finished pictures are left alone, as most cameras have
 * corrected them already.
 *
 * Which lens it is, is asked in the same way as darktable does it when it renders, from
 * the same files but with a copy of the database of our own.
 */

#include "lens.h"
#include "adjust.h"

#include "common/darktable.h"
#include "common/file_location.h"
#include "common/image.h"

#include <ctype.h>
#include <lensfun/lensfun.h>
#include <limits.h>

static struct { lfDatabase *lenses; void (*reload_defaults)(dt_iop_module_t *self); pthread_mutex_t lock; } known
  = { .lock = PTHREAD_MUTEX_INITIALIZER };

static double _number(dt_iop_module_t *m, const char *name)
{
  dt_introspection_type_t type;
  const void *p = bridge_parameter(m, m->default_params, name, &type);
  return !p ? 0.0 : type == DT_INTROSPECTION_TYPE_FLOAT ? *(const float *)p : *(const int *)p;
}

static const char *_word(dt_iop_module_t *m, const char *name)
{
  dt_introspection_type_t type;
  return bridge_parameter(m, m->default_params, name, &type) ?: "";
}

/* With a lens that does not talk to the camera, some cameras write numbers into the file
 * that change nothing. */
static gboolean _is_empty(const dt_image_t *image)
{
  const dt_image_correction_data_t *d = &image->exif_correction_data;
  switch(image->exif_correction_type)
  {
    case CORRECTION_TYPE_SONY:
      for(int k = 0; k < MIN(d->sony.nc, 16); k++)
        if(d->sony.distortion[k] || d->sony.ca_r[k] || d->sony.ca_b[k] || d->sony.vignetting[k]) return FALSE;
      return TRUE;
    case CORRECTION_TYPE_FUJI:
      for(int k = 0; k < MIN(d->fuji.nc, 11); k++)
        if(d->fuji.distortion[k] != 0.0f || d->fuji.ca_r[k] != 0.0f || d->fuji.ca_b[k] != 0.0f || d->fuji.vignetting[k] != 100.0f) return FALSE;
      return TRUE;
    case CORRECTION_TYPE_OLYMPUS:
      for(int k = 0; d->olympus.has_dist && k < 3; k++)
        if(d->olympus.dist[k] != 0.0f) return FALSE;
      for(int k = 0; d->olympus.has_ca && k < 6; k++)
        if(d->olympus.ca[k] != 0.0f) return FALSE;
      return TRUE;
    case CORRECTION_TYPE_PANASONIC:
      return d->panasonic.a == 0.0f && d->panasonic.b == 0.0f && d->panasonic.c == 0.0f;
    default: return FALSE;
  }
}

tt_lens_state lens_find(dt_iop_module_t *m, char name[TT_NAME])
{
  name[0] = '\0';
  if(!m || !m->dev || !m->default_params) return TT_LENS_NOT_TOLD;
  const dt_image_t *image = &m->dev->image_storage;
  const char *camera = _word(m, "camera[0]"), *lens = _word(m, "lens[0]");
  // some files only have a number there
  const gboolean is_name = strpbrk(lens, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ") != NULL;
  if(is_name) g_strlcpy(name, lens, TT_NAME);
  tt_lens_state state = is_name ? TT_LENS_UNKNOWN : TT_LENS_NOT_TOLD;
  if(image->exif_correction_type != CORRECTION_TYPE_NONE) return _is_empty(image) ? state : TT_LENS_IN_FILE;

  pthread_mutex_lock(&known.lock);
  const lfCamera **cameras = known.lenses && camera[0] ? lf_db_find_cameras_ext(known.lenses, NULL, camera, 0) : NULL;
  const lfLens **lenses = cameras && lens[0] ? lf_db_find_lenses_hd(known.lenses, cameras[0], NULL, lens, 0) : NULL;
  if(lenses)
  {
    const lfLens *found = lenses[0];
    lfModifier *way = lf_modifier_new(found, cameras[0]->CropFactor, image->width, image->height);
    const int does = lf_modifier_initialize(way, found, LF_PF_F32, _number(m, "focal"), _number(m, "aperture"),
                                            _number(m, "distance"), 1.0f, found->Type,
                                            LF_MODIFY_TCA | LF_MODIFY_VIGNETTING | LF_MODIFY_DISTORTION, FALSE);
    lf_modifier_destroy(way);
    const char *model = lf_mlstr_get(found->Model), *maker = lf_mlstr_get(found->Maker);
    if(does & (LF_MODIFY_TCA | LF_MODIFY_VIGNETTING | LF_MODIFY_DISTORTION))
    {
      state = TT_LENS_KNOWN;
      const gboolean has_maker = !maker || g_str_has_prefix(model, maker);
      // a compact camera's own lens
      if(cameras[0]->Mount && islower(cameras[0]->Mount[0])) snprintf(name, TT_NAME, "%s", image->camera_makermodel);
      else snprintf(name, TT_NAME, "%s%s%s", has_maker ? "" : maker, has_maker ? "" : " ", model);
    }
  }
  if(lenses) lf_free(lenses);
  if(cameras) lf_free(cameras);
  pthread_mutex_unlock(&known.lock);
  return state;
}

/* in place of the module's own */
static void _reload_defaults(dt_iop_module_t *m)
{
  known.reload_defaults(m);
  const dt_image_t *image = &m->dev->image_storage;
  dt_introspection_type_t type;
  // the camera has made the corners brighter already, and not again
  int *what = bridge_parameter(m, m->default_params, "modify_flags", &type);
  if(what && image->exif_shading_compensation && image->exif_correction_type == CORRECTION_TYPE_NONE)
    *what &= ~2; // DT_IOP_LENS_MODIFY_FLAG_VIGNETTING
  char name[TT_NAME];
  m->default_enabled = dt_image_is_rawprepare_supported(image) && !(image->flags & DT_IMAGE_AUTO_PRESETS_APPLIED)
    && lens_find(m, name) >= TT_LENS_KNOWN;
}

void lens_begin(void)
{
  // the same places as in darktable's lens.cc
  char data[PATH_MAX] = { 0 };
  dt_loc_get_datadir(data, sizeof(data));
  char *share = g_path_get_dirname(data);
  known.lenses = lf_db_new();
  g_free(known.lenses->HomeDataDir);
  known.lenses->HomeDataDir = g_build_filename(share, "lensfun", "version_1", NULL);
  if(lf_db_load(known.lenses) != LF_NO_ERROR)
  {
    g_free(known.lenses->HomeDataDir);
    known.lenses->HomeDataDir = g_build_filename(share, "lensfun", NULL);
    lf_db_load(known.lenses);
  }
  g_free(share);
  for(GList *l = darktable.iop; l; l = g_list_next(l))
  {
    dt_iop_module_so_t *so = l->data;
    if(strcmp(so->op, "lens") || !so->reload_defaults) continue;
    known.reload_defaults = so->reload_defaults;
    so->reload_defaults = _reload_defaults;
  }
}

void lens_end(void)
{
  if(known.lenses) lf_db_destroy(known.lenses);
  known.lenses = NULL;
}

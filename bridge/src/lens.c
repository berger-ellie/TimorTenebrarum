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

/* ------------------------------------------------------- lenses to choose */

#define SAME_SIZE 0.025 // so much the sensors' sizes may differ
#define CORRECTS (LF_MODIFY_TCA | LF_MODIFY_VIGNETTING | LF_MODIFY_DISTORTION)

static gboolean _is_in(char *const *mounts, const char *mount)
{
  for(; mounts && *mounts; mounts++)
    if(!g_ascii_strcasecmp(*mounts, mount)) return TRUE;
  return FALSE;
}

/* whether the lens fits, also with those adapters that the database knows */
static gboolean _fits(const lfCamera *camera, const lfLens *lens)
{
  if(!camera->Mount) return FALSE;
  if(_is_in(lens->Mounts, camera->Mount)) return TRUE;
  const lfMount *mount = lf_db_find_mount(known.lenses, camera->Mount);
  for(char *const *other = mount ? mount->Compat : NULL; other && *other; other++)
    if(_is_in(lens->Mounts, *other)) return TRUE;
  return FALSE;
}

static gboolean _is_same_size(const lfCamera *camera, const float crop)
{
  return fabs(camera->CropFactor / crop - 1.0) <= SAME_SIZE;
}

/* a compact camera's own lens has a mount in small letters */
static gboolean _is_built_in(const lfLens *lens)
{
  return !lens->Mounts || !lens->Mounts[0] || islower(lens->Mounts[0][0]);
}

static gboolean _has_data(const lfLens *lens)
{
  return lens->CalibDistortion || lens->CalibTCA || lens->CalibVignetting;
}

/* the camera as the database knows it, or NULL; crop is how much smaller than 24 x 36 mm
 * its sensor is, or 0 */
static const lfCamera *_camera_of(const char *model, const dt_image_t *image, float *crop)
{
  const lfCamera **found = known.lenses && model[0] ? lf_db_find_cameras_ext(known.lenses, NULL, model, 0) : NULL;
  const lfCamera *camera = found ? found[0] : NULL;
  if(found) lf_free(found);
  *crop = camera ? camera->CropFactor : image->exif_crop;
  return camera;
}

static char *_id(const lfLens *lens)
{
  return g_strdup_printf("%s|%s", lf_mlstr_get(lens->Maker) ?: "", lf_mlstr_get(lens->Model) ?: "");
}

/* what darktable will find for these names */
static gboolean _is_found(const lfCamera *camera, const lfLens *lens)
{
  const lfCamera **cameras = lf_db_find_cameras_ext(known.lenses, NULL, lf_mlstr_get(camera->Model), 0);
  const gboolean is_camera = cameras && cameras[0]->CropFactor == camera->CropFactor && cameras[0]->Mount
    && !strcmp(cameras[0]->Mount, camera->Mount);
  if(cameras) lf_free(cameras);
  const lfLens **lenses = is_camera ? lf_db_find_lenses_hd(known.lenses, camera, NULL, lf_mlstr_get(lens->Model), 0) : NULL;
  const gboolean is_lens = lenses && lenses[0] == lens;
  if(lenses) lf_free(lenses);
  return is_lens;
}

/* darktable looks for a lens among those that fit the camera, and takes the size of the
 * sensor from there. With an adapter it has to be another camera with such a sensor. */
static const lfCamera *_camera_for(const lfLens *lens, const lfCamera *own, const float crop)
{
  if(own && _fits(own, lens) && _is_found(own, lens)) return own;
  const lfCamera *best = NULL;
  int tries = 0;
  for(const lfCamera *const *c = lf_db_get_cameras(known.lenses); crop > 0.0f && c && *c && tries < 20; c++)
  {
    if(!_is_same_size(*c, crop) || !_fits(*c, lens)
       || (best && fabsf((*c)->CropFactor - crop) >= fabsf(best->CropFactor - crop))) continue;
    tries++;
    if(_is_found(*c, lens)) best = *c;
  }
  return best;
}

/* what was worked out last, as the same is asked for with every change of a photo */
typedef struct _choice_t
{
  char asked[TT_NAME + 128];
  gboolean does;
  char camera[128], lens[128];
  float crop, focal, scale;
  int type, what;
} _choice_t;

static void _choose(_choice_t *c, const dt_image_t *image, const char *model, const char *chosen, const float focal,
                    const float aperture, const float distance)
{
  float crop;
  const lfCamera *own = _camera_of(model, image, &crop);
  const lfLens *lens = NULL;
  for(const lfLens *const *l = lf_db_get_lenses(known.lenses); l && *l && !lens; l++)
  {
    char *id = _id(*l);
    // some are there more than once, for sensors of different sizes
    if(!strcmp(id, chosen) && _has_data(*l) && _camera_for(*l, own, crop)) lens = *l;
    g_free(id);
  }
  const lfCamera *camera = lens ? _camera_for(lens, own, crop) : NULL;
  if(!camera) return;
  // with a lens that does not talk to it, a camera may tell a length that this one doesn't have
  c->focal = focal > 0.0f ? focal : CLAMP(image->exif_focal_length, lens->MinFocal, MAX(lens->MinFocal, lens->MaxFocal));
  // without the aperture nobody knows how dark the corners are
  const int wanted = aperture > 0.0f && !image->exif_shading_compensation ? CORRECTS : CORRECTS & ~LF_MODIFY_VIGNETTING;
  lfModifier *way = lf_modifier_new(lens, camera->CropFactor, image->p_width, image->p_height);
  const int does = lf_modifier_initialize(way, lens, LF_PF_F32, c->focal, aperture, distance, 1.0f, lens->Type, wanted, FALSE);
  c->scale = lf_modifier_get_auto_scale(way, FALSE);
  lf_modifier_destroy(way);
  if(!(does & CORRECTS)) return;
  if(!isfinite(c->scale) || c->scale <= 0.0f) c->scale = 1.0f;
  g_strlcpy(c->camera, camera == own ? model : lf_mlstr_get(camera->Model), sizeof(c->camera));
  g_strlcpy(c->lens, lf_mlstr_get(lens->Model), sizeof(c->lens));
  c->crop = camera->CropFactor;
  c->type = lens->Type; // darktable's numbers are the same
  c->what = (wanted & LF_MODIFY_TCA ? 1 : 0) | (wanted & LF_MODIFY_VIGNETTING ? 2 : 0) | (wanted & LF_MODIFY_DISTORTION ? 4 : 0);
  c->does = TRUE;
}

static void _put(dt_iop_module_t *m, void *params, const char *name, const double value)
{
  dt_introspection_type_t type;
  void *p = bridge_parameter(m, params, name, &type);
  if(!p) return;
  if(type == DT_INTROSPECTION_TYPE_FLOAT) *(float *)p = value;
  else *(int *)p = value;
}

static void _put_word(dt_iop_module_t *m, void *params, const char *name, const char *word)
{
  dt_introspection_type_t type;
  char *p = bridge_parameter(m, params, name, &type);
  if(p) g_strlcpy(p, word, 128);
}

gboolean lens_put(dt_iop_module_t *m, void *params, const char *chosen, const float focal)
{
  if(!m || !m->dev || !m->default_params || !chosen[0] || !known.lenses) return FALSE;
  static _choice_t last;
  const dt_image_t *image = &m->dev->image_storage;
  const char *model = image->exif_model;
  const float aperture = _number(m, "aperture"), distance = _number(m, "distance");
  _choice_t c = { 0 };
  snprintf(c.asked, sizeof(c.asked), "%s|%s|%g|%g|%g|%g|%d|%d|%d|%g", chosen, model, focal, image->exif_focal_length, aperture, distance,
           (int)image->p_width, (int)image->p_height, image->exif_shading_compensation, image->exif_crop);
  pthread_mutex_lock(&known.lock);
  if(!strcmp(c.asked, last.asked)) c = last;
  else
  {
    _choose(&c, image, model, chosen, focal, aperture, distance);
    last = c;
  }
  pthread_mutex_unlock(&known.lock);
  if(!c.does || !params) return c.does;
  _put(m, params, "method", 1); // DT_IOP_LENS_METHOD_LENSFUN
  _put(m, params, "modify_flags", c.what);
  _put(m, params, "inverse", 0);
  _put_word(m, params, "camera[0]", c.camera);
  _put_word(m, params, "lens[0]", c.lens);
  _put(m, params, "crop", c.crop);
  _put(m, params, "focal", c.focal);
  _put(m, params, "aperture", aperture);
  _put(m, params, "distance", distance);
  _put(m, params, "scale", c.scale);
  _put(m, params, "target_geom", c.type);
  _put(m, params, "tca_override", FALSE);
  _put(m, params, "has_been_set", TRUE);
  return TRUE;
}

void lens_each(const dt_image_t *image, void (*each)(void *context, const tt_lens *lens), void *context)
{
  pthread_mutex_lock(&known.lock);
  float crop;
  const lfCamera *own = known.lenses ? _camera_of(image->exif_model, image, &crop) : NULL;
  // the mounts of all cameras with such a sensor
  GHashTable *mounts = g_hash_table_new(g_str_hash, g_str_equal);
  for(const lfCamera *const *c = known.lenses ? lf_db_get_cameras(known.lenses) : NULL; c && *c; c++)
  {
    if(!(*c)->Mount || islower((*c)->Mount[0]) || (*c != own && !(crop > 0.0f && _is_same_size(*c, crop)))) continue;
    if(!g_hash_table_add(mounts, (*c)->Mount)) continue;
    const lfMount *mount = lf_db_find_mount(known.lenses, (*c)->Mount);
    for(char *const *other = mount ? mount->Compat : NULL; other && *other; other++) g_hash_table_add(mounts, *other);
  }
  GHashTable *told = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
  for(const lfLens *const *l = known.lenses ? lf_db_get_lenses(known.lenses) : NULL; l && *l; l++)
  {
    gboolean fits = FALSE;
    for(char *const *m = (*l)->Mounts; m && *m && !fits; m++) fits = g_hash_table_contains(mounts, *m);
    // made for a smaller sensor there is no data for the corners
    if(!fits || _is_built_in(*l) || !_has_data(*l) || (*l)->CropFactor > crop * 1.04f || !lf_mlstr_get((*l)->Model)) continue;
    char *id = _id(*l);
    if(strlen(id) >= TT_NAME || !g_hash_table_add(told, id)) continue; // it frees the id
    // a few with an extender have names that the database itself does not find
    if(!_camera_for(*l, own, crop)) continue;
    each(context, &(tt_lens){ .id = id, .maker = lf_mlstr_get((*l)->Maker) ?: "", .model = lf_mlstr_get((*l)->Model),
                              .shortest = (*l)->MinFocal, .longest = MAX((*l)->MinFocal, (*l)->MaxFocal),
                              .adapter = !own || !own->Mount || !_is_in((*l)->Mounts, own->Mount) });
  }
  g_hash_table_destroy(told);
  g_hash_table_destroy(mounts);
  pthread_mutex_unlock(&known.lock);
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

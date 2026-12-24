/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * Export. The app keeps each photo's edits in a file of its own when it puts photos into
 * the queue, and a second process with a library in memory makes the pictures from the
 * photo and that file. So one can go on editing meanwhile, and an export that fails takes
 * nothing with it.
 */

#include "deliver.h"
#include "areas.h"
#include "library.h"

#include "common/colorspaces.h"
#include "common/darktable.h"
#include "common/exif.h"
#include "common/image.h"
#include "common/image_cache.h"
#include "common/metadata.h"
#include "common/mipmap_cache.h"
#include "control/conf.h"
#include "imageio/imageio_common.h"
#include "imageio/imageio_module.h"

#include <errno.h>
#include <glib/gstdio.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

#define CONF "plugins/imageio/format/"
#define AREAS ".areas" // after the name of the file with the settings, if the photo has any
#define FULL_DISK (32 << 20) // a file that fails with less than this left has no room

/* darktable's names */
static const char *const FORMATS[TT_FILE_TYPES] =
  { [TT_JPEG] = "jpeg", [TT_TIFF] = "tiff", [TT_PNG] = "png", [TT_AVIF] = "avif", [TT_HEIF] = "heif", [TT_JPEG_XL] = "jpegxl" };

static const dt_colorspaces_color_profile_type_t COLORS[TT_FILE_COLORS] =
  { [TT_SRGB] = DT_COLORSPACE_SRGB, [TT_DISPLAY_P3] = DT_COLORSPACE_DISPLAY_P3, [TT_ADOBE_RGB] = DT_COLORSPACE_ADOBERGB,
    [TT_PROPHOTO_RGB] = DT_COLORSPACE_PROPHOTO_RGB };

static dt_imageio_module_format_t *_format(const tt_file_type type)
{
  return (int)type >= 0 && type < TT_FILE_TYPES ? dt_imageio_get_format_by_name(FORMATS[type]) : NULL;
}

bool tt_can_write(tt_engine *engine, const tt_file_type type)
{
  return _format(type) != NULL; // darktable only keeps those that work
}

/* ---------------------------------------------------------------- freezing */

typedef struct _freeze_t
{
  tt_engine *engine;
  int32_t *ids, count;
  char *folder;
  void (*done)(void *context, int32_t failed);
  void *context;
} _freeze_t;

/* what the bridge itself has noted about a photo's edits; there is no table before the
 * first edit */
static gboolean _write_controls(const dt_imgid_t id, const char *path)
{
  sqlite3_stmt *stmt = NULL;
  gboolean good = TRUE;
  if(sqlite3_prepare_v2(dt_database_get(darktable.db), "SELECT basis, controls FROM main.timor_edits WHERE imgid = ?1",
                        -1, &stmt, NULL) != SQLITE_OK) return TRUE;
  sqlite3_bind_int(stmt, 1, id);
  if(sqlite3_step(stmt) == SQLITE_ROW)
  {
    gchar *text = g_strdup_printf("%d\n%s\n", sqlite3_column_int(stmt, 0), (const char *)sqlite3_column_text(stmt, 1));
    good = g_file_set_contents(path, text, -1, NULL);
    g_free(text);
  }
  sqlite3_finalize(stmt);
  return good;
}

/* and its areas, whose masks darktable does not have */
static gboolean _write_areas(const dt_imgid_t id, const char *path)
{
  char *text = areas_text(id);
  const gboolean good = !text || g_file_set_contents(path, text, -1, NULL);
  g_free(text);
  return good;
}

/* on the library's thread, after the marks are stored */
static void _freeze(void *context)
{
  _freeze_t *f = context;
  int32_t failed = 0;
  for(int k = 0; k < f->count; k++)
  {
    gchar *name = g_strdup_printf("%d", f->ids[k]), *base = g_build_filename(f->folder, name, NULL);
    gchar *settings = g_strconcat(base, ".xmp", NULL), *controls = g_strconcat(base, ".edit", NULL);
    gchar *areas = g_strconcat(settings, AREAS, NULL);
    library_lock_database(); // the photo's edits may be on their way in
    const gboolean good = !dt_exif_xmp_write(f->ids[k], settings, TRUE)
                          && _write_controls(f->ids[k], controls) && _write_areas(f->ids[k], areas);
    library_unlock_database();
    struct stat info;
    if(!good || stat(settings, &info) || !info.st_size)
    {
      g_unlink(settings);
      g_unlink(controls);
      g_unlink(areas);
      failed++;
    }
    g_free(areas);
    g_free(settings);
    g_free(controls);
    g_free(base);
    g_free(name);
  }
  f->done(f->context, failed);
  g_free(f->ids);
  g_free(f->folder);
  g_free(f);
}

static void _store_and_freeze(void *context)
{
  _freeze_t *f = context;
  engine_write_history(f->engine);
  if(!tt_between(f->engine, _freeze, f))
  {
    f->done(f->context, f->count);
    g_free(f->ids);
    g_free(f->folder);
    g_free(f);
  }
}

bool tt_freeze(tt_engine *e, const int32_t *ids, const int32_t count, const char *folder,
               void (*done)(void *context, int32_t failed), void *context)
{
  _freeze_t *f = g_malloc(sizeof(_freeze_t));
  *f = (_freeze_t){ .engine = e, .ids = g_malloc(sizeof(int32_t) * count), .count = count, .folder = g_strdup(folder),
                    .done = done, .context = context };
  memcpy(f->ids, ids, sizeof(int32_t) * count);
  if(engine_between(e, _store_and_freeze, f)) return true;
  g_free(f->ids);
  g_free(f->folder);
  g_free(f);
  return false;
}

static void _set_exported(void *id)
{
  dt_image_cache_set_export_timestamp(GPOINTER_TO_INT(id));
}

void tt_set_exported(tt_engine *e, const int32_t id)
{
  tt_between(e, _set_exported, GINT_TO_POINTER(id));
}

/* --------------------------------------------------------------- one file */

typedef struct _job_t
{
  tt_engine *engine;
  char *photo, *settings, *path, *copyright;
  tt_recipe recipe;
  void (*done)(void *context, const tt_delivered *result);
  void *context;
} _job_t;

/* darktable's module writes the file. This one stands before it, to give it only the
 * metadata that the recipe wants, and to see how large the picture has become. There is
 * one export at a time. */
static struct
{
  dt_imageio_module_format_t own;
  const dt_imageio_module_format_t *real;
  const tt_recipe *recipe;
  int width, height;
} writer;

static int _write_image(dt_imageio_module_data_t *data, const char *path, const void *pixels,
                        dt_colorspaces_color_profile_type_t type, const char *profile, void *exif, int length,
                        dt_imgid_t id, int number, int total, struct dt_dev_pixelpipe_t *pipe, const gboolean masks)
{
  int left = 0;
  uint8_t *wanted = metadata_filter(exif, length, writer.recipe, &left);
  writer.width = data->width;
  writer.height = data->height;
  const int failed = writer.real->write_image(data, path, pixels, type, profile, wanted, left, id, number, total, pipe, masks);
  free(wanted);
  return failed;
}

/* the settings that darktable's modules read */
static void _choose_format(const tt_recipe *r)
{
  const int quality = CLAMP(r->quality, 1, 100), bits = r->bits;
  switch(r->type)
  {
    case TT_JPEG:
      dt_conf_set_int(CONF "jpeg/quality", quality);
      dt_conf_set_int(CONF "jpeg/subsample", 0); // by the quality
      break;
    case TT_TIFF:
      dt_conf_set_int(CONF "tiff/bpp", bits > 8 ? 16 : 8);
      dt_conf_set_bool(CONF "tiff/pixelformat", FALSE);
      dt_conf_set_bool(CONF "tiff/shortfile", FALSE);
      dt_conf_set_int(CONF "tiff/compress", 2); // lossless
      dt_conf_set_int(CONF "tiff/compresslevel", 6);
      break;
    case TT_PNG:
      dt_conf_set_int(CONF "png/bpp", bits > 8 ? 16 : 8);
      dt_conf_set_int(CONF "png/compression", 5);
      break;
    case TT_AVIF:
      dt_conf_set_int(CONF "avif/bpp", bits > 10 ? 12 : bits > 8 ? 10 : 8);
      dt_conf_set_bool(CONF "avif/color_mode", FALSE); // in color
      dt_conf_set_int(CONF "avif/compression_type", quality < 100);
      dt_conf_set_int(CONF "avif/quality", quality);
      dt_conf_set_int(CONF "avif/subsample", 0);
      break;
    case TT_HEIF:
      dt_conf_set_int(CONF "heif/bitdepth", bits > 10 ? 12 : bits > 8 ? 10 : 8);
      dt_conf_set_int(CONF "heif/compression_type", quality < 100);
      dt_conf_set_int(CONF "heif/quality", quality);
      dt_conf_set_int(CONF "heif/subsample", 0);
      break;
    default:
      dt_conf_set_int(CONF "jxl/bpp", bits > 8 ? 16 : 8);
      dt_conf_set_bool(CONF "jxl/pixel_type", FALSE); // whole numbers
      dt_conf_set_int(CONF "jxl/quality", quality);
      break;
  }
}

/* What to multiply the picture's sides with. darktable drops what is left of a pixel, so
 * a hundredth of a pixel more makes sure that the size is the one that was asked for. */
static double _scale(const tt_recipe *r, const int width, const int height)
{
  const double extra = 0.01, w = r->width + extra, h = r->height + extra;
  double scale = 1.0;
  switch(r->size)
  {
    case TT_LONG_EDGE:  scale = w / MAX(width, height); break;
    case TT_SHORT_EDGE: scale = w / MIN(width, height); break;
    case TT_FIT_WITHIN: scale = MIN(w / width, h / height); break;
    case TT_PERCENT:    scale = r->percent / 100.0 + extra / MAX(width, height); break;
    default: break;
  }
  if(scale < 1.0) return scale;
  // or it has this size already
  return r->enlarge && scale * MAX(width, height) >= MAX(width, height) + 1 ? scale : 1.0;
}

static const char *_deliver_photo(const _job_t *job, const dt_imgid_t id)
{
  const tt_recipe *r = &job->recipe;
  dt_imageio_module_format_t *format = _format(r->type);
  if(!format) return "this kind of file can’t be written here";

  if(job->settings)
  {
    // reading the edits forgets what the photo's own file says, and photos that were
    // imported by the first versions do not have it in the library
    static const char *const facts[] = { "Xmp.dc.creator", "Xmp.dc.publisher", "Xmp.dc.title", "Xmp.dc.description", "Xmp.dc.rights" };
    GList *own[G_N_ELEMENTS(facts)];
    for(size_t k = 0; k < G_N_ELEMENTS(facts); k++) own[k] = dt_metadata_get(id, facts[k], NULL);
    dt_image_t *image = dt_image_cache_get(id, 'w');
    gboolean failed = !image || dt_exif_xmp_read(image, job->settings, FALSE);
    if(image)
    {
      image->final_width = image->final_height = 0; // it may be cropped now
      dt_image_cache_write_release(image, DT_IMAGE_CACHE_RELAXED);
    }
    for(size_t k = 0; k < G_N_ELEMENTS(facts); k++)
    {
      GList *there = dt_metadata_get(id, facts[k], NULL);
      if(own[k] && !there) dt_metadata_set(id, facts[k], own[k]->data, FALSE);
      g_list_free_full(there, g_free);
      g_list_free_full(own[k], g_free);
    }
    gchar *path = g_strconcat(job->settings, AREAS, NULL), *areas = NULL;
    if(!failed && g_file_test(path, G_FILE_TEST_EXISTS))
      failed = !g_file_get_contents(path, &areas, NULL, NULL) || !areas_set_text(id, areas);
    g_free(areas);
    g_free(path);
    if(failed) return "the photo’s edits could not be read";
  }
  if(job->copyright && job->copyright[0]) dt_metadata_set(id, "Xmp.dc.rights", job->copyright, FALSE);

  // before anything else, as only then the size is known
  dt_mipmap_buffer_t raw;
  dt_mipmap_cache_get(&raw, id, DT_MIPMAP_FULL, DT_MIPMAP_BLOCKING, 'r');
  dt_mipmap_cache_release(&raw);
  if(!library_loaded(id)) return "the photo’s file is damaged, or can’t be read";

  int width = 0, height = 0;
  dt_image_get_final_size(id, &width, &height);
  if(width < 1 || height < 1) return "the photo’s size is not known";
  const double scale = _scale(r, width, height);

  _choose_format(r);
  dt_imageio_module_data_t *data = format->get_params(format);
  if(!data) return "there is not enough memory";
  data->max_width = data->max_height = 0;
  data->style[0] = '\0';
  data->style_append = TRUE;
  writer.own = *format;
  writer.own.write_image = _write_image;
  writer.real = format;
  writer.recipe = r;
  writer.width = writer.height = 0;

  // some kinds of files get their metadata all at once or not at all
  const gboolean all = r->metadata == TT_METADATA_ALL, at_once = r->type >= TT_AVIF;
  dt_export_metadata_t metadata =
    { .flags = at_once ? ~0 & ~DT_META_CALCULATED
             : DT_META_EXIF | DT_META_METADATA | DT_META_TAG | DT_META_HIERARCHICAL_TAG | (r->location ? DT_META_GEOTAG : 0),
      .list = NULL };
  const gboolean failed =
    dt_imageio_export(id, job->path, &writer.own, data, TRUE, scale > 1.0, scale != 1.0, scale, all, FALSE,
                      COLORS[CLAMP((int)r->color, 0, TT_FILE_COLORS - 1)], NULL, DT_INTENT_LAST, NULL, NULL, 1, 1, &metadata);
  format->free_params(format, data);
  if(failed || !writer.width) return writer.width ? "the file could not be written" : "there is not enough memory for this photo";
  return metadata_finish(job->path, r);
}

static void _deliver(void *context)
{
  _job_t *job = context;
  tt_delivered result = { .path = job->path };
  gchar *folder = g_path_get_dirname(job->path);
  if(access(job->photo, F_OK)) result.problem = "the photo’s file is not there";
  else if(access(folder, W_OK)) result.problem = errno == ENOENT ? "the folder is not there" : "the folder can’t be written to";
  else
  {
    const char *problem = NULL;
    const dt_imgid_t id = library_add(library_of(job->engine), job->photo, 0, NULL, &problem);
    result.problem = problem ? problem : _deliver_photo(job, id);
    if(!problem) dt_image_remove(id); // the next export of this photo begins from nothing
  }
  if(result.problem)
  {
    g_unlink(job->path);
    struct statfs disk;
    if(!statfs(folder, &disk) && (uint64_t)disk.f_bavail * disk.f_bsize < FULL_DISK) result.problem = "the disk is full";
  }
  else
  {
    result.width = writer.width;
    result.height = writer.height;
  }
  job->done(job->context, &result);
  g_free(folder);
  g_free(job->photo);
  g_free(job->settings);
  g_free(job->path);
  g_free(job->copyright);
  g_free(job);
}

bool tt_deliver(tt_engine *e, const char *photo, const char *settings, const tt_recipe *recipe, const char *path,
                void (*done)(void *context, const tt_delivered *result), void *context)
{
  _job_t *job = g_malloc(sizeof(_job_t));
  *job = (_job_t){ .engine = e, .photo = g_strdup(photo), .settings = g_strdup(settings), .path = g_strdup(path),
                   .copyright = g_strdup(recipe->copyright), .recipe = *recipe, .done = done, .context = context };
  job->recipe.copyright = job->copyright;
  if(engine_between(e, _deliver, job)) return true;
  g_free(job->photo);
  g_free(job->settings);
  g_free(job->path);
  g_free(job->copyright);
  g_free(job);
  return false;
}

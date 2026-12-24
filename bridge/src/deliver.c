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
#include "adjust.h"
#include "areas.h"
#include "border.h"
#include "library.h"

#include "common/colorspaces.h"
#include "common/darktable.h"
#include "common/exif.h"
#include "common/hdr-transfer.h"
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
    [TT_PROPHOTO_RGB] = DT_COLORSPACE_FILE, [TT_HDR_COLOR] = DT_COLORSPACE_PQ_REC2020 };

/* darktable's own ProPhoto RGB is linear, which other programs do not expect: with 8 bits
 * the shadows would be in steps. This one is as Kodak made it, with a gamma of 1.8. */
#define PROPHOTO "ProPhoto RGB.icc"

void deliver_profiles(const char *config_dir)
{
  gchar *folder = g_build_filename(config_dir, "color", "out", NULL), *path = g_build_filename(folder, PROPHOTO, NULL);
  if(!g_file_test(path, G_FILE_TEST_EXISTS) && !g_mkdir_with_parents(folder, 0755))
  {
    const cmsCIExyYTRIPLE primaries = { { 0.7347, 0.2653, 1.0 }, { 0.1596, 0.8404, 1.0 }, { 0.0366, 0.0001, 1.0 } };
    cmsToneCurve *gamma = cmsBuildGamma(NULL, 1.8), *curves[3] = { gamma, gamma, gamma };
    cmsHPROFILE profile = cmsCreateRGBProfile(cmsD50_xyY(), &primaries, curves);
    cmsSetProfileVersion(profile, 2.4);
    cmsSetHeaderFlags(profile, cmsEmbeddedProfileTrue);
    const struct { cmsTagSignature tag; const char *text; } words[] =
      { { cmsSigProfileDescriptionTag, "ProPhoto RGB" }, { cmsSigDeviceModelDescTag, "ProPhoto RGB" },
        { cmsSigCopyrightTag, "Public Domain" } };
    for(size_t k = 0; k < G_N_ELEMENTS(words); k++)
    {
      cmsMLU *text = cmsMLUalloc(NULL, 1);
      cmsMLUsetASCII(text, "en", "US", words[k].text);
      cmsWriteTag(profile, words[k].tag, text);
      cmsMLUfree(text);
    }
    if(!cmsSaveProfileToFile(profile, path)) g_unlink(path);
    cmsCloseProfile(profile);
    cmsFreeToneCurve(gamma);
  }
  g_free(path);
  g_free(folder);
}

static const char *_profile_file(const tt_file_color color)
{
  return color == TT_PROPHOTO_RGB ? PROPHOTO : "";
}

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

/* From sRGB to the file's own colors, for what does not come from the photo. */
typedef struct _colors_t
{
  cmsHTRANSFORM change; // NULL if they are the same
  gboolean hdr;
} _colors_t;

static gboolean _begin_colors(const tt_file_color color, _colors_t *c)
{
  *c = (_colors_t){ .hdr = color == TT_HDR_COLOR };
  if(color == TT_SRGB) return TRUE;
  // PQ's profile does not know where white is
  const dt_colorspaces_color_profile_t *from = dt_colorspaces_get_profile(DT_COLORSPACE_SRGB, "", DT_PROFILE_DIRECTION_OUT),
    *to = dt_colorspaces_get_profile(c->hdr ? DT_COLORSPACE_LIN_REC2020 : COLORS[color],
                                     _profile_file(color), DT_PROFILE_DIRECTION_OUT);
  if(from && to)
    c->change = cmsCreateTransform(from->profile, TYPE_RGBA_FLT, to->profile, TYPE_RGBA_FLT, INTENT_RELATIVE_COLORIMETRIC, 0);
  return c->change != NULL;
}

/* count pixels of 4 floats, in place */
static void _to_file(const _colors_t *c, float *rgba, const int count)
{
  if(!c->change) return;
  cmsDoTransform(c->change, rgba, rgba, count);
  for(int k = 0; k < count; k++)
    for(int i = 0; i < 3; i++)
    {
      float *v = rgba + 4 * k + i;
      *v = CLAMP(roundf(*v * 1e4f) / 1e4f, 0.0f, 1.0f); // white is not always exactly 1
      if(c->hdr) *v = dt_hdr_pq_encode(*v);
    }
}

static void _end_colors(_colors_t *c)
{
  if(c->change) cmsDeleteTransform(c->change);
}

/* what darktable hands over: 4 numbers for each pixel, of 8 or 16 bits, or floats */
static float _number(const void *pixels, const size_t at, const int bits)
{
  return bits == 8 ? ((const uint8_t *)pixels)[at] / 255.0f : bits == 16 ? ((const uint16_t *)pixels)[at] / 65535.0f
                                                                         : ((const float *)pixels)[at];
}

static void _set_number(void *pixels, const size_t at, const int bits, const float value)
{
  if(bits == 8) ((uint8_t *)pixels)[at] = roundf(CLAMP(value, 0.0f, 1.0f) * 255.0f);
  else if(bits == 16) ((uint16_t *)pixels)[at] = roundf(CLAMP(value, 0.0f, 1.0f) * 65535.0f);
  else ((float *)pixels)[at] = value;
}

static gboolean _add_watermark(const tt_recipe *r, const _colors_t *colors, void *pixels, const int width, const int height,
                               const int bits)
{
  tt_stamp stamp = { 0 };
  r->watermark(r->watermark_context, width, height, &stamp);
  if(!stamp.pixels) return TRUE;
  float *row = g_try_malloc(sizeof(float) * 4 * stamp.width);
  for(int y = MAX(0, -stamp.y); row && y < stamp.height && y + stamp.y < height; y++)
  {
    const uint8_t *in = (const uint8_t *)stamp.pixels + (size_t)4 * stamp.width * y;
    for(int k = 0; k < stamp.width; k++)
      for(int i = 0; i < 3; i++) row[4 * k + i] = in[4 * k + 3] ? MIN(1.0f, (float)in[4 * k + i] / in[4 * k + 3]) : 0.0f;
    _to_file(colors, row, stamp.width);
    for(int x = MAX(0, -stamp.x); x < stamp.width && x + stamp.x < width; x++)
    {
      const float cover = in[4 * x + 3] / 255.0f;
      const size_t at = 4 * ((size_t)width * (y + stamp.y) + x + stamp.x);
      for(int i = 0; i < 3 && cover > 0.0f; i++)
        _set_number(pixels, at + i, bits, _number(pixels, at + i, bits) * (1.0f - cover) + row[4 * x + i] * cover);
    }
  }
  const gboolean good = row != NULL;
  g_free(row);
  free(stamp.pixels);
  return good;
}

/* darktable's module writes the file. This one stands before it, to add what is not part of
 * the photo, and to give it only the metadata that the recipe wants. There is one export at
 * a time. */
static struct
{
  dt_imageio_module_format_t own;
  const dt_imageio_module_format_t *real;
  const tt_recipe *recipe;
  tt_layout layout;
  int width, height; // of the finished picture, 0 if it did not get this far
} writer;

static int _write_image(dt_imageio_module_data_t *data, const char *path, const void *pixels,
                        dt_colorspaces_color_profile_type_t type, const char *profile, void *exif, int length,
                        dt_imgid_t id, int number, int total, struct dt_dev_pixelpipe_t *pipe, const gboolean masks)
{
  const tt_recipe *r = writer.recipe;
  const int bits = writer.real->bpp(data);
  void *whole = NULL;
  if(r->watermark || r->border != TT_NO_BORDER)
  {
    _colors_t colors;
    gboolean good = _begin_colors(r->color, &colors);
    // the picture is not used for anything else after this
    if(good && r->watermark) good = _add_watermark(r, &colors, (void *)pixels, data->width, data->height, bits);
    if(good && r->border != TT_NO_BORDER)
    {
      float color[4] = { r->border_color[0], r->border_color[1], r->border_color[2], 0.0f }, one[4] = { 0.0f };
      _to_file(&colors, color, 1);
      for(int i = 0; i < 3; i++) _set_number(one, i, bits, color[i]);
      whole = border_around(pixels, data->width, data->height, bits == 8 ? 4 : bits == 16 ? 8 : 16, one, &writer.layout);
      good = whole != NULL;
      data->width = good ? writer.layout.width : data->width;
      data->height = good ? writer.layout.height : data->height;
    }
    _end_colors(&colors);
    if(!good) return 1;
  }
  int left = 0;
  uint8_t *wanted = metadata_filter(exif, length, r, data->width, data->height, &left);
  writer.width = data->width;
  writer.height = data->height;
  const int failed = writer.real->write_image(data, path, whole ? whole : pixels, type, profile, wanted, left, id, number, total, pipe, masks);
  free(wanted);
  free(whole);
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

/* A tone curve ends at white in the photo's own edits, and higher up only in what the view
 * gets while it shows HDR. So make them again, as the view does, for a file that goes above
 * white. controls: what _write_controls() has written. */
static const char *_edits_for_hdr(const dt_imgid_t id, const char *controls)
{
  static const char *const failed = "the photo’s edits could not be read";
  gchar *text = NULL;
  if(!g_file_test(controls, G_FILE_TEST_EXISTS)) return NULL; // there are none
  if(!g_file_get_contents(controls, &text, NULL, NULL)) return failed;
  char *values = strchr(text, '\n');
  sqlite3 *db = dt_database_get(darktable.db);
  sqlite3_stmt *stmt = NULL;
  gboolean good = values != NULL;
  if(good)
  {
    *values++ = '\0';
    g_strchomp(values);
    sqlite3_exec(db, "CREATE TABLE IF NOT EXISTS main.timor_edits (imgid INTEGER PRIMARY KEY, basis INTEGER NOT NULL,"
                 " controls TEXT NOT NULL)", NULL, NULL, NULL);
    good = sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO main.timor_edits (imgid, basis, controls) VALUES (?1, ?2, ?3)",
                              -1, &stmt, NULL) == SQLITE_OK;
  }
  if(good)
  {
    sqlite3_bind_int(stmt, 1, id);
    sqlite3_bind_int(stmt, 2, atoi(text));
    sqlite3_bind_text(stmt, 3, values, -1, SQLITE_STATIC);
    good = sqlite3_step(stmt) == SQLITE_DONE;
  }
  sqlite3_finalize(stmt);
  g_free(text);
  if(!good) return failed;

  // as the bridge opens a photo for the view
  dt_develop_t *dev = g_malloc0(sizeof(dt_develop_t)), *const before = darktable.develop;
  dt_dev_init(dev, TRUE);
  dev->gui_attached = FALSE;
  dev->full.dev = dev;
  darktable.develop = dev;
  dt_dev_load_image(dev, id);
  adjust_t *a = adjust_begin(dev);
  adjust_view(a, TRUE, -1, FALSE);
  adjust_apply(a, adjust_stored(a), areas_stored(adjust_areas(a)));
  if(adjust_scale(a) != 1.0f) adjust_write_as_shown(a);
  darktable.develop = before;
  adjust_end(a);
  dt_dev_cleanup(dev);
  g_free(dev);
  return NULL;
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
  if(job->settings && r->color == TT_HDR_COLOR)
  {
    // ID.edit is next to ID.xmp
    const char *ending = strrchr(job->settings, '.');
    gchar *controls = g_strdup_printf("%.*s.edit", ending ? (int)(ending - job->settings) : (int)strlen(job->settings), job->settings);
    const char *problem = _edits_for_hdr(id, controls);
    g_free(controls);
    if(problem) return problem;
  }

  int width = 0, height = 0;
  dt_image_get_final_size(id, &width, &height);
  if(width < 1 || height < 1) return "the photo’s size is not known";
  writer.layout = tt_lay_out(r, width, height);
  const double scale = writer.layout.scale;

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
  const tt_file_color color = CLAMP((int)r->color, 0, TT_FILE_COLORS - 1);
  const gboolean failed =
    dt_imageio_export(id, job->path, &writer.own, data, TRUE, scale > 1.0, scale != 1.0, scale, all, FALSE,
                      COLORS[color], _profile_file(color), DT_INTENT_LAST, NULL, NULL, 1, 1, &metadata);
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

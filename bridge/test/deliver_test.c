/*
    Makes files as Export does, for deliver-test.sh.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* deliver_test ENGINE_DIR DATA_DIR command...
 *
 *   freeze "exposure=0.5 contrast=30" PHOTO FOLDER OUT.tif   the edits as an export gets them, and
 *                 the picture as the engine exports it by itself, with 16 bits and sRGB. area=-2
 *                 is an area with that exposure, round and in the middle of the photo
 *   deliver PHOTO SETTINGS|- OUT "RECIPE"   one file; tells its size, or what went wrong
 *
 * A recipe is made of type=jpeg|tiff|png|avif|heif|jpegxl bits=16 quality=90 long=2048 short=1000
 * within=1080x1350 percent=50 enlarge color=srgb|p3|adobe|prophoto|hdr metadata=all|copyright|none
 * location copyright=NAME even=5 shape=4:5 margin=2 turn border=ff0000 mark=ff0000 (a square, half
 * covering, 100 pixels wide and 40 and 20 from the top left). deliver-test.sh uses this and looks at the files.
 */

#include "helpers.h"

#include <libproc.h>

static int failed_edits = -1;
static void on_frozen(void *c, int32_t failed) { failed_edits = failed; }
static void on_saved(void *c, const char *path, const char *error)
{
  if(error) { failures++; printf("%s: %s\n", path, error); }
}

static void freeze_edits(const char *text, const char *path, const char *folder, const char *out)
{
  if(!open_photo(path)) { failures++; return; }
  tt_adjust a = strcmp(text, "stored") ? photo.start : photo.adjust;
  tt_area area = { .id = 1, .on = true, .name = "Middle", .opacity = 100, .mask_count = 1, .adjust = photo.start,
                   .masks = { { .kind = TT_RADIAL, .values = { 0.5, 0.333, 0.2, 0.2 } } } };
  bool has_area = false;
  char *copy = strdup(text), *rest = copy, *word;
  while((word = strsep(&rest, " ")))
  {
    char *is = strchr(word, '=');
    if(!is) continue;
    *is++ = 0;
    if(!strcmp(word, "area")) { has_area = true; area.adjust.values[TT_EXPOSURE] = atof(is); }
    for(int c = 0; c < TT_CONTROLS; c++) if(!strcmp(word, tt_control_name(c, NULL, NULL))) a.values[c] = atof(is);
  }
  free(copy);
  // without waiting for them to be stored
  tt_set_adjust(e, photo.id, &a);
  tt_set_areas(e, photo.id, &area, has_area);
  if(!tt_freeze(e, &photo.id, 1, folder, on_frozen, NULL)) { failures++; printf("not frozen\n"); }
  tt_wait(e);
  if(failed_edits) { failures++; printf("%d edits could not be written\n", failed_edits); }
  tt_export(e, out);
  tt_wait(e);
  tt_close(e);
  tt_wait(e);
  printf("frozen %d\n", photo.id);
}

static uint32_t mark_color;
static void on_watermark(void *c, int32_t width, int32_t height, tt_stamp *stamp)
{
  *stamp = (tt_stamp){ .pixels = malloc(100 * 100 * 4), .width = 100, .height = 100, .x = 40, .y = 20 };
  uint8_t *p = stamp->pixels;
  for(int k = 0; k < 100 * 100; k++, p += 4)
  {
    for(int i = 0; i < 3; i++) p[i] = (mark_color >> (16 - 8 * i) & 255) * 128 / 255;
    p[3] = 128;
  }
}

static bool parse(char *text, tt_recipe *r)
{
  static const char *const types[] = { "jpeg", "tiff", "png", "avif", "heif", "jpegxl" };
  static const char *const colors[] = { "srgb", "p3", "adobe", "prophoto", "hdr" };
  static const char *const metadata[] = { "all", "copyright", "none" };
  *r = (tt_recipe){ .bits = 8, .quality = 90 };
  char *word;
  while((word = strsep(&text, " ")))
  {
    if(!*word) continue;
    char *is = strchr(word, '=');
    if(is) *is++ = 0; else is = "";
    bool known = true;
    if(!strcmp(word, "bits")) r->bits = atoi(is);
    else if(!strcmp(word, "quality")) r->quality = atoi(is);
    else if(!strcmp(word, "long")) { r->size = TT_LONG_EDGE; r->width = atoi(is); }
    else if(!strcmp(word, "short")) { r->size = TT_SHORT_EDGE; r->width = atoi(is); }
    else if(!strcmp(word, "within")) { r->size = TT_FIT_WITHIN; known = sscanf(is, "%dx%d", &r->width, &r->height) == 2; }
    else if(!strcmp(word, "percent")) { r->size = TT_PERCENT; r->percent = atof(is); }
    else if(!strcmp(word, "enlarge")) r->enlarge = true;
    else if(!strcmp(word, "even")) { r->border = TT_EVEN_BORDER; r->border_width = atof(is); }
    else if(!strcmp(word, "shape")) { r->border = TT_SHAPED_BORDER; known = sscanf(is, "%f:%f", &r->shape_width, &r->shape_height) == 2; }
    else if(!strcmp(word, "margin")) r->border_width = atof(is);
    else if(!strcmp(word, "turn")) r->turn = true;
    else if(!strcmp(word, "border"))
      for(int i = 0; i < 3; i++) r->border_color[i] = (strtoul(is, NULL, 16) >> (16 - 8 * i) & 255) / 255.0f;
    else if(!strcmp(word, "mark")) { mark_color = strtoul(is, NULL, 16); r->watermark = on_watermark; }
    else if(!strcmp(word, "location")) r->location = true;
    else if(!strcmp(word, "copyright")) r->copyright = is;
    else
    {
      known = false;
      if(!strcmp(word, "type")) for(int k = 0; k < 6; k++) if(!strcmp(is, types[k])) { r->type = k; known = true; }
      if(!strcmp(word, "color")) for(int k = 0; k < 5; k++) if(!strcmp(is, colors[k])) { r->color = k; known = true; }
      if(!strcmp(word, "metadata")) for(int k = 0; k < 3; k++) if(!strcmp(is, metadata[k])) { r->metadata = k; known = true; }
    }
    if(!known) { printf("what is %s?\n", word); return false; }
  }
  return true;
}

static double begun;
static void on_delivered(void *c, const tt_delivered *result)
{
  struct rusage_info_v4 info = { 0 };
  proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&info);
  if(result->problem) printf("%s problem: %s\n", result->path, result->problem);
  else printf("%s %d x %d in %.0f ms, %.0f MB at most so far\n", result->path, result->width, result->height,
              now_ms() - begun, info.ri_lifetime_max_phys_footprint / 1048576.0);
}

int main(int argc, char **argv)
{
  if(argc < 4) return 2;
  setlinebuf(stdout);
  char config[1024], cache[1024];
  snprintf(config, sizeof(config), "%s/config", argv[2]);
  snprintf(cache, sizeof(cache), "%s/cache", argv[2]);
  const char *options[] = { "--conf", "plugins/imageio/format/tiff/bpp=16", NULL };
  const tt_config settings = { .engine_dir = argv[1], .config_dir = config, .cache_dir = cache, .options = options,
                               .library = getenv("LIBRARY") ?: ":memory:" };
  const tt_callbacks callbacks = { .started = on_started, .opened = on_opened, .saved = on_saved, .adjusted = on_adjusted };
  e = tt_start(&settings, &callbacks, NULL);
  if(!e) return 2;
  tt_wait(e);
  if(!strcmp(argv[3], "types"))
    for(tt_file_type t = 0; t < TT_FILE_TYPES; t++) printf("%d", tt_can_write(e, t));
  for(int k = 3; k < argc; k++)
  {
    if(!strcmp(argv[k], "types")) printf("\n");
    else if(!strcmp(argv[k], "freeze") && k + 4 < argc) { freeze_edits(argv[k + 1], argv[k + 2], argv[k + 3], argv[k + 4]); k += 4; }
    else if(!strcmp(argv[k], "deliver") && k + 4 < argc)
    {
      tt_recipe r;
      if(!parse(argv[k + 4], &r)) return 2;
      begun = now_ms();
      if(!tt_deliver(e, argv[k + 1], strcmp(argv[k + 2], "-") ? argv[k + 2] : NULL, &r, argv[k + 3], on_delivered, NULL)) return 2;
      tt_wait(e);
      k += 4;
    }
    else { printf("what is %s?\n", argv[k]); failures++; }
  }
  tt_stop(e);
  return failures > 0;
}

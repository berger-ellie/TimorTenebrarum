/*
    Test program for the Timor bridge's curves and point colors. Uses only its public header.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/
/* finish_test ENGINE_DIR DATA_DIR WORK_DIR [-v] suite...
 *
 *   look "VALUES" PHOTO OUT.half   one picture as the view gets it, VALUES as in the library and
 *                 "lut=FILE". VIEW="WIDTH HEIGHT ZOOM X Y" in the environment: which part
 *   screen PHOTO [VALUES]   whether the view at 100 % is the same as the export, with each control at a strong
 *                 setting or only with VALUES; and how long the export takes and how much memory
 */

#include "helpers.h"

#include <fcntl.h>
#include <libproc.h>
#include <sys/mman.h>

static bool values_from(const char *text, tt_adjust *a)
{
  char *copy = strdup(text), *rest = copy, *word;
  bool good = true;
  while((word = strsep(&rest, " ")))
  {
    char *is = strchr(word, '=');
    if(!*word) continue;
    bool known = false;
    if(is) *is++ = 0;
    for(int c = 0; is && c < TT_CONTROLS; c++)
      if(!strcmp(word, tt_control_name(c, NULL, NULL))) { a->values[c] = atof(is); known = true; }
    if(is && !strcmp(word, "lut"))
    {
      const char *problem = tt_add_lut(e, is, a->lut);
      if(problem) printf("%s: %s\n", is, problem);
      known = !problem;
    }
    if(!known) { printf("what is %s?\n", word); good = false; }
  }
  free(copy);
  return good;
}

static void look_at(const char *text, const char *path, const char *out)
{
  if(!open_photo(path)) { failures++; return; }
  tt_adjust a = photo.start;
  if(!values_from(text, &a)) failures++;
  set(&a);
  FILE *f = fopen(out, "wb");
  if(!f) { failures++; return; }
  fwrite(&(int32_t[]){ last->width, last->height }, sizeof(int32_t), 2, f);
  for(int y = 0; y < last->height; y++)
    fwrite((const char *)last->pixels + y * last->bytes_per_row, 8, last->width, f);
  fclose(f);
}

/* -------------------------------------------------------- view and export */

static double footprint(void) // in MB
{
  struct rusage_info_v4 info = { 0 };
  proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&info);
  return info.ri_phys_footprint / 1048576.0;
}

static volatile bool watching;
static double highest;
static void *watch(void *x)
{
  while(watching) { highest = fmax(highest, footprint()); usleep(2000); }
  return NULL;
}

static float encoded(const float v)
{
  const float c = fminf(fmaxf(v, 0.0f), 1.0f);
  return 255.0f * (c <= 0.0031308f ? 12.92f * c : 1.055f * powf(c, 1 / 2.4f) - 0.055f);
}

static int by_value(const void *a, const void *b)
{
  const float x = *(const float *)a, y = *(const float *)b;
  return (x > y) - (x < y);
}

static int RIM = 16;
/* How far the last picture is from the export, in the 256 steps of an ordinary picture:
 * what 999 of 1000 pixels stay under, first without a rim of the view and then in the rim */
static void against(const float *file, const int width, const int height, float inside[2], float *rim)
{
  float *d[2] = { malloc(sizeof(float) * last->width * last->height), malloc(sizeof(float) * last->width * last->height) };
  size_t n[2] = { 0, 0 };
  for(int y = 0; y < last->height; y++)
  {
    const __fp16 *p = (const __fp16 *)((const char *)last->pixels + (size_t)y * last->bytes_per_row);
    for(int x = 0; x < last->width; x++, p += 4)
    {
      const int at_x = x + last->left, at_y = y + last->top;
      if(at_x < 0 || at_y < 0 || at_x >= width || at_y >= height) continue;
      const float *q = file + 3 * ((size_t)(height - 1 - at_y) * width + at_x);
      const float rgb[3] = { 1.660491f * p[0] - 0.587641f * p[1] - 0.072850f * p[2],
                            -0.124550f * p[0] + 1.132900f * p[1] - 0.008349f * p[2],
                            -0.018151f * p[0] - 0.100579f * p[1] + 1.118730f * p[2] };
      float most = 0;
      for(int c = 0; c < 3; c++) most = fmaxf(most, fabsf(encoded(rgb[c]) - 255.0f * fminf(fmaxf(q[c], 0.0f), 1.0f)));
      const bool in = x >= RIM && y >= RIM && x < last->width - RIM && y < last->height - RIM;
      d[!in][n[!in]++] = most;
    }
  }
  for(int k = 0; k < 2; k++) qsort(d[k], n[k], sizeof(float), by_value);
  inside[0] = fmaxf(inside[0], n[0] ? d[0][n[0] / 2] : 0);
  inside[1] = fmaxf(inside[1], n[0] ? d[0][n[0] - 1 - n[0] / 1000] : 0);
  *rim = fmaxf(*rim, n[1] ? d[1][n[1] - 1 - n[1] / 1000] : 0);
  free(d[0]);
  free(d[1]);
}

static void screen_at(const char *text)
{
  tt_adjust a = photo.start;
  if(!values_from(text, &a)) failures++;
  tt_set_view(e, &(tt_view){ 1500, 1000, 0, 0.5, 0.5 });
  set(&a);
  char path[1100];
  snprintf(path, sizeof(path), "%s/screen.pfm", work);
  unlink(path);
  pthread_t thread;
  watching = true;
  highest = 0;
  pthread_create(&thread, NULL, watch, NULL);
  const double before = footprint(), start = now_ms();
  tt_export(e, path);
  tt_wait(e);
  const double took = now_ms() - start;
  watching = false;
  pthread_join(thread, NULL);

  const int f = open(path, O_RDONLY);
  const off_t size = f >= 0 ? lseek(f, 0, SEEK_END) : 0;
  const char *content = size > 0 ? mmap(NULL, size, PROT_READ, MAP_PRIVATE, f, 0) : NULL;
  int width = 0, height = 0;
  if(f >= 0) close(f);
  if(!content || sscanf(content, "PF %d %d", &width, &height) != 2) { failures++; printf("  WRONG  no export\n"); return; }
  const float *file = (const float *)(content + size - (off_t)width * height * 12);
  float inside[2] = { 0, 0 }, rim = 0;
  static const float places[][2] = { { 0.5, 0.5 }, { 0.2, 0.3 }, { 0.8, 0.75 } };
  for(int k = 0; k < 3; k++)
  {
    tt_set_view(e, &(tt_view){ 1500, 1000, 1, places[k][0], places[k][1] });
    tt_wait(e);
    against(file, width, height, inside, &rim);
  }
  munmap((void *)content, size);
  unlink(path);
  CHECK(inside[1] <= 2.0f, "%s: %.2f steps away", text, inside[1]);
  printf("  %-50s half under %.2f, 999 of 1000 under %5.2f, at the rim %5.2f steps; export %4.1f s, memory %4.0f to %4.0f MB\n",
         text[0] ? text : "nothing", inside[0], inside[1], rim, took / 1000, before, highest);
}

static void screen(const char *path, const char *text)
{
  if(!open_photo(path)) { failures++; return; }
  printf("%s, %s\n", photo.camera, text ? text : "the view at 100 % against the export");
  static const char *const all[] = { "", "texture=100", "texture=-100", "clarity=100", "clarity=-100", "dehaze=60", "dehaze=-60",
    "noise=100", "sharpness=100", "grain=50", "vignette=80",
    "texture=40 clarity=30 dehaze=30 noise=50 sharpness=50 grain=30 vignette=30" };
  if(text) screen_at(text);
  else for(size_t k = 0; k < sizeof(all) / sizeof(all[0]); k++) screen_at(all[k]);
}

static void on_saved(void *c, const char *path, const char *error)
{
  if(error) { failures++; printf("  WRONG  %s: %s\n", path, error); }
}

int main(int argc, char **argv)
{
  if(argc < 5) return 2;
  setlinebuf(stdout);
  char config[1024], cache[1024];
  const char *headroom = getenv("HEADROOM"), *part = getenv("VIEW");
  snprintf(config, sizeof(config), "%s/config", argv[2]);
  snprintf(cache, sizeof(cache), "%s/cache", argv[2]);
  snprintf(work, sizeof(work), "%s", argv[3]);
  const char *options[] = { "--conf", "plugins/imageio/format/tiff/bpp=32", getenv("DEBUG") ? "-d" : NULL, getenv("DEBUG"), NULL };
  const tt_config settings = { .engine_dir = argv[1], .config_dir = config, .cache_dir = cache, .options = options,
                               .library = ":memory:" };
  const tt_callbacks callbacks = { .started = on_started, .opened = on_opened, .frame = on_frame, .saved = on_saved,
                                   .adjusted = on_adjusted, .white = on_white };
  e = tt_start(&settings, &callbacks, NULL);
  if(!e) return 2;
  tt_view view = { 1500, 1000, 0, 0.5, 0.5 };
  if(part) sscanf(part, "%d %d %f %f %f", &view.width, &view.height, &view.zoom, &view.center_x, &view.center_y);
  if(getenv("RIM")) RIM = atoi(getenv("RIM"));
  tt_set_headroom(e, headroom ? atof(headroom) : 1);
  tt_set_view(e, &view);
  tt_wait(e);
  for(int k = 4; k < argc; k++)
  {
    if(!strcmp(argv[k], "-v")) verbose = true;
    else if(!strcmp(argv[k], "look") && k + 3 < argc) { look_at(argv[k + 1], argv[k + 2], argv[k + 3]); k += 3; }
    else if(!strcmp(argv[k], "screen") && k + 1 < argc)
    {
      const bool own = k + 2 < argc && strchr(argv[k + 2], '=');
      screen(argv[k + 1], own ? argv[k + 2] : NULL);
      k += 1 + own;
    }
    else { printf("unknown suite %s\n", argv[k]); failures++; }
  }
  tt_frame_release(last);
  tt_stop(e);
  printf("%d checks, %d wrong\n", checks, failures);
  return failures > 0;
}

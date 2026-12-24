/*
    Compares what the bridge marks as too bright or too dark with darktable's own warning.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* clipping_test ENGINE_DIR DATA_DIR WORK_DIR [-v] PHOTO...
 *
 * Has to run twice. With TIMOR_CLIPPING=1 in the environment darktable paints its warning
 * into the view, red and blue, and the pictures go to WORK_DIR. Without it they are made again,
 * and each pixel has to be marked just as it was painted. The second time it also looks at HDR,
 * where darktable's warning is about white and ours about the end of the range.
 */

#include "helpers.h"

#include <stdint.h>

static const char *names[] = { "as opened", "2 stops brighter", "4 stops darker", "strong colors", "AgX, more contrast", "whites up, blacks down",
                               "2 stops brighter, 100 %" };
#define WAYS 7

static tt_adjust way(const tt_adjust *start, const int k)
{
  tt_adjust a = *start;
  float *v = a.values;
  if(k == 1 || k == 6) v[TT_EXPOSURE] += 2;
  if(k == 2) v[TT_EXPOSURE] -= 4;
  if(k == 3) { v[TT_COLOR] = 1; v[TT_SATURATION] = 80; v[TT_EXPOSURE] += 1; }
  if(k == 4) { v[TT_TONE] = TT_AGX; v[TT_CONTRAST] = 70; v[TT_EXPOSURE] += 1.5; }
  if(k == 5) { v[TT_WHITES] = 100; v[TT_BLACKS] = -100; }
  return a;
}

static const __fp16 *row(const tt_frame *f, const int y)
{
  return (const __fp16 *)((const char *)f->pixels + y * f->bytes_per_row);
}

static bool near(const __fp16 *p, const float r, const float g, const float b)
{
  return fabsf(p[0] - r) < 2e-3f && fabsf(p[1] - g) < 2e-3f && fabsf(p[2] - b) < 2e-3f;
}

static void compare(const char *name, const char *path)
{
  FILE *f = fopen(path, "rb");
  int size[2] = { 0, 0 };
  if(!f || fread(size, sizeof(size), 1, f) != 1 || size[0] != last->width || size[1] != last->height)
  {
    CHECK(false, "%s: no picture of the same size with darktable's warning", name);
    if(f) fclose(f);
    return;
  }
  __fp16 *line = malloc(8 * size[0]);
  size_t bright = 0, dark = 0, wrong[3] = { 0 };
  for(int y = 0; y < size[1] && fread(line, 8, size[0], f) == (size_t)size[0]; y++)
    for(int x = 0; x < size[0]; x++)
    {
      const __fp16 *ours = row(last, y) + 4 * x, *theirs = line + 4 * x;
      // red and blue of sRGB
      const int mark = near(theirs, 0.6274f, 0.0691f, 0.0164f) ? 2 : near(theirs, 0.0433f, 0.0114f, 0.8956f) ? 0 : 1;
      bright += mark == 2;
      dark += mark == 0;
      if(mark != ours[3] && !(fabsf(ours[0] - theirs[0]) < 2e-3f && fabsf(ours[2] - theirs[2]) < 2e-3f)) wrong[mark]++;
      else if(mark == 1 && ours[3] != 1) wrong[1]++;
    }
  free(line);
  fclose(f);
  const double all = (double)size[0] * size[1];
  CHECK(wrong[0] + wrong[1] + wrong[2] <= 1e-4 * all, "%s: darktable marks %.3f %% bright and %.3f %% dark; not marked by us %zu and %zu pixels, only by us %zu",
        name, 100 * bright / all, 100 * dark / all, wrong[2], wrong[0], wrong[1]);
}

/* the share of pixels that have red, green or blue as bright as this */
static double as_bright_as(const float limit)
{
  size_t count = 0;
  for(int y = 0; y < last->height; y++)
    for(int x = 0; x < last->width; x++)
    {
      const __fp16 *p = row(last, y) + 4 * x;
      count += fmaxf(p[0], fmaxf(p[1], p[2])) >= limit;
    }
  return (double)count / last->width / last->height;
}

static void in_hdr(void)
{
  double bright, dark, before, before_dark;
  tt_adjust a = way(&photo.start, 1);
  a.values[TT_EXPOSURE] += 2; // so that there is something
  set(&a);
  a.values[TT_HDR] = 1;
  for(int tone = 0; tone < 4; tone++)
  {
    a.values[TT_TONE] = tone < 3 ? TT_SMOOTH + tone : TT_AS_IN_FILE;
    for(float top = 1.5f; top <= 16.0f; top *= 2)
    {
      tt_set_headroom(e, top);
      set(&a);
      float most;
      double above;
      tt_frame_brightness(last, &most, &above);
      tt_frame_clipped(last, &bright, &dark);
      // Smooth and AgX go as far as the screen, at most to 1000 nits, Filmic to white, and a file's own colors
      // further than this. White is 203 nits. Just under it, a pixel's 16 bits have no value.
      const float end = tone == 1 ? 1 : fminf(top, 1000.0f / 203.0f);
      if(tone < 3)
        CHECK(fabs(bright - as_bright_as(0.9997f * end)) < 0.002, "tone %d up to %.1f: %.3f %% marked, %.3f %% as bright as it gets", tone + 1, top,
              100 * bright, 100 * as_bright_as(0.9997f * end));
      if(tone == 1) CHECK(most <= 1.001f, "Filmic ends at white: %.3f", most);
      printf("  HDR, tone %d, up to %4.1f: brightest %.3f, above white %.2f %%, marked %.3f %% bright, %.3f %% dark\n", tone + 1, top, most,
             100 * above, 100 * bright, 100 * dark);
    }
  }
  tt_set_headroom(e, 1);
  a.values[TT_HDR] = 0;
  for(int tone = 0; tone < 3; tone++)
  {
    a.values[TT_TONE] = TT_SMOOTH + tone;
    set(&a);
    tt_frame_clipped(last, &before, &before_dark);
    // 254.5 of 255 in sRGB is 0.9955 of white
    printf("  SDR, tone %d: %.3f %% marked bright, %.3f %% dark; white in 8 bits %.3f %%\n", tone + 1, 100 * before, 100 * before_dark,
           100 * as_bright_as(0.9955f));
  }
}

int main(int count, char **words)
{
  if(count < 5) { printf("clipping_test ENGINE_DIR DATA_DIR WORK_DIR [-v] PHOTO..., see the source\n"); return 2; }
  setlinebuf(stdout);
  const bool writes = getenv("TIMOR_CLIPPING") != NULL;
  int k = 4;
  if(!strcmp(words[k], "-v")) { verbose = true; k++; }
  char config[1100], cache[1100], library[1100], path[1200];
  snprintf(config, sizeof(config), "%s/config", words[2]);
  snprintf(cache, sizeof(cache), "%s/cache", words[2]);
  snprintf(library, sizeof(library), "%s/library.db", words[2]);
  const tt_config where = { .engine_dir = words[1], .config_dir = config, .cache_dir = cache, .library = library };
  const tt_callbacks callbacks = { .started = on_started, .opened = on_opened, .frame = on_frame, .adjusted = on_adjusted, .white = on_white };
  e = tt_start(&where, &callbacks, NULL);
  if(!e) { printf("no engine\n"); return 2; }
  tt_set_view(e, &(tt_view){ 1800, 1200, 0, 0.5, 0.5 });
  tt_wait(e);
  for(int number = 0; k < count; k++, number++)
  {
    if(!open_photo(words[k])) { CHECK(false, "%d: not opened", number); continue; }
    printf("photo %d\n", number + 1);
    for(int w = 0; w < WAYS; w++)
    {
      const tt_adjust a = way(&photo.start, w);
      tt_set_view(e, &(tt_view){ 1800, 1200, w == 6 ? 1 : 0, 0.5, 0.5 });
      set(&a);
      snprintf(path, sizeof(path), "%s/clipping-%d-%d", words[3], number, w);
      if(!writes) { compare(names[w], path); continue; }
      FILE *f = fopen(path, "wb");
      if(!f) { printf("cannot write %s\n", path); return 2; }
      fwrite((int[]){ last->width, last->height }, sizeof(int), 2, f);
      for(int y = 0; y < last->height; y++) fwrite(row(last, y), 8, last->width, f);
      fclose(f);
    }
    tt_set_view(e, &(tt_view){ 1800, 1200, 0, 0.5, 0.5 });
    if(!writes) in_hdr();
    set(&photo.start);
  }
  tt_stop(e);
  printf("clipping: %d of %d wrong\n", failures, checks);
  return failures != 0;
}

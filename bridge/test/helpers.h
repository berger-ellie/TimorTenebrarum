/*
    What the Timor bridge's test programs for adjustments share.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

#include "timor_bridge.h"

#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static tt_engine *e;
static tt_frame *last;
static tt_photo photo;
static bool opened, verbose;
static int failures, checks, stored, edited = -1;
static struct { int answers; bool found; float temperature, tint; } white;
static char work[1024];

#define CHECK(condition, ...)                                                      \
  do                                                                               \
  {                                                                                \
    checks++;                                                                      \
    if(!(condition)) { failures++; printf("  WRONG  "); printf(__VA_ARGS__); printf("\n"); } \
    else if(verbose) { printf("  ok     "); printf(__VA_ARGS__); printf("\n"); }   \
  } while(0)

static double now_ms(void)
{
  return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6;
}

static void on_started(void *c, const char *error)
{
  if(error) { printf("%s\n", error); exit(2); }
}

static void on_opened(void *c, const tt_photo *p, const char *error)
{
  opened = p != NULL;
  if(p) photo = *p; else printf("opened: %s\n", error);
}

static double render_ms[4096]; // of all frames
static int renders;

static void on_frame(void *c, tt_frame *f)
{
  render_ms[renders++ % 4096] = f->render_ms;
  pthread_mutex_lock(&lock);
  tt_frame_release(last);
  last = f;
  pthread_mutex_unlock(&lock);
}

static void on_adjusted(void *c, int32_t id, bool is_edited, const char *error)
{
  stored++;
  edited = is_edited;
  if(error) { failures++; printf("  WRONG  storing: %s\n", error); }
}

static void on_white(void *c, int32_t id, bool found, float temperature, float tint)
{
  white.answers++;
  white.found = found;
  white.temperature = temperature;
  white.tint = tint;
}

static bool open_photo(const char *path)
{
  opened = false;
  tt_open(e, path);
  tt_wait(e);
  return opened;
}

static void set(const tt_adjust *a)
{
  if(!tt_set_adjust(e, photo.id, a)) { failures++; printf("  WRONG  the photo is not open\n"); }
  tt_wait(e);
}

/* a place in the last picture, from 0 to 1 */
static void look(const float x, const float y, float rgb[3])
{
  const int column = fmin(last->width - 1, x * last->width), row = fmin(last->height - 1, y * last->height);
  const __fp16 *p = (const __fp16 *)((const char *)last->pixels + row * last->bytes_per_row) + 4 * column;
  for(int c = 0; c < 3; c++) rgb[c] = p[c];
}

/* the same size and all pixels closer than this; returns the largest difference */
static double difference(const tt_frame *a, const tt_frame *b, double *mean)
{
  if(a->width != b->width || a->height != b->height)
  {
    if(mean) *mean = INFINITY;
    return INFINITY;
  }
  double most = 0, sum = 0;
  for(int y = 0; y < a->height; y++)
  {
    const __fp16 *p = (const __fp16 *)((const char *)a->pixels + y * a->bytes_per_row);
    const __fp16 *q = (const __fp16 *)((const char *)b->pixels + y * b->bytes_per_row);
    for(int x = 0; x < a->width * 4; x++)
    {
      if(x % 4 == 3) continue; // the marks for clipping
      const double d = fabs((double)p[x] - q[x]);
      most = fmax(most, d);
      sum += d;
    }
  }
  if(mean) *mean = sum / (3.0 * a->width * a->height);
  return most;
}

static void write_pfm(const char *path, const int width, const int height,
                      void (*color)(int x, int y, float rgb[3]))
{
  FILE *f = fopen(path, "wb");
  float *line = malloc(width * 3 * sizeof(float));
  fprintf(f, "PF\n%d %d\n-1.0\n", width, height);
  for(int y = height - 1; y >= 0; y--) // from the bottom
  {
    for(int x = 0; x < width; x++) color(x, y, line + 3 * x);
    fwrite(line, sizeof(float), width * 3, f);
  }
  free(line);
  fclose(f);
}

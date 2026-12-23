/*
    Test program for the Timor bridge. Uses only its public header.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* bridge_test ENGINE_DIR DATA_DIR gpu|cpu [-o darktable-option]... command...
 *
 *   open FILE             view W H ZOOM CX CY      edit FILE
 *   set MODULE PARAM V    get MODULE PARAM         headroom H
 *   steps N               N slider steps, each waits for its picture
 *   drag N MS             N slider values, one every MS, as a hand would
 *   focus MODULE          slide MODULE PARAM FROM TO N    steps of any setting
 *   fails COMMAND …       the next command has to fail
 *   dump FILE             the last picture: width, height, then half floats
 *   bright                highest value and share above white
 *   export FILE           settings FILE            sleep MS
 *   memory                now, and the highest since the last time
 *   regions               what kinds of memory the process uses now
 */

#include "timor_bridge.h"

#include <libproc.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define MAX_CHANGES 100000

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static tt_frame *last;
static double asked[MAX_CHANGES];
static double waits[MAX_CHANGES], renders[MAX_CHANGES];
static int shown, shown_reduced, failed;
static double full_at, highest_mb;

static double now_ms(void)
{
  return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6;
}

static double footprint_mb(void)
{
  struct rusage_info_v4 ri = { 0 };
  proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&ri);
  return ri.ri_phys_footprint / 1048576.0;
}

/* own memory by kind, as Apple's tools name it; needs no permission */
static void regions(void)
{
  double used[256] = { 0 };
  mach_vm_address_t address = 0;
  mach_vm_size_t size = 0;
  natural_t depth = 0;
  for(;;)
  {
    struct vm_region_submap_info_64 info;
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    if(mach_vm_region_recurse(mach_task_self(), &address, &size, &depth,
                              (vm_region_recurse_info_t)&info, &count) != KERN_SUCCESS) break;
    if(info.is_submap) { depth++; continue; }
    used[info.user_tag & 255] += (info.pages_dirtied + info.pages_swapped_out) * (double)vm_page_size / 1048576;
    address += size;
  }
  printf("memory by kind (MB):");
  for(int k = 0; k < 256; k++)
    if(used[k] >= 10)
    {
      const char *name = k == 0 ? "untagged" : k == 1 ? "malloc" : k == 2 ? "malloc small" : k == 3 ? "malloc large"
                       : k == 8 ? "malloc large, kept" : k == 7 ? "malloc tiny" : k == 11 ? "malloc nano"
                       : k == VM_MEMORY_IOACCELERATOR ? "GPU" : k == VM_MEMORY_STACK ? "stack" : k == VM_MEMORY_IOKIT ? "IOKit" : NULL;
      if(name) printf("  %s %.0f", name, used[k]); else printf("  type %d %.0f", k, used[k]);
    }
  printf("\n");
}

static void *watch_memory(void *unused)
{
  for(;;)
  {
    const double mb = footprint_mb();
    pthread_mutex_lock(&lock);
    highest_mb = fmax(highest_mb, mb);
    pthread_mutex_unlock(&lock);
    usleep(2000);
  }
}

static tt_photo photo;

/* this program always shows a photo as bright as the screen can */
static void bright(tt_engine *e)
{
  photo.start.values[TT_HDR] = 1;
  tt_set_adjust(e, photo.id, &photo.start);
  tt_wait(e);
}

static void on_started(void *c, const char *error)
{
  if(error) failed = 1;
  printf("started %s\n", error ? error : "ok");
}

static void on_opened(void *c, const tt_photo *p, const char *error)
{
  if(error) { failed = 1; printf("opened: %s\n", error); }
  else { photo = *p; printf("opened %s %dx%d\n", p->camera, p->width, p->height); }
}

static void on_frame(void *c, tt_frame *f)
{
  const double t = now_ms();
  pthread_mutex_lock(&lock);
  if(f->change && f->change < MAX_CHANGES && asked[f->change] > 0 && (!last || last->change != f->change))
  {
    waits[shown] = t - asked[f->change];
    renders[shown++] = f->render_ms;
    shown_reduced += f->reduced;
  }
  if(!f->reduced) full_at = t;
  tt_frame_release(last);
  last = f;
  pthread_mutex_unlock(&lock);
}

static void on_saved(void *c, const char *path, const char *error)
{
  if(error) failed = 1;
  printf("saved %s: %s\n", strrchr(path, '/') ? strrchr(path, '/') + 1 : path, error ? error : "ok");
}

static int compare(const void *a, const void *b)
{
  const double d = *(const double *)a - *(const double *)b;
  return (d > 0) - (d < 0);
}

static void report(const char *what, const int asked_for, const double ended)
{
  pthread_mutex_lock(&lock);
  const int n = shown;
  const double first = n ? waits[0] : 0, settle = full_at - ended;
  double r = 0;
  for(int i = 0; i < n; i++) r += renders[i] / n;
  int over = 0;
  for(int i = 0; i < n; i++) over += waits[i] >= 100;
  qsort(waits, n, sizeof(double), compare);
  if(n)
    printf("%s: %d values, %d pictures (%d smaller), %dx%d. first %.0f  median %.0f  p95 %.0f  worst %.0f ms, "
           "%d at 100 ms or more, mean render %.0f, sharp again after %.0f\n",
           what, asked_for, n, shown_reduced, last->shown_width, last->shown_height, first, waits[n / 2],
           waits[(int)ceil(n * 0.95) - 1], waits[n - 1], over, r, settle);
  shown = shown_reduced = 0;
  pthread_mutex_unlock(&lock);
}

static uint64_t slide(tt_engine *e, const double value)
{
  static uint64_t next = 1;
  pthread_mutex_lock(&lock);
  if(next < MAX_CHANGES) asked[next] = now_ms();
  pthread_mutex_unlock(&lock);
  const uint64_t n = tt_set(e, "exposure", "exposure", value);
  if(n) next = n + 1;
  return n;
}

static void edit(tt_engine *e, const char *path)
{
  FILE *f = fopen(path, "r");
  char line[256], module[64], parameter[96];
  double value;
  while(f && fgets(line, sizeof(line), f))
  {
    if(line[0] == '#') continue;
    const int n = sscanf(line, "%63s %95s %lf", module, parameter, &value);
    const uint64_t ok = n == 3 ? tt_set(e, module, parameter, value)
                      : n == 2 ? tt_set_enabled(e, module, !strcmp(parameter, "on")) : 1;
    if(!ok) { failed = 1; printf("cannot set %s", line); }
  }
  if(!f) failed = 1; else fclose(f);
}

static void dump(const char *path)
{
  pthread_mutex_lock(&lock);
  FILE *f = last ? fopen(path, "w") : NULL;
  if(f)
  {
    const int32_t size[2] = { last->width, last->height };
    fwrite(size, sizeof(size), 1, f);
    for(int y = 0; y < last->height; y++)
      fwrite((const char *)last->pixels + y * last->bytes_per_row, 8, last->width, f);
    fclose(f);
  }
  else failed = 1;
  pthread_mutex_unlock(&lock);
}

int main(int argc, char **argv)
{
  if(argc < 4) return 2;
  setlinebuf(stdout);
  char config[1024], cache[1024];
  const char *library = getenv("LIBRARY");
  snprintf(config, sizeof(config), "%s/config", argv[2]);
  snprintf(cache, sizeof(cache), "%s/cache", argv[2]);
  const char *options[64] = { NULL };
  int k = 4, n = 0;
  for(; k + 1 < argc && !strcmp(argv[k], "-o") && n < 63; k += 2) options[n++] = argv[k + 1];

  const tt_config settings = { .engine_dir = argv[1], .config_dir = config, .cache_dir = cache,
                               .library = library ? library : ":memory:", .cpu_only = !strcmp(argv[3], "cpu"),
                               .options = options };
  const tt_callbacks callbacks = { on_started, on_opened, on_frame, on_saved };
  pthread_t watcher;
  pthread_create(&watcher, NULL, watch_memory, NULL);
  const double t0 = now_ms();
  tt_engine *e = tt_start(&settings, &callbacks, NULL);
  if(!e) return 2;
  tt_wait(e);
  printf("engine ready after %.0f ms\n", now_ms() - t0);
  double position = 0;
  bool must_fail = false;

#define ARG(i) (k + (i) < argc ? argv[k + (i)] : "")
  while(k < argc && !failed)
  {
    const char *c = argv[k];
    if(!strcmp(c, "fails")) { must_fail = true; k++; continue; }
    if(!strcmp(c, "open"))
    {
      const double t = now_ms();
      tt_focus(e, "exposure");
      tt_open(e, ARG(1));
      tt_wait(e);
      if(!failed) printf("open to first full picture: %.0f ms\n", full_at - t);
      bright(e);
      k += 2;
    }
    else if(!strcmp(c, "view"))
    {
      const tt_view v = { atoi(ARG(1)), atoi(ARG(2)), atof(ARG(3)), atof(ARG(4)), atof(ARG(5)) };
      tt_set_view(e, &v);
      tt_wait(e);
      k += 6;
    }
    else if(!strcmp(c, "edit")) { edit(e, ARG(1)); tt_focus(e, "exposure"); tt_wait(e); k += 2; shown = 0; }
    else if(!strcmp(c, "set"))
    {
      if(!tt_set(e, ARG(1), ARG(2), atof(ARG(3)))) { failed = 1; printf("cannot set %s\n", ARG(2)); }
      tt_wait(e);
      k += 4;
      shown = 0;
    }
    else if(!strcmp(c, "get"))
    {
      double v = NAN;
      const bool ok = tt_get(e, ARG(1), ARG(2), &v);
      printf("%s.%s = %g%s\n", ARG(1), ARG(2), v, ok ? "" : " (no such parameter)");
      k += 3;
    }
    else if(!strcmp(c, "focus")) { tt_focus(e, ARG(1)); tt_wait(e); k += 2; }
    else if(!strcmp(c, "slide"))
    {
      const double from = atof(ARG(3)), to = atof(ARG(4));
      const int count = fmax(1, fmin(200, atoi(ARG(5))));
      double took[200];
      tt_drag_began(e);
      for(int i = 0; i < count; i++)
      {
        const double t = now_ms();
        if(!tt_set(e, ARG(1), ARG(2), from + (to - from) * (i + 1) / count)) failed = 1;
        tt_wait(e);
        took[i] = now_ms() - t;
      }
      const double first = took[0], t = now_ms();
      tt_drag_ended(e);
      tt_wait(e);
      qsort(took, count, sizeof(double), compare);
      printf("%s: %d steps. first %.0f  median %.0f  worst %.0f ms, full size after %.0f\n", ARG(1), count, first,
             took[count / 2], took[count - 1], now_ms() - t);
      k += 6;
      shown = 0;
    }
    else if(!strcmp(c, "headroom")) { tt_set_headroom(e, atof(ARG(1))); tt_wait(e); k += 2; }
    else if(!strcmp(c, "steps") || !strcmp(c, "drag"))
    {
      const int count = atoi(ARG(1)), wait = !strcmp(c, "steps");
      const double every = wait ? 0 : atof(ARG(2));
      tt_drag_began(e);
      const double start = now_ms();
      for(int i = 1; i <= count; i++)
      {
        // there and back over 1.5 EV, never the same value twice
        position += 1.0 / 60;
        slide(e, 0.2 + 1.5 * fabs(fmod(position, 2.0) - 1.0) + i * 1e-5);
        if(wait) tt_wait(e);
        else usleep(fmax(0, start + i * every - now_ms()) * 1000);
      }
      const double ended = now_ms();
      tt_drag_ended(e);
      tt_wait(e);
      report(c, count, ended);
      k += wait ? 2 : 3;
    }
    else if(!strcmp(c, "dump")) { dump(ARG(1)); k += 2; }
    else if(!strcmp(c, "bright"))
    {
      float top; double share;
      tt_frame_brightness(last, &top, &share);
      printf("brightest value %.3f, %.3f %% of pixels above 1.0, headroom %.3f\n", top, share * 100, last->headroom);
      k++;
    }
    else if(!strcmp(c, "export")) { const double t = now_ms(); tt_export(e, ARG(1)); tt_wait(e); printf("took %.0f ms\n", now_ms() - t); k += 2; }
    else if(!strcmp(c, "settings")) { tt_save_settings(e, ARG(1)); tt_wait(e); k += 2; }
    else if(!strcmp(c, "regions")) { regions(); k++; }
    else if(!strcmp(c, "sleep")) { usleep(atoi(ARG(1)) * 1000); k += 2; }
    else if(!strcmp(c, "memory"))
    {
      const double mb = footprint_mb();
      pthread_mutex_lock(&lock);
      printf("memory now %.0f MB, highest %.0f MB\n", mb, highest_mb);
      highest_mb = mb;
      pthread_mutex_unlock(&lock);
      k++;
    }
    else { printf("unknown command %s\n", c); failed = 1; must_fail = false; }

    if(must_fail)
    {
      printf("%s\n", failed ? "  failed, as it should" : "  this should have failed");
      failed = !failed;
      must_fail = false;
    }
  }
  tt_frame_release(last);
  last = NULL;
  tt_stop(e);
  printf("stopped, %s\n", failed ? "FAILED" : "ok");
  return failed;
}

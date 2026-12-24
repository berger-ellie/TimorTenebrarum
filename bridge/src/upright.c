/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * darktable's module for perspective finds lines with LSD, by Rafael Grompone von Gioi and
 * others, and so do we. What darktable then does with them belongs to its own window. It
 * also needs a photo where most lines agree, so here is another way to fit them: all lines
 * have a say in it, but the further one is from upright or level, the less it counts.
 */

#include "upright.h"
#include "crop.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wall"
#pragma clang diagnostic ignored "-Wextra"
#pragma clang diagnostic ignored "-Wshadow"
#include "iop/ashift_lsd.c"
#pragma clang diagnostic pop

#define MOST_LINES 400
#define SHORTEST 0.02      // of the photo's diagonal
#define LEANS 30.0         // a line this many degrees from upright is something else
#define STRAIGHT 1.0       // so many degrees off is as good as straight
#define MOST_TURNED 15.0   // a photo further off was meant to be
#define MOST_LEANING 80.0
// a wall that is seen from the side is not to look as if it was seen from the front
#define MOST_SIDEWAYS 25.0

typedef struct _line_t { double ends[2][2], length; gboolean upright; } _line_t;

typedef struct _lines_t
{
  const tt_sheet *sheet;
  tt_adjust values;
  int count;
  _line_t all[MOST_LINES];
  double sum;
  // how far off a line may be to count half, and how much level lines count
  double tolerance, level;
  gboolean moves[3];
} _lines_t;

static int _longest_first(const void *a, const void *b)
{
  const double p = ((const _line_t *)a)->length, q = ((const _line_t *)b)->length;
  return (p < q) - (p > q);
}

/* light as the eye sees it, from 0 to 255 */
static double *_as_seen(const float *pixels, const size_t count)
{
  double *gray = malloc(sizeof(double) * count);
  size_t steps[1024] = { 0 }, brighter = 0;
  double most = 0.0;
  for(size_t k = 0; k < count; k++)
  {
    const float *p = pixels + 4 * k;
    const double light = (p[0] + p[1] + p[2]) / 3.0;
    gray[k] = isfinite(light) ? fmax(light, 0.0) : 0.0;
    most = fmax(most, gray[k]);
  }
  if(most <= 0.0) return free(gray), NULL;
  // a dark photo has lines, too: its brightest 1 % is white
  for(size_t k = 0; k < count; k++) steps[(int)(1023.0 * sqrt(gray[k] / most))]++;
  int step = 1023;
  while(step > 1 && (brighter += steps[step]) < count / 100) step--;
  const double white = most * (step / 1023.0) * (step / 1023.0);
  for(size_t k = 0; k < count; k++) gray[k] = 255.0 * pow(fmin(gray[k] / white, 1.0), 0.45);
  return gray;
}

/* how many degrees each line is off, as the photo would be with these three */
static void _measure(_lines_t *l, const double x[3], double *off)
{
  l->values.values[TT_STRAIGHTEN] = CLAMP(x[0], -45.0, 45.0);
  l->values.values[TT_VERTICAL] = CLAMP(x[1], -100.0, 100.0);
  l->values.values[TT_HORIZONTAL] = CLAMP(x[2], -100.0, 100.0);
  double places[2 * MOST_LINES][2];
  for(int k = 0; k < l->count; k++) memcpy(places[2 * k], l->all[k].ends, sizeof(l->all[k].ends));
  crop_to_whole(l->sheet, &l->values, places, 2 * l->count);
  for(int k = 0; k < l->count; k++)
  {
    const double *p = places[2 * k], *q = places[2 * k + 1];
    const double angle = atan2(q[1] - p[1], q[0] - p[0]) * 180.0 / M_PI - (l->all[k].upright ? 90.0 : 0.0);
    off[k] = angle - 180.0 * round(angle / 180.0);
  }
}

static double _badness(_lines_t *l, const double x[3])
{
  double off[MOST_LINES], bad = 0.0;
  _measure(l, x, off);
  for(int k = 0; k < l->count; k++)
  {
    const double far = off[k] * off[k] / (l->tolerance * l->tolerance);
    bad += (l->all[k].upright ? 1.0 : l->level) * l->all[k].length * far / (1.0 + far);
  }
  // rather less than more
  return bad / l->sum + 0.01 * (x[0] * x[0] / 100.0 + (x[1] * x[1] + x[2] * x[2]) / 2500.0);
}

/* the simplex method by Nelder and Mead */
static double _improve(_lines_t *l, double best[3], const double step)
{
  double x[4][3], y[4];
  int free_ones[3], n = 0;
  for(int d = 0; d < 3; d++) if(l->moves[d]) free_ones[n++] = d;
  for(int k = 0; k <= n; k++)
  {
    memcpy(x[k], best, sizeof(x[k]));
    if(k) x[k][free_ones[k - 1]] += free_ones[k - 1] ? 5.0 * step : step;
    y[k] = _badness(l, x[k]);
  }
  for(int round = 0; round < 80 && n; round++)
  {
    int low = 0, high = 0, second = 0;
    for(int k = 1; k <= n; k++) { if(y[k] < y[low]) low = k; if(y[k] > y[high]) high = k; }
    second = low;
    for(int k = 0; k <= n; k++) if(k != high && y[k] > y[second]) second = k;
    if(y[high] - y[low] < 1e-7) break;
    double middle[3] = { 0 }, next[3], other[3];
    for(int k = 0; k <= n; k++) for(int d = 0; d < 3 && k != high; d++) middle[d] += x[k][d] / n;
    for(int d = 0; d < 3; d++) next[d] = 2.0 * middle[d] - x[high][d];
    double value = _badness(l, next);
    if(value < y[low])
    {
      for(int d = 0; d < 3; d++) other[d] = 3.0 * middle[d] - 2.0 * x[high][d];
      const double further = _badness(l, other);
      if(further < value) { memcpy(next, other, sizeof(next)); value = further; }
    }
    else if(value >= y[second])
    {
      for(int d = 0; d < 3; d++) next[d] = 0.5 * (middle[d] + x[high][d]);
      value = _badness(l, next);
      if(value >= y[high])
      {
        for(int k = 0; k <= n; k++)
          if(k != low)
          {
            for(int d = 0; d < 3; d++) x[k][d] = 0.5 * (x[k][d] + x[low][d]);
            y[k] = _badness(l, x[k]);
          }
        continue;
      }
    }
    memcpy(x[high], next, sizeof(next));
    y[high] = value;
  }
  int low = 0;
  for(int k = 1; k <= n; k++) if(y[k] < y[low]) low = k;
  memcpy(best, x[low], sizeof(x[low]));
  return y[low];
}

static void _fit(_lines_t *l, const gboolean vertical, const gboolean horizontal, const double level, double x[3])
{
  l->moves[0] = TRUE;
  l->moves[1] = vertical;
  l->moves[2] = horizontal;
  l->level = level;
  // roughly from many places, so that no single group of lines catches it
  l->tolerance = 3.0;
  double least = INFINITY;
  memset(x, 0, 3 * sizeof(double));
  for(int r = -2; r <= 2; r++)
    for(int v = vertical ? -2 : 0; v <= (vertical ? 2 : 0); v++)
      for(int h = horizontal ? -1 : 0; h <= (horizontal ? 1 : 0); h++)
      {
        const double here[3] = { 4.0 * r, 25.0 * v, 25.0 * h }, bad = _badness(l, here);
        if(bad < least) { least = bad; memcpy(x, here, sizeof(here)); }
      }
  _improve(l, x, 2.0);
  l->tolerance = 1.5;
  _improve(l, x, 1.0);
  l->tolerance = 0.6;
  _improve(l, x, 0.5);
  _improve(l, x, 0.2);
}

/* the lines that are straight then: their length in diagonals of the photo, and the share */
static double _straight(_lines_t *l, const double x[3], const gboolean upright, double *share, int *count)
{
  double off[MOST_LINES], good = 0.0, all = 0.0;
  *count = 0;
  _measure(l, x, off);
  for(int k = 0; k < l->count; k++)
  {
    if(l->all[k].upright != upright) continue;
    all += l->all[k].length;
    if(fabs(off[k]) > STRAIGHT) continue;
    good += l->all[k].length;
    (*count)++;
  }
  *share = all > 0.0 ? good / all : 0.0;
  return good / hypot(l->sheet->width, l->sheet->height);
}

gboolean upright_find(const tt_sheet *sheet, const tt_adjust *values, const float *pixels, const int width, const int height,
                      float *straighten, float *vertical, float *horizontal)
{
  *straighten = *vertical = *horizontal = 0.0f;
  if(width < 64 || height < 64) return FALSE;
  double *gray = _as_seen(pixels, (size_t)width * height);
  if(!gray) return FALSE;
  int found = 0;
  // with the numbers that darktable gives it
  double *raw = LineSegmentDetection(&found, gray, width, height, 0.99, 0.6, 2.0, 22.5, 0.0, 0.7, 1024, NULL, NULL, NULL);
  free(gray);
  _lines_t *l = g_new0(_lines_t, 1);
  _line_t *all = g_new0(_line_t, MAX(found, 1));
  l->sheet = sheet;
  l->values = *values;
  const double diagonal = hypot(sheet->width, sheet->height), wide = sheet->width / (double)width, high = sheet->height / (double)height;
  int count = 0;
  for(int k = 0; k < found; k++)
  {
    const double *p = raw + 7 * k;
    // the photo's own rim is one, too
    if((fmax(p[0], p[2]) < 4.0) || (fmin(p[0], p[2]) > width - 5.0) || (fmax(p[1], p[3]) < 4.0) || (fmin(p[1], p[3]) > height - 5.0)) continue;
    _line_t *line = all + count;
    *line = (_line_t){ { { (p[0] + 0.5) * wide, (p[1] + 0.5) * high }, { (p[2] + 0.5) * wide, (p[3] + 0.5) * high } } };
    line->length = hypot(line->ends[1][0] - line->ends[0][0], line->ends[1][1] - line->ends[0][1]);
    if(line->length < SHORTEST * diagonal) continue;
    double places[2][2];
    memcpy(places, line->ends, sizeof(places));
    for(int c = TT_STRAIGHTEN; c <= TT_HORIZONTAL; c++) l->values.values[c] = 0.0f;
    crop_to_whole(sheet, &l->values, places, 2);
    const double x = fabs(places[1][0] - places[0][0]), y = fabs(places[1][1] - places[0][1]);
    line->upright = y > x;
    if(atan2(fmin(x, y), fmax(x, y)) * 180.0 / M_PI <= LEANS) count++;
  }
  free(raw);
  qsort(all, count, sizeof(_line_t), _longest_first);
  l->count = MIN(count, MOST_LINES);
  memcpy(l->all, all, l->count * sizeof(_line_t));
  g_free(all);
  for(int k = 0; k < l->count; k++) l->sum += l->all[k].length;

  double x[3] = { 0 }, y[3], share[2] = { 0 };
  int lines[2] = { 0 };
  gboolean good = FALSE;
  if(l->count >= 3)
  {
    // everything, if the level lines agree on it
    _fit(l, TRUE, TRUE, 1.0, x);
    const double upright = _straight(l, x, TRUE, &share[0], &lines[0]), level = _straight(l, x, FALSE, &share[1], &lines[1]);
    good = upright >= 0.4 && lines[0] >= 4 && share[0] >= 0.4 && level >= 0.4 && lines[1] >= 4 && share[1] >= 0.6
      && fabs(x[2]) <= MOST_SIDEWAYS && fabs(x[1]) <= MOST_LEANING && fabs(x[0]) <= MOST_TURNED;
    if(!good)
    {
      // or only the upright ones
      _fit(l, TRUE, FALSE, 0.1, y);
      const double sum = _straight(l, y, TRUE, &share[0], &lines[0]);
      good = sum >= 0.5 && lines[0] >= 6 && share[0] >= 0.5 && fabs(y[1]) <= MOST_LEANING && fabs(y[0]) <= MOST_TURNED;
      memcpy(x, y, sizeof(x));
    }
    if(!good)
    {
      // or what is level, like a horizon
      const double as_it_was = _straight(l, (double[3]){ 0 }, TRUE, &share[0], &lines[0]);
      _fit(l, FALSE, FALSE, 1.0, y);
      const double flat = _straight(l, y, FALSE, &share[1], &lines[1]), tall = _straight(l, y, TRUE, &share[0], &lines[0]);
      const double sum = flat + tall;
      // the edges of a box seen from the side, or of a laptop, are not level. So turning far needs more
      // to go by, and posts that stand upright have to stay so
      good = sum >= 0.3 * fmax(1.0, fabs(y[0])) && as_it_was - tall <= 0.5 * flat && lines[0] + lines[1] >= 1
        && fmax(share[0], share[1]) >= 0.4 && fabs(y[0]) <= MOST_TURNED;
      memcpy(x, y, sizeof(x));
    }
  }
  if(getenv("TIMOR_LINES"))
    fprintf(stderr, "%d lines, %.0f %% of the upright and %.0f %% of the level ones are straight: %.2f %.1f %.1f%s\n",
            l->count, 100.0 * share[0], 100.0 * share[1], x[0], x[1], x[2], good ? "" : ", not good enough");
  g_free(l);
  if(!good) return FALSE;
  *straighten = roundf(20.0f * x[0]) / 20.0f;
  *vertical = roundf(x[1]);
  *horizontal = roundf(x[2]);
  return TRUE;
}

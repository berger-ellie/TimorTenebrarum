/*
    Test program for the Timor bridge's adjustments. Uses only its public header.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* adjust_test ENGINE_DIR DATA_DIR WORK_DIR suite... [PHOTO]...
 *
 *   curves     what Highlights, Shadows, Whites and Blacks do to a gray scale
 *   contrast   the three tone mappings on a gray scale, with Contrast
 *   white      temperature and tint, there and back
 *   gray       black and white
 *   auto       the automatic white balance next to the camera's for the photos that follow
 *   place PHOTO    where a zoomed picture lies in the photo
 *   thumbnails PHOTO    thumbnails follow the adjustments
 *   scopes SEED PHOTO   the scopes against darktable's own, with many adjustments
 *   speed      how long each slider takes on the photos that follow
 *   export SEED PHOTO   ours.tif and ours.xmp in WORK_DIR, with many adjustments
 *   photo      everything that can be checked on the photos that follow
 *   -v         also print the tables
 */

#include "helpers.h"

/* ------------------------------------------------------------- gray scale */

/* fields of even gray, from the darkest to the brightest, EACH stops apart */
#define COLUMNS 8
#define ROWS 5
#define FIELDS (COLUMNS * ROWS)
#define EACH 0.35
#define FIRST (-9.0)
#define GRAY 0.1845

static double stops_of(const int field)
{
  return FIRST + EACH * field; // from middle gray
}

static void scale_color(const int x, const int y, float rgb[3])
{
  const int field = (y / 200) * COLUMNS + x / 200;
  rgb[0] = rgb[1] = rgb[2] = GRAY * exp2(stops_of(field));
}

static void open_scale(tt_adjust *a)
{
  char path[1100];
  snprintf(path, sizeof(path), "%s/scale.pfm", work);
  write_pfm(path, COLUMNS * 200, ROWS * 200, scale_color);
  if(!open_photo(path)) { printf("the gray scale cannot be opened\n"); exit(2); }
  *a = photo.start;
  a->values[TT_HDR] = 1;
}

/* the brightness of each field in the picture, in stops from middle gray */
static void measure(double stops[FIELDS])
{
  for(int k = 0; k < FIELDS; k++)
  {
    float rgb[3];
    look((k % COLUMNS + 0.5) / COLUMNS, (k / COLUMNS + 0.5) / ROWS, rgb);
    stops[k] = log2(fmax(rgb[1], 1e-7) / GRAY);
  }
}

/* as the eye sees it, 0 for black and 1 for white */
static double seen(const double stops)
{
  return tt_curve_from_light(GRAY * exp2(stops));
}

/* the same between the fields, by straight lines */
static double seen_at(const double *values, const double x)
{
  int k = 1;
  while(k < FIELDS - 1 && seen(stops_of(k)) < x) k++;
  const double from = seen(stops_of(k - 1)), to = seen(stops_of(k));
  return values[k - 1] + (x - from) / (to - from) * (values[k] - values[k - 1]);
}

static void curves(void)
{
  tt_adjust a = { 0 };
  double plain[FIELDS], now[FIELDS];
  printf("Highlights, Shadows, Whites and Blacks on a gray scale\n");
  open_scale(&a);
  set(&a);
  measure(plain);
  for(int k = 0; k < FIELDS; k++)
    CHECK(fabs(plain[k] - stops_of(k)) < 0.02, "field %d is shown as it is: %.3f, %.3f", k, stops_of(k), plain[k]);

  static const tt_control sliders[4] = { TT_HIGHLIGHTS, TT_SHADOWS, TT_WHITES, TT_BLACKS };
  static double alone[8][FIELDS];
  for(int s = 0; s < 8; s++)
  {
    tt_adjust b = a;
    b.values[sliders[s / 2]] = s % 2 ? 100 : -100;
    set(&b);
    measure(now);
    // Highlights and Shadows in stops, Whites and Blacks as they are seen
    for(int k = 0; k < FIELDS; k++) alone[s][k] = s < 4 ? now[k] - plain[k] : seen(now[k]) - seen(plain[k]);
  }
  if(verbose)
  {
    printf("   stops   highlights       shadows       seen    whites        blacks   at -100 and 100\n");
    for(int k = 0; k < FIELDS; k++)
      printf("  %+5.2f  %+6.2f %+6.2f  %+6.2f %+6.2f  %6.3f  %+6.3f %+6.3f  %+6.3f %+6.3f\n", stops_of(k),
             alone[0][k], alone[1][k], alone[2][k], alone[3][k], seen(plain[k]), alone[4][k], alone[5][k], alone[6][k], alone[7][k]);
  }
  // the nine steps: each does what it says at its own place, about two thirds of it one stop
  // away, nothing further away, and nowhere the opposite. What is darker than the first
  // changes like the first, and what is brighter than the last like the last
  for(int k = 0; k < 18; k++)
  {
    const int step = k / 2, sign = k % 2 ? 1 : -1;
    tt_adjust b = a;
    b.values[TT_STEP_1 + step] = 100 * sign;
    set(&b);
    measure(now);
    double before = -100;
    if(verbose) printf("  step %d at %+d:", step + 1, 100 * sign);
    for(int f = 0; f < FIELDS; f++)
    {
      const double x = stops_of(f), did = sign * (now[f] - plain[f]);
      const double from = fabs(fmin(fmax(x, tt_step_stops(0)), tt_step_stops(8)) - tt_step_stops(step));
      if(verbose && from < 3.2) printf(" %+.2f", did);
      if(from < 0.18) CHECK(did > 1.35 && did < 1.62, "step %d changes %+.2f stops by %.2f", step + 1, x, did);
      if(from > 0.9 && from < 1.1) CHECK(did > 0.7 && did < 1.2, "step %d changes %+.2f stops, one away, by %.2f", step + 1, x, did);
      CHECK(did > -0.1 && (from < 2.5 || did < 0.12), "step %d changes %+.2f stops, %.1f away, by %.2f", step + 1, x, from, did);
      CHECK(now[f] > before - 0.01, "step %d keeps the order of brightness at %+.2f", step + 1, x);
      before = now[f];
    }
    if(verbose) printf("\n");
  }
  // each in its own part of the range, and middle gray stays
  for(int k = 0; k < FIELDS; k++)
  {
    const double x = stops_of(k);
    for(int s = 0; s < 8; s++)
    {
      const bool bright = s < 2 || (s >= 4 && s < 6);
      if(bright ? x < -0.6 : x > 0.6)
        CHECK(fabs(alone[s][k]) < (s < 4 ? 0.06 : 0.004), "slider %d leaves %+.2f stops alone: %+.3f", s / 2, x, alone[s][k]);
      if(fabs(x) < 0.18) CHECK(fabs(alone[s][k]) < (s < 4 ? 0.15 : 0.004), "slider %d hardly moves middle gray: %+.3f", s / 2, alone[s][k]);
    }
  }
  // what all of it does: 1.9 stops, and see curves.c
  for(int s = 0; s < 4; s++)
  {
    double most = 0;
    for(int k = 0; k < FIELDS; k++) most = fmax(most, fabs(alone[s][k]));
    CHECK(most > 1.8 && most < 2.0, "slider %d does %.2f stops", s / 2, most);
  }
  static const struct { int slider; double x, change; } ends[] = {
    { 4, 1.0, -0.18 }, { 5, 1.0, 0.22 }, { 5, 0.86, 0.134 }, { 6, 0.1, -0.1 }, { 6, 0.25, -0.0566 }, { 7, 0.125, 0.14 } };
  for(size_t k = 0; k < sizeof(ends) / sizeof(ends[0]); k++)
  {
    const double is = seen_at(alone[ends[k].slider], ends[k].x);
    CHECK(fabs(is - ends[k].change) < 0.012, "slider %d changes %.3f by %+.3f, not %+.3f", ends[k].slider / 2, ends[k].x, ends[k].change, is);
  }
  // all 81 combinations of -100, 0 and 100: what is brighter stays brighter, but what is all black
  double flattest = INFINITY, steepest = 0;
  int flat[4] = { 0 }, steep[4] = { 0 };
  for(int n = 0; n < 81; n++)
  {
    const int v[4] = { n % 3 - 1, n / 3 % 3 - 1, n / 9 % 3 - 1, n / 27 - 1 };
    tt_adjust b = a;
    for(int s = 0; s < 4; s++) b.values[sliders[s]] = 100 * v[s];
    set(&b);
    measure(now);
    double least = INFINITY, most = 0;
    for(int k = 1; k < FIELDS; k++)
    {
      if(seen(now[k - 1]) < 0.008) continue; // 2 of 255, less than darktable's curve tells apart
      least = fmin(least, (now[k] - now[k - 1]) / EACH);
      if(seen(now[k - 1]) > 0.02) most = fmax(most, (now[k] - now[k - 1]) / EACH);
    }
    if(least < flattest) { flattest = least; memcpy(flat, v, sizeof(v)); }
    if(most > steepest) { steepest = most; memcpy(steep, v, sizeof(v)); }
    CHECK(least > 0.05, "highlights %+d shadows %+d whites %+d blacks %+d: brighter stays brighter, slope %.2f to %.2f",
          100 * v[0], 100 * v[1], 100 * v[2], 100 * v[3], least, most);
  }
  printf("  flattest slope %.2f at %+d %+d %+d %+d, steepest %.2f at %+d %+d %+d %+d\n", flattest, 100 * flat[0], 100 * flat[1],
         100 * flat[2], 100 * flat[3], steepest, 100 * steep[0], 100 * steep[1], 100 * steep[2], 100 * steep[3]);
}

/* between the fields next to a brightness, by straight lines */
static double at(const double *values, const double stops)
{
  const double place = (stops - FIRST) / EACH;
  const int k = fmax(0, fmin(FIELDS - 2, floor(place)));
  return values[k] + (place - k) * (values[k + 1] - values[k]);
}

static void contrast(void)
{
  static const char *names[] = { "", "Smooth", "Filmic", "AgX" };
  static const float amounts[] = { -100, -50, 0, 50, 100 };
  tt_adjust a = { 0 };
  double now[5][FIELDS];
  double slopes[4][5];
  printf("Contrast on a gray scale\n");
  open_scale(&a);
  a.values[TT_HDR] = 0;
  for(int tone = TT_SMOOTH; tone <= TT_AGX; tone++)
  {
    a.values[TT_TONE] = tone;
    for(int k = 0; k < 5; k++)
    {
      a.values[TT_CONTRAST] = amounts[k];
      set(&a);
      measure(now[k]);
      slopes[tone][k] = (at(now[k], 0.7) - at(now[k], -0.7)) / 1.4;
      const double gray = at(now[k], 0);
      CHECK(fabs(gray) < 0.12, "%s at %+.0f keeps middle gray: %+.3f stops", names[tone], amounts[k], gray);
    }
    printf("  %-6s  slope at middle gray:", names[tone]);
    for(int k = 0; k < 5; k++) printf("  %+.0f: %.2f (%.2fx)", amounts[k], slopes[tone][k], slopes[tone][k] / slopes[tone][2]);
    printf("\n          stops from middle gray, in and out at 0:");
    for(double x = -6; x <= 4; x += 1) printf("  %+.0f %+.2f", x, at(now[2], x));
    printf("\n");
    for(int k = 1; k < 5; k++) CHECK(slopes[tone][k] > slopes[tone][k - 1] * 1.05, "%s: more contrast is steeper", names[tone]);
  }
}

/* --------------------------------------------------------- white balance */

static void whites(void)
{
  printf("Temperature and tint\n");
  for(float t = 2000; t <= 20000; t *= 1.13f)
    for(float tint = -150; tint <= 150; tint += 30)
    {
      float x, y, t2, tint2;
      tt_white_to_xy(t, tint, &x, &y);
      tt_xy_to_white(x, y, &t2, &tint2);
      CHECK(fabsf(t2 / t - 1) < 0.002f && fabsf(tint2 - tint) < 0.3f, "%.0f K %+.0f is %.4f %.4f and back %.0f K %+.1f",
            t, tint, x, y, t2, tint2);
    }
  // the standard lights: x, y, and the numbers everybody knows them by
  static const struct { const char *name; float x, y, t, low, high; } lights[] = {
    { "D50", 0.34567f, 0.35850f, 5003, 5, 12 }, { "D65", 0.31271f, 0.32902f, 6504, 5, 12 },
    { "D75", 0.29902f, 0.31485f, 7504, 5, 12 }, { "A", 0.44757f, 0.40745f, 2856, -2, 2 } };
  for(int k = 0; k < 4; k++)
  {
    float t, tint;
    tt_xy_to_white(lights[k].x, lights[k].y, &t, &tint);
    CHECK(fabsf(t / lights[k].t - 1) < 0.01f && tint > lights[k].low && tint < lights[k].high, "%s is %.0f K %+.1f",
          lights[k].name, t, tint);
  }
}

/* ------------------------------------------------------- black and white */

static const float COLORS[8][3] = { { 0.6f, 0.05f, 0.05f }, { 0.05f, 0.5f, 0.05f }, { 0.05f, 0.05f, 0.6f }, { 0.5f, 0.5f, 0.05f },
                                    { 0.18f, 0.18f, 0.18f }, { 0.5f, 0.35f, 0.25f }, { 0.1f, 0.25f, 0.5f }, { 0.8f, 0.8f, 0.8f } };

static void patch_color(const int x, const int y, float rgb[3])
{
  memcpy(rgb, COLORS[x / 100], 3 * sizeof(float));
}

static void gray(void)
{
  static const char *names[8] = { "red", "green", "blue", "yellow", "gray", "skin", "sky", "white" };
  char path[1100];
  tt_adjust a = { 0 };
  float rgb[3], plain[8], now[8];
  printf("Black and white\n");
  snprintf(path, sizeof(path), "%s/colors.pfm", work);
  write_pfm(path, 800, 400, patch_color);
  if(!open_photo(path)) exit(2);
  a = photo.start;
  tt_frame *before = tt_frame_retain(last);
  a.values[TT_BLACK_AND_WHITE] = 1;
  set(&a);
  for(int k = 0; k < 8; k++)
  {
    look((k + 0.5f) / 8, 0.5f, rgb);
    plain[k] = rgb[1];
    CHECK(fabsf(rgb[0] - rgb[1]) < 0.002f && fabsf(rgb[2] - rgb[1]) < 0.002f, "%s is gray: %.3f %.3f %.3f", names[k], rgb[0], rgb[1], rgb[2]);
    // the picture's own primaries are sRGB's
    const float luminance = 0.2126f * COLORS[k][0] + 0.7152f * COLORS[k][1] + 0.0722f * COLORS[k][2];
    CHECK(fabsf(plain[k] / luminance - 1) < 0.1f, "%s is as bright as before: %.3f, %.3f", names[k], luminance, plain[k]);
  }
  for(int s = 0; s < 3; s++)
    for(int sign = -1; sign <= 1; sign += 2)
    {
      tt_adjust b = a;
      b.values[TT_GRAY_RED + s] = 100 * sign;
      set(&b);
      printf("  %-5s %+4d:", names[s], 100 * sign);
      for(int k = 0; k < 8; k++)
      {
        look((k + 0.5f) / 8, 0.5f, rgb);
        now[k] = rgb[1];
        printf("  %s %+.2f", names[k], log2f(now[k] / plain[k]));
      }
      printf(" stops\n");
      CHECK(sign * log2f(now[s] / plain[s]) > 0.2f, "%s changes the way it says", names[s]);
      CHECK(fabsf(now[4] / plain[4] - 1) < 0.01f && fabsf(now[7] / plain[7] - 1) < 0.01f, "gray and white stay");
      for(int k = 0; k < 3; k++) if(k != s) CHECK(sign * log2f(now[k] / plain[k]) < 0.02f, "%s goes the other way", names[k]);
    }
  a.values[TT_BLACK_AND_WHITE] = 0;
  set(&a);
  CHECK(difference(before, last, NULL) == 0, "back in color everything is as it was");
  CHECK(edited == 0, "and the photo does not count as edited");
  tt_frame_release(before);
}

/* ----------------------------------------------------------------- photos */

static void random_values(tt_adjust *a, const unsigned seed)
{
  srandom(seed);
  for(int c = 0; c < TT_CONTROLS; c++)
  {
    float low, high;
    tt_control_name(c, &low, &high);
    const float r = random() / (float)RAND_MAX;
    a->values[c] = low + r * (high - low);
    if(high - low == 1 && c != TT_CROP_X && c != TT_CROP_Y) a->values[c] = 1; // panels on
  }
  a->values[TT_BLACK_AND_WHITE] = seed % 3 == 0;
  a->values[TT_HDR] = 0;
  a->values[TT_TONE] = 1 + seed % 3;
  a->values[TT_GRAY_TONE] = seed % 4;
  a->values[TT_GRAY_LAST] = seed % 2;
  a->values[TT_TURN] = seed % 8;
  a->values[TT_CROP_SHAPE] = seed % 4;
  // ordinary shapes, not strips, so that most of the photo is there to be compared
  a->values[TT_SHAPE_WIDTH] = 2 + seed % 3;
  a->values[TT_SHAPE_HEIGHT] = 3;
  a->values[TT_CROP_ASPECT] = 0.6f + 0.3f * (seed % 5);
  a->values[TT_CROP_SIZE] = 0.7f + 0.1f * (seed % 4);
  a->values[TT_STRAIGHTEN] /= 5; // and at most 9 degrees
  a->values[TT_LENS_FOCAL] = 0; // for a lens that was chosen
  a->values[TT_PRESERVE_COLOR] = seed / 2 % 3;
  a->values[TT_SOFTNESS] = seed % 4 ? 25 * (seed % 4) : 0;
  // about half of the curves, and some point colors
  for(int c = 0; c < TT_CURVES; c++)
  {
    tt_shape *s = &a->curves[c];
    *s = (tt_shape){ .count = random() % 2 ? 2 + random() % 5 : 0 };
    const bool tone = c <= TT_CURVE_CHROMA;
    for(int k = 0; k < s->count; k++)
    {
      const float r = random() / (float)RAND_MAX - 0.5f;
      s->x[k] = c >= TT_HUE_HUE && c <= TT_HUE_LUM ? (k + 0.5f) / s->count : k / (s->count - 1.0f);
      s->y[k] = tone ? fminf(fmaxf(s->x[k] + 0.3f * r, 0), 1) : 1.2f * r;
    }
  }
  for(int p = 0; p < TT_POINTS; p++)
  {
    float r[7];
    for(int k = 0; k < 7; k++) r[k] = random() / (float)RAND_MAX;
    a->points[p] = (tt_point){ 0 };
    if(p < (int)seed % 5)
      a->points[p] = (tt_point){ r[0] < 0.8f ? TT_POINT_ON : TT_POINT_OFF, r[1], 0.004f + 0.02f * r[2], 0.004f + 0.01f * r[3],
                                 120 * r[4] - 60, 160 * r[5] - 80, 160 * r[6] - 80, 100 * r[0] };
  }
}

static bool equal(const tt_adjust *a, const tt_adjust *b)
{
  for(int c = 0; c < TT_CURVES; c++)
    for(int k = 0; k < a->curves[c].count; k++)
      if(a->curves[c].x[k] != b->curves[c].x[k] || a->curves[c].y[k] != b->curves[c].y[k] || k >= b->curves[c].count) return false;
  for(int c = 0; c < TT_CURVES; c++) if(a->curves[c].count != b->curves[c].count) return false;
  return !memcmp(a->values, b->values, sizeof(a->values)) && !memcmp(a->points, b->points, sizeof(a->points));
}

/* The first thing that is changed in a photo can be taken back later, too, whatever it is. */
static void first_changes(const char *path, const tt_adjust *start, const tt_frame *before)
{
  static const struct { const char *what; tt_control control; float value; } FIRSTS[] = {
    { "contrast", TT_CONTRAST, 30 }, { "another tone mapping", TT_TONE, TT_AGX }, { "a turn", TT_TURN, 5 }, { "exposure", TT_EXPOSURE, 1 } };
  for(size_t k = 0; k < sizeof(FIRSTS) / sizeof(*FIRSTS); k++)
  {
    if(!photo.raw && k < 2) continue; // it has no tone mapping to begin with
    const char *what = FIRSTS[k].what;
    tt_adjust a = *start;
    a.values[FIRSTS[k].control] = FIRSTS[k].value;
    set(&a);
    tt_frame *with = tt_frame_retain(last);
    tt_close(e);
    tt_wait(e);
    open_photo(path);
    CHECK(!memcmp(&photo.adjust, &a, sizeof(a)) && !memcmp(&photo.start, start, sizeof(a)), "first %s: the values are there again", what);
    CHECK(difference(with, last, NULL) == 0, "first %s: opened again, the picture is the same", what);
    set(start);
    CHECK(difference(before, last, NULL) == 0, "first %s: taken back, the photo is as it was", what);
    CHECK(edited == 0, "first %s: and does not count as edited", what);
    tt_close(e);
    tt_wait(e);
    open_photo(path);
    CHECK(difference(before, last, NULL) == 0, "first %s: nor is anything of it left when it is opened again", what);
    tt_frame_release(with);
  }
}

static void a_photo(const char *path)
{
  double mean;
  const char *name = strrchr(path, '/') ? strrchr(path, '/') + 1 : path;
  if(!open_photo(path)) { failures++; return; }
  const tt_adjust start = photo.start;
  printf("%s: %s, as shot %.0f K %+.0f\n", name, photo.raw ? "raw" : "finished", start.values[TT_TEMPERATURE], start.values[TT_TINT]);
  CHECK(!memcmp(&photo.adjust, &start, sizeof(start)), "a new photo has no changes");
  tt_frame *before = tt_frame_retain(last);
  first_changes(path, &start, before);

  // choosing what the camera chose does not change the picture
  tt_adjust a = start;
  a.values[TT_WHITE_CHOSEN] = 1;
  set(&a);
  const double same = difference(before, last, &mean);
  CHECK(mean < 0.002, "as shot and the same numbers look the same: %.4f, on average %.5f", same, mean);

  // every control does something, and going back undoes it exactly
  for(int c = 0; c < TT_CONTROLS; c++)
  {
    float low, high;
    const char *control = tt_control_name(c, &low, &high);
    if(c == TT_HDR || c == TT_WHITE_CHOSEN || strstr(control, "hue") || strstr(control, "reach") || c == TT_MIDDLE
       || (c == TT_TONE && !photo.raw)) continue;
    a = start;
    if(c == TT_TEMPERATURE || c == TT_TINT) a.values[TT_WHITE_CHOSEN] = 1;
    if(c >= TT_GRAY_TONE && c <= TT_GRAY_BLUE) a.values[TT_BLACK_AND_WHITE] = 1;
    if(c == TT_GRAY_CONTRAST) a.values[TT_GRAY_TONE] = TT_SMOOTH;
    if(c == TT_CONTRAST) a.values[TT_TONE] = TT_SMOOTH;
    if(c == TT_TONE_CURVES || c == TT_PRESERVE_COLOR)
      a.curves[TT_CURVE_RGB] = (tt_shape){ 4, { 0, 0.3, 0.7, 1 }, { 0, 0.15, 0.85, 1 } };
    if(c == TT_COLOR_CURVES || c == TT_SOFTNESS || c == TT_GRAY_LAST)
      a.curves[TT_HUE_LUM] = (tt_shape){ 3, { 0.05, 0.15, 0.3 }, { -0.8, 0.8, -0.5 } };
    if(c == TT_POINT_COLOR) a.points[0] = (tt_point){ TT_POINT_ON, 0.15, 0.006, 0.006, 40, 20, 40, 100 };
    if(c == TT_GRAY_LAST) a.values[TT_BLACK_AND_WHITE] = 1;
    if(c == TT_NOISE_BRIGHTNESS || c == TT_NOISE_COLOR) a.values[TT_NOISE] = 100;
    if(c == TT_SHARP_RADIUS || c == TT_SHARP_THRESHOLD) a.values[TT_SHARPNESS] = 100;
    if(c == TT_GRAIN_SIZE) a.values[TT_GRAIN] = 100;
    if(c == TT_VIGNETTE_SIZE || c == TT_VIGNETTE_SOFTNESS) a.values[TT_VIGNETTE] = 100;
    if(c == TT_LUT_STRENGTH || (c >= TT_FILM_EXPOSURE && c <= TT_PRINT_TINT)) continue; // see finish_test.c
    if(c == TT_LENS_FOCAL) continue; // only for a lens that was chosen: see frame_test.c
    if(c == TT_FRAME) a.values[TT_STRAIGHTEN] = 5;
    if(c == TT_SHAPE_WIDTH || c == TT_SHAPE_HEIGHT) a.values[TT_CROP_SHAPE] = TT_SHAPE_FIXED;
    if(c >= TT_CROP_ASPECT && c <= TT_CROP_Y) { a.values[TT_CROP_SHAPE] = TT_SHAPE_FREE; a.values[TT_CROP_SIZE] = 0.5f; }
    if(c == TT_PRESENCE || c == TT_FINISH) a.values[TT_TEXTURE] = a.values[TT_DEHAZE] = a.values[TT_NOISE] = a.values[TT_GRAIN] = 50;
    if(high - low == 1 && start.values[c] == 1) a.values[TT_EXPOSURE] = a.values[TT_SATURATION] = 1, a.values[TT_WHITE_CHOSEN] = 1, a.values[TT_TEMPERATURE] = 9000;
    set(&a);
    tt_frame *without = tt_frame_retain(last);
    a.values[c] = c == TT_CROP_X || c == TT_CROP_Y ? 0.8f : high - low == 1 ? 1 - start.values[c] : c == TT_PRESERVE_COLOR ? TT_EACH_COLOR : c == TT_NOISE_BRIGHTNESS || c == TT_NOISE_COLOR ? 0 : c == TT_TONE || c == TT_GRAY_TONE ? TT_AGX : low + 0.8f * (high - low);
    set(&a);
    CHECK(difference(without, last, &mean) > 0 && mean > 0.0001, "%s changes the picture: %.4f on average", control, mean);
    tt_frame_release(without);
    CHECK(edited == 1, "%s counts as an edit", control);
  }
  set(&start);
  CHECK(difference(before, last, NULL) == 0, "back at the start the picture is the same");
  CHECK(edited == 0, "and the photo is not edited");

  // what was stored comes back
  for(unsigned seed = 1; seed <= 4; seed++)
  {
    random_values(&a, seed);
    if(!photo.raw) a.values[TT_TONE] = TT_AS_IN_FILE;
    // the original has the same crop and stands the same way
    tt_adjust framed = start;
    for(int c = TT_FRAME; c < TT_CONTROLS; c++) framed.values[c] = a.values[c];
    set(&framed);
    tt_frame *original = tt_frame_retain(last);
    set(&a);
    tt_frame *mine = tt_frame_retain(last);
    tt_show_original(e, true);
    tt_wait(e);
    CHECK(difference(original, last, NULL) == 0 && last->original, "the original is shown, with the crop: %g", difference(original, last, NULL));
    tt_frame_release(original);
    tt_show_original(e, false);
    tt_wait(e);
    CHECK(difference(mine, last, NULL) == 0 && !last->original, "and the changes again");
    tt_close(e);
    tt_wait(e);
    open_photo(path);
    CHECK(equal(&photo.adjust, &a) && equal(&photo.start, &start), "all values are stored");
    // haze is looked for in pieces that depend on how fast they go: single pixels can move a little, up to 1.6 of 256 steps
    double mean = 0;
    const double most = difference(mine, last, &mean);
    const bool hazy = a.values[TT_DEHAZE] != 0;
    CHECK(most <= (hazy ? 2.0 / 256 : 0) && mean <= (hazy ? 1.0 / 20000 : 0), "opened again it looks the same: %g, %g on average", most, mean);
    tt_frame_release(mine);
  }
  // a place that was picked becomes neutral
  a = start;
  a.values[TT_TONE] = photo.raw ? TT_SMOOTH : TT_AS_IN_FILE;
  set(&a);
  for(int k = 0; k < 3; k++)
  {
    const float x = 0.25f + 0.25f * k, y = 0.4f + 0.1f * k;
    white.answers = 0;
    tt_find_white(e, x, y);
    tt_wait(e);
    CHECK(white.answers == 1, "one answer");
    if(verbose) printf("         at %.2f %.2f: %s %.0f K %+.1f\n", x, y, white.found ? "found" : "nothing", white.temperature, white.tint);
    // without a tone mapping in between, the place itself can be measured. noise makes single pixels differ
    if(white.found && photo.raw)
    {
      tt_adjust b = a;
      b.values[TT_WHITE_CHOSEN] = 1;
      b.values[TT_TEMPERATURE] = white.temperature;
      b.values[TT_TINT] = white.tint;
      set(&b);
      float sum[3] = { 0 };
      for(int i = -3; i <= 3; i++)
        for(int j = -3; j <= 3; j++)
        {
          float rgb[3];
          look(x + (float)i / last->width, y + (float)j / last->height, rgb);
          for(int c = 0; c < 3; c++) sum[c] += rgb[c] / 49;
        }
      const float most = fmaxf(sum[0], fmaxf(sum[1], sum[2])), least = fminf(sum[0], fminf(sum[1], sum[2]));
      if(verbose) printf("         it is now %.3f %.3f %.3f\n", sum[0], sum[1], sum[2]);
      CHECK((most - least) / (most + 0.02f) < 0.15f, "a picked place is neutral: %.3f %.3f %.3f", sum[0], sum[1], sum[2]);
    }
  }
  const double t = now_ms();
  tt_find_white(e, -1, -1);
  tt_wait(e);
  printf("  automatic: %s %.0f K %+.1f in %.0f ms\n", white.found ? "found" : "nothing", white.temperature, white.tint, now_ms() - t);
  set(&start);
  tt_frame_release(before);
}

static void automatic(const char *path)
{
  if(!open_photo(path)) { failures++; return; }
  const float shot = photo.start.values[TT_TEMPERATURE], tint = photo.start.values[TT_TINT];
  tt_find_white(e, -1, -1);
  tt_wait(e);
  CHECK(white.found, "an answer for %s", path);
  // the other adjustments must not matter
  const float before = white.temperature;
  tt_adjust a = photo.start;
  a.values[TT_EXPOSURE] = -1.5f;
  a.values[TT_SHADOWS] = 100;
  a.values[TT_WHITE_CHOSEN] = 1;
  a.values[TT_TEMPERATURE] = 9000;
  set(&a);
  tt_close(e);
  open_photo(path);
  tt_find_white(e, -1, -1);
  tt_wait(e);
  CHECK(white.temperature == before, "the same after other changes: %.0f, %.0f", before, white.temperature);
  CHECK(fabs(1e6 / white.temperature - 1e6 / shot) < 50 && fabsf(white.tint - tint) < 20, "close to the camera's");
  printf("  %-24.24s as shot %5.0f K %+4.0f   automatic %5.0f K %+4.0f   apart %+4.0f mired %+4.0f\n",
         strrchr(path, '/') ? strrchr(path, '/') + 1 : path, shot, tint, white.temperature, white.tint,
         1e6 / white.temperature - 1e6 / shot, white.tint - tint);
}

/* where a part lies in the whole photo: against the whole photo, moved a little */
static void place(const char *path)
{
  if(!open_photo(path)) { failures++; return; }
  tt_frame *whole = tt_frame_retain(last);
  CHECK(whole->left == 0 && whole->top == 0 && fabsf(whole->whole_width - whole->shown_width) <= 1
        && fabsf(whole->whole_height - whole->shown_height) <= 1, "the whole photo starts at 0 and has its size: %.1f %.1f, %.0f x %.0f shown %d x %d", whole->left, whole->top, whole->whole_width, whole->whole_height, whole->shown_width, whole->shown_height);
  static const float views[][3] = { { 1, 0.3f, 0.6f }, { 1, 0.5f, 0.5f }, { 1, 0.02f, 0.97f }, { 2, 0.7f, 0.2f }, { 0.5f, 0.6f, 0.4f } };
  for(int n = 0; n < 5; n++)
  {
    const tt_view v = { 1200, 900, views[n][0], views[n][1], views[n][2] };
    tt_set_view(e, &v);
    tt_wait(e);
    const float width = last->whole_width, height = last->whole_height;
    CHECK(fabsf(width / (photo.width * views[n][0]) - 1) < 0.002f || fabsf(width / (photo.height * views[n][0]) - 1) < 0.002f,
          "the whole is %.0f x %.0f at zoom %.1f", width, height, views[n][0]);
    CHECK(last->left >= 0 && last->top >= 0 && last->left + last->shown_width <= width + 1 && last->top + last->shown_height <= height + 1,
          "inside the photo: %.0f %.0f", last->left, last->top);
    const float x = last->left + last->shown_width / 2, y = last->top + last->shown_height / 2;
    const bool edge = last->left < 2 || last->top < 2 || last->left + last->shown_width > width - 2 || last->top + last->shown_height > height - 2;
    CHECK(edge || (fabsf(x - v.center_x * width) < 2 && fabsf(y - v.center_y * height) < 2),
          "the middle is where it was asked for: %.0f %.0f, %.0f %.0f", x, y, v.center_x * width, v.center_y * height);
    // which move of the whole photo, in its own pixels, fits best?
    double best = INFINITY;
    int at[2] = { 0, 0 };
    const int step = fmaxf(1, width / whole->width);
    for(int dy = -3; dy <= 3; dy++)
      for(int dx = -3; dx <= 3; dx++)
      {
        double sum = 0;
        int count = 0;
        for(int row = 4 * step; row < last->height - 4 * step; row += 2 * step)
          for(int column = 4 * step; column < last->width - 4 * step; column += 2 * step)
          {
            const int px = (last->left + column) / width * whole->width + dx, py = (last->top + row) / height * whole->height + dy;
            if(px < 0 || py < 0 || px >= whole->width || py >= whole->height) continue;
            float mean = 0;
            for(int i = 0; i < step; i++)
              for(int j = 0; j < step; j++)
                mean += ((const __fp16 *)((const char *)last->pixels + (row + i - step / 2) * last->bytes_per_row))[4 * (column + j - step / 2) + 1];
            mean /= step * step;
            const float other = ((const __fp16 *)((const char *)whole->pixels + py * whole->bytes_per_row))[4 * px + 1];
            sum += fabs(cbrt(mean) - cbrt(other));
            count++;
          }
        if(count && sum / count < best) { best = sum / count; at[0] = dx; at[1] = dy; }
      }
    CHECK(abs(at[0]) <= 1 && abs(at[1]) <= 1, "zoom %.1f at %.2f %.2f shows that place, moved by %d %d, different by %.4f",
          views[n][0], v.center_x, v.center_y, at[0], at[1], best);
  }
  // two parts that overlap show the same there
  tt_set_view(e, &(tt_view){ 1200, 900, 1, 0.5f, 0.5f });
  tt_wait(e);
  tt_frame *a = tt_frame_retain(last);
  for(int n = 0; n < 4; n++)
  {
    tt_set_view(e, &(tt_view){ 1200, 900, 1, 0.5f + 0.0231f * n, 0.5f - 0.0317f * n });
    tt_wait(e);
    const int dx = last->left - a->left, dy = last->top - a->top;
    double best = INFINITY;
    int at[2] = { 0, 0 };
    for(int my = -2; my <= 2; my++)
      for(int mx = -2; mx <= 2; mx++)
      {
        double sum = 0;
        int count = 0;
        // not at the rims, where neighbors are missing
        for(int row = 40; row < last->height - 40; row += 3)
          for(int column = 40; column < last->width - 40; column += 3)
          {
            const int x = column + dx + mx, y = row + dy + my;
            if(x < 40 || y < 40 || x >= a->width - 40 || y >= a->height - 40) continue;
            sum += fabs((double)((const __fp16 *)((const char *)last->pixels + row * last->bytes_per_row))[4 * column + 1]
                        - ((const __fp16 *)((const char *)a->pixels + y * a->bytes_per_row))[4 * x + 1]);
            count++;
          }
        if(count && sum / count < best) { best = sum / count; at[0] = mx; at[1] = my; }
      }
    CHECK(at[0] == 0 && at[1] == 0 && best < 0.002, "moved by %d %d the parts fit, off by %d %d, different by %.5f", dx, dy, at[0], at[1], best);
  }
  tt_frame_release(a);
  tt_frame_release(whole);
  tt_set_view(e, &(tt_view){ 1600, 1000, 0, 0.5, 0.5 });
  tt_wait(e);
}

/* ------------------------------------------------------------- thumbnails */

static double thumbnail_mean;
static int32_t thumbnail_of;

static void on_thumbnail(void *c, const tt_thumbnail *t)
{
  double sum = 0;
  const uint8_t *p = t->pixels;
  for(int k = 0; p && k < t->width * t->height; k++) sum += p[4 * k + 1];
  thumbnail_of = t->id;
  thumbnail_mean = p ? sum / (t->width * t->height) : -1;
}

/* they show the photo as it is now, and do not take the raw data from the open photo */
static void thumbnails(const char *path)
{
  double means[4];
  if(!open_photo(path)) { failures++; return; }
  for(int k = 0; k < 4; k++)
  {
    tt_adjust a = photo.start;
    a.values[TT_EXPOSURE] = k == 1 ? 1.5f : k == 2 ? -1.5f : 0;
    set(&a);
    tt_render_thumbnail(e, photo.id, 440);
    tt_wait(e);
    means[k] = thumbnail_of == photo.id ? thumbnail_mean : -1;
  }
  CHECK(means[1] > means[0] + 10 && means[2] < means[0] - 10 && fabs(means[3] - means[0]) < 0.5,
        "thumbnails follow: %.1f, brighter %.1f, darker %.1f, back %.1f", means[0], means[1], means[2], means[3]);
}

/* ----------------------------------------------------------------- scopes */

typedef struct scopes_copy
{
  tt_scopes all;
  uint32_t histogram[1024];
  uint8_t *waveform[3], *vectorscope;
  double at;
} scopes_copy;
static scopes_copy scopes; // written on its own thread, read after tt_wait()
static int scopes_came;

static void on_scopes(void *c, const tt_scopes *s)
{
  scopes.at = now_ms();
  scopes_came++;
  scopes.all = *s;
  if(s->histogram) memcpy(scopes.histogram, s->histogram, sizeof(scopes.histogram));
  for(int k = 0; k < 3 && s->waveform[k]; k++)
  {
    const size_t size = (size_t)s->waveform_bytes_per_row * s->waveform_height;
    scopes.waveform[k] = realloc(scopes.waveform[k], size);
    memcpy(scopes.waveform[k], s->waveform[k], size);
  }
  if(s->vectorscope)
  {
    const size_t size = (size_t)s->vectorscope_size * s->vectorscope_size;
    scopes.vectorscope = realloc(scopes.vectorscope, size);
    memcpy(scopes.vectorscope, s->vectorscope, size);
  }
}

static scopes_copy take(void)
{
  scopes_copy copy = scopes;
  memset(&scopes, 0, sizeof(scopes));
  return copy;
}

static void drop(scopes_copy *s)
{
  for(int k = 0; k < 3; k++) free(s->waveform[k]);
  free(s->vectorscope);
}

/* how many of the 256 steps the average pixel lies away */
static double away(const uint32_t a[1024], const uint32_t b[1024], const int c)
{
  double na = 0, nb = 0, ga = 0, gb = 0, sum = 0;
  for(int k = 0; k < 256; k++) { na += a[4 * k + c]; nb += b[4 * k + c]; }
  for(int k = 0; k < 256; k++)
  {
    ga += a[4 * k + c] / na;
    gb += b[4 * k + c] / nb;
    sum += fabs(ga - gb);
  }
  return sum;
}

/* What the histogram should be, worked out here from the picture that is shown. */
static void expect_histogram(uint32_t histogram[1024])
{
  memset(histogram, 0, sizeof(uint32_t) * 1024);
  const int part = fmax(1, fmax(ceil(last->width / 1440.0), ceil(last->height / 900.0)));
  static const double to_srgb[3][3] = { { 1.660491, -0.587641, -0.072850 }, { -0.124550, 1.132900, -0.008349 }, { -0.018151, -0.100579, 1.118730 } };
  for(int y = 0; y < last->height / part; y++)
    for(int x = 0; x < last->width / part; x++)
    {
      double v[3] = { 0 };
      for(int i = 0; i < part * part; i++)
        for(int c = 0; c < 3; c++)
          v[c] += ((const __fp16 *)((const char *)last->pixels + (y * part + i / part) * last->bytes_per_row))[4 * (x * part + i % part) + c] / (double)(part * part);
      for(int c = 0; c < 3; c++)
      {
        double s = to_srgb[c][0] * v[0] + to_srgb[c][1] * v[1] + to_srgb[c][2] * v[2];
        s = s <= 0.0031308 ? 12.92 * s : 1.055 * pow(s, 1 / 2.4) - 0.055;
        histogram[4 * (int)(255 * fmin(1, fmax(0, s))) + c]++;
      }
    }
}

static void against(const char *what, const scopes_copy *a, const scopes_copy *b)
{
  double steps = 0, lines = 0, vector = 0;
  for(int c = 0; c < 3; c++) steps = fmax(steps, away(a->histogram, b->histogram, c));
  // the two can have different widths: compare the average of each eighth
  for(int c = 0; c < 3; c++)
    for(int part = 0; part < 8; part++)
      for(int row = 0; row < a->all.waveform_height; row++)
      {
        double v[2] = { 0, 0 };
        const scopes_copy *both[2] = { a, b };
        for(int n = 0; n < 2; n++)
        {
          const int width = both[n]->all.waveform_width, from = width * part / 8, to = width * (part + 1) / 8;
          for(int x = from; x < to; x++)
            v[n] += both[n]->waveform[c][row * both[n]->all.waveform_bytes_per_row + x] / (double)(to - from);
        }
        lines += fabs(v[0] - v[1]) / (3 * 8 * a->all.waveform_height);
      }
  const int size = a->all.vectorscope_size * a->all.vectorscope_size;
  double lit = 0;
  for(int k = 0; k < size; k++)
  {
    vector += abs(a->vectorscope[k] - b->vectorscope[k]);
    lit += a->vectorscope[k];
  }
  // the pictures were made smaller in other ways, which shows where there is noise
  CHECK(steps < 4 && lines < 8, "%s: histogram %.2f of 256 steps away", what, steps);
  printf("  %-24s histogram %.2f of 256 steps away, waveform %.2f of 255 different, vectorscope %.0f %%\n", what, steps, lines, 100 * vector / lit);
}

static void all_scopes(const char *path, const unsigned seed)
{
  tt_set_scopes(e, TT_HISTOGRAM | TT_WAVEFORM | TT_VECTORSCOPE);
  if(!open_photo(path)) { failures++; return; }
  printf("%s, settings %u\n", strrchr(path, '/') ? strrchr(path, '/') + 1 : path, seed);
  tt_adjust a = photo.start;
  if(seed)
  {
    // a third of the way, as far as a photo is still one
    tt_adjust far;
    random_values(&far, seed);
    for(int c = 0; c < TT_CONTROLS; c++)
    {
      float low, high;
      tt_control_name(c, &low, &high);
      const bool choice = high - low == 1 || c == TT_TONE || c == TT_GRAY_TONE;
      a.values[c] = choice ? far.values[c] : a.values[c] + 0.33f * (far.values[c] - a.values[c]);
    }
  }
  if(!photo.raw) a.values[TT_TONE] = TT_AS_IN_FILE;
  take();
  tt_drag_began(e);
  if(!seed) tt_set_view(e, &(tt_view){ 1601, 1001, 0, 0.5f, 0.5f });
  set(&a);
  CHECK(scopes.all.photo == photo.id && scopes.all.change == last->change && !scopes.all.hdr, "they belong to the picture shown");
  scopes_copy shown = take();
  uint32_t expected[1024];
  expect_histogram(expected);
  for(int c = 0; c < 3; c++)
    CHECK(away(shown.histogram, expected, c) < 0.1, "color %d is as worked out from the picture, %.3f of 256 steps away", c, away(shown.histogram, expected, c));
  tt_drag_ended(e);
  tt_wait(e);
  scopes_copy settled = take();
  CHECK(shown.vectorscope && settled.vectorscope, "they come during a drag and after it");
  if(!shown.vectorscope || !settled.vectorscope) return;
  against("in a drag and after it", &shown, &settled);
  // zoomed in they are still about the whole photo
  tt_set_view(e, &(tt_view){ 1600, 1000, 1, 0.3f, 0.4f });
  tt_wait(e);
  scopes_copy zoomed = take();
  // haze is only looked for at full size at 100 %
  float most = 0;
  for(int c = 0; c < 3; c++) most = fmaxf(most, away(zoomed.histogram, settled.histogram, c));
  CHECK(most <= (a.values[TT_DEHAZE] ? 0.5f : 0.0f), "zoomed in they are the same: %.2f steps away", most);
  tt_adjust b = a;
  tt_drag_began(e);
  scopes_came = 0;
  const double t = now_ms();
  for(int k = 0; k < 40; k++)
  {
    b.values[TT_EXPOSURE] = -1 + k / 20.0f;
    tt_set_adjust(e, photo.id, &b);
    usleep(16000);
  }
  printf("  zoomed in, %d times during a drag of %.0f ms\n", scopes_came, now_ms() - t);
  tt_drag_ended(e);
  tt_set_view(e, &(tt_view){ 1600, 1000, 0, 0.5f, 0.5f });

  // the same from a file that darktable-cli exports; EXPORT is a program that gets
  // the photo, its settings and the new file
  const char *program = getenv("EXPORT");
  if(program)
  {
    char settings[1200], file[1200], command[4000];
    set(&a);
    snprintf(settings, sizeof(settings), "%s/scopes.xmp", work);
    snprintf(file, sizeof(file), "%s/scopes-%u.pfm", work, seed);
    snprintf(command, sizeof(command), "'%s' '%s' '%s' '%s'", program, path, settings, file);
    tt_save_settings(e, settings);
    tt_wait(e);
    if(!system(command) && open_photo(file))
    {
      take();
      tt_drag_began(e);
      tt_set_view(e, &(tt_view){ 1440, 900, 0, 0.5f, 0.5f });
      tt_wait(e);
      scopes_copy exported = take();
      tt_drag_ended(e);
      against("darktable-cli's export", &exported, &settled);
      drop(&exported);
    }
    else { failures++; printf("  WRONG  no export\n"); }
    open_photo(path);
  }
  // in HDR the same picture, with another scale
  take();
  a = photo.start;
  a.values[TT_HDR] = 1;
  tt_set_headroom(e, 8);
  set(&a);
  CHECK(scopes.all.hdr && scopes.all.white > 0.6f && scopes.all.white < 0.7f, "in HDR white lies at %.3f", scopes.all.white);
  uint64_t above = 0, pixels = 0;
  for(int k = 0; k < 256; k++)
  {
    pixels += scopes.histogram[4 * k + 1];
    if(k > scopes.all.white * 255 + 1) above += scopes.histogram[4 * k + 1];
  }
  double share = 0;
  size_t count = 0;
  for(int y = 0; y < last->height; y++)
    for(int x = 0; x < last->width; x++, count++)
      share += ((const __fp16 *)((const char *)last->pixels + y * last->bytes_per_row))[4 * x + 1] > 1.03f;
  CHECK(fabs((double)above / pixels - share / count) < 0.01, "brighter than white: %.2f %% in the histogram, %.2f %% in the picture",
        100.0 * above / pixels, 100 * share / count);
  tt_set_headroom(e, 1);
  tt_set_scopes(e, 0);
  tt_wait(e);
  drop(&shown); drop(&settled); drop(&zoomed);
}

static int compare(const void *a, const void *b)
{
  const double d = *(const double *)a - *(const double *)b;
  return (d > 0) - (d < 0);
}

#define STEPS 40

/* from setting a slider to having the picture, one step after the other */
static void drag(const char *what, const tt_adjust *from, const tt_control c)
{
  float low, high;
  const char *control = tt_control_name(c, &low, &high);
  tt_adjust a = *from;
  double took[STEPS];
  tt_set_adjust(e, photo.id, &a);
  tt_wait(e);
  tt_focus_control(e, c); // the pointer is over the slider
  tt_wait(e);
  tt_drag_began(e);
  int smaller = 0;
  for(int k = 0; k < STEPS; k++)
  {
    a.values[c] = low + (high - low) * (0.3f + 0.4f * (k + 1) / STEPS);
    const double t = now_ms();
    tt_set_adjust(e, photo.id, &a);
    tt_wait(e);
    took[k] = now_ms() - t;
    smaller += last->reduced;
  }
  const double first = took[0], ended = now_ms();
  tt_drag_ended(e);
  tt_wait(e);
  const double sharp = now_ms() - ended;
  qsort(took, STEPS, sizeof(double), compare);
  int slow = 0;
  for(int k = 0; k < STEPS; k++) slow += took[k] >= 100;
  printf("  %-6s %-20s first %4.0f  median %3.0f  95 of 100 %3.0f  worst %4.0f ms  over 100: %2d  smaller %2d  sharp after %4.0f\n",
         what, control, first, took[STEPS / 2], took[(int)(STEPS * 0.95) - 1], took[STEPS - 1], slow, smaller, sharp);
}

static void speed(const char *path)
{
  const char *kinds = getenv("SCOPES"); // as many as the window shows: 1 + 2 + 4
  tt_set_scopes(e, kinds ? atoi(kinds) : 0);
  if(!open_photo(path)) { failures++; return; }
  printf("%s in %d x %d, scopes %s\n", strrchr(path, '/') ? strrchr(path, '/') + 1 : path, last->shown_width, last->shown_height, kinds ? kinds : "0");
  static const tt_control sliders[] = { TT_EXPOSURE, TT_CONTRAST, TT_HIGHLIGHTS, TT_SHADOWS, TT_WHITES, TT_BLACKS, TT_TEMPERATURE,
                                        TT_TINT, TT_SHADOWS_HUE, TT_MIDS_STRENGTH, TT_HIGHS_BRIGHTNESS, TT_OVERALL_BRIGHTNESS,
                                        TT_VIBRANCE, TT_SATURATION, TT_MIDDLE, TT_GRAY_RED, TT_GRAY_BLUE };
  for(int heavy = 0; heavy < 2; heavy++)
    for(int k = 0; k < (int)(sizeof(sliders) / sizeof(*sliders)); k++)
    {
      tt_adjust a = photo.start;
      a.values[TT_WHITE_CHOSEN] = sliders[k] == TT_TEMPERATURE || sliders[k] == TT_TINT;
      if(sliders[k] == TT_SHADOWS_HUE) a.values[TT_SHADOWS_STRENGTH] = 40;
      if(heavy)
      {
        random_values(&a, 5);
        a.values[TT_TONE] = TT_FILMIC;
      }
      a.values[TT_BLACK_AND_WHITE] = sliders[k] >= TT_GRAY_RED && sliders[k] <= TT_GRAY_BLUE;
      drag(heavy ? "heavy" : "light", &a, sliders[k]);
    }
}

static void on_saved(void *c, const char *path, const char *error)
{
  if(error) { failures++; printf("  WRONG  %s: %s\n", path, error); }
}

/* the photo with many adjustments, and the same as an XMP file for darktable-cli */
/* seed 0: as it is in the library, such as a copy of the app's own */
static void export(const char *path, const unsigned seed)
{
  char file[1200];
  if(!open_photo(path)) { failures++; return; }
  if(seed)
  {
    tt_adjust a = { 0 };
    random_values(&a, seed);
    if(!photo.raw) a.values[TT_TONE] = TT_AS_IN_FILE;
    set(&a);
  }
  else
  {
    int changed = 0;
    for(int k = 0; k < TT_CONTROLS; k++) changed += photo.adjust.values[k] != photo.start.values[k];
    printf("%d controls changed in the library\n", changed);
    if(!changed) failures++;
  }
  snprintf(file, sizeof(file), "%s/ours.tif", work);
  tt_export(e, file);
  tt_wait(e);
  snprintf(file, sizeof(file), "%s/ours.xmp", work);
  tt_save_settings(e, file);
  tt_wait(e);
}

int main(int argc, char **argv)
{
  if(argc < 5) return 2;
  setlinebuf(stdout);
  char config[1024], cache[1024];
  const char *library = getenv("LIBRARY");
  snprintf(config, sizeof(config), "%s/config", argv[2]);
  snprintf(cache, sizeof(cache), "%s/cache", argv[2]);
  snprintf(work, sizeof(work), "%s", argv[3]);
  const char *options[] = { "--conf", "plugins/imageio/format/tiff/bpp=32", NULL };
  const tt_config settings = { .engine_dir = argv[1], .config_dir = config, .cache_dir = cache, .options = options,
                               .library = library ? library : ":memory:" };
  const tt_callbacks callbacks = { .started = on_started, .opened = on_opened, .frame = on_frame,
                                   .saved = on_saved, .adjusted = on_adjusted, .white = on_white, .scopes = on_scopes,
                                   .thumbnail = on_thumbnail };
  e = tt_start(&settings, &callbacks, NULL);
  if(!e) return 2;
  tt_set_headroom(e, 1000);
  tt_set_view(e, &(tt_view){ 1600, 1000, 0, 0.5, 0.5 });
  tt_wait(e);
  bool photos = false, only_white = false, speeds = false;
  for(int k = 4; k < argc; k++)
  {
    if(!strcmp(argv[k], "-v")) verbose = true;
    else if(photos) a_photo(argv[k]);
    else if(!strcmp(argv[k], "export") && k + 2 < argc) { export(argv[k + 2], atoi(argv[k + 1])); k += 2; }
    else if(speeds) speed(argv[k]);
    else if(!strcmp(argv[k], "thumbnails") && k + 1 < argc) thumbnails(argv[++k]);
    else if(!strcmp(argv[k], "scopes") && k + 2 < argc) { tt_set_headroom(e, 1); all_scopes(argv[k + 2], atoi(argv[k + 1])); k += 2; }
    else if(!strcmp(argv[k], "place") && k + 1 < argc) place(argv[++k]);
    else if(!strcmp(argv[k], "speed")) { speeds = true; tt_set_view(e, &(tt_view){ 2400, 1600, 0, 0.5, 0.5 }); tt_set_headroom(e, 1); }
    else if(only_white && strchr(argv[k], '/')) automatic(argv[k]);
    else if(!strcmp(argv[k], "curves")) curves();
    else if(!strcmp(argv[k], "contrast")) contrast();
    else if(!strcmp(argv[k], "white")) whites();
    else if(!strcmp(argv[k], "gray")) gray();
    else if(!strcmp(argv[k], "auto")) only_white = true;
    else if(!strcmp(argv[k], "photo")) photos = true;
    else { printf("unknown suite %s\n", argv[k]); failures++; }
  }
  tt_frame_release(last);
  tt_stop(e);
  printf("%d checks, %d wrong\n", checks, failures);
  return failures > 0;
}

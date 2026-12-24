/*
    Test program for the Timor bridge's curves and point colors. Uses only its public header.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* curves_test ENGINE_DIR DATA_DIR WORK_DIR [-v] suite...
 *
 *   tone       the tone curves on a gray scale, also far above white
 *   places     where each place of a photo is on the curves
 *   color      chroma and the color curves on fields of many colors
 *   points     point color: what it reaches, and that several add up
 *   gray       black and white after the color curves
 *   speed PHOTO   how long each drag takes
 *                 PACE=16 in the environment: a new value every 16 ms, as from a mouse
 *   clicks PHOTO  that a click for a color gets its answer, whatever is being rendered
 *   histograms PHOTO  what is drawn behind each curve
 *   inside PHOTO  that behind an area's curve only what is in the area is counted
 *   look "VALUES" PHOTO OUT.pfm   one picture, VALUES as in the library
 */

#include "helpers.h"

static struct { int answers; bool found; float hue, chroma, lightness; } color;
static struct { int answers; tt_curve curve; float from, to, histogram[TT_CURVE_STEPS], *places; int width, height; } about;

static void on_color(void *c, int32_t id, bool found, float hue, float chroma, float lightness)
{
  color.answers++;
  color.found = found;
  color.hue = hue;
  color.chroma = chroma;
  color.lightness = lightness;
}

static void on_curve(void *c, const tt_curve_photo *p)
{
  about.answers++;
  about.curve = p->curve;
  about.from = p->from;
  about.to = p->to;
  about.width = p->width;
  about.height = p->height;
  memcpy(about.histogram, p->histogram, sizeof(about.histogram));
  free(about.places);
  about.places = malloc(sizeof(float) * p->width * p->height);
  memcpy(about.places, p->places, sizeof(float) * p->width * p->height);
}

static struct { int answers, width, height; uint8_t *pixels; } mask;

static void on_mask(void *c, const tt_mask_picture *m)
{
  if(m->small) return;
  mask.answers++;
  mask.width = m->width;
  mask.height = m->height;
  mask.pixels = realloc(mask.pixels, (size_t)m->width * m->height);
  memcpy(mask.pixels, m->pixels, (size_t)m->width * m->height);
}

static void on_places(void *c, const tt_places *p) {} // without it the engine does not look for them, and there are no masks

static const char *NAMES[TT_CURVES] = { "rgb-curve", "red-curve", "green-curve", "blue-curve", "chroma-curve",
                                        "hue-hue", "hue-sat", "hue-lum", "lum-sat", "sat-sat", "sat-lum" };

static tt_shape shape(const int count, const float *xy)
{
  tt_shape s = { .count = count };
  for(int k = 0; k < count; k++) { s.x[k] = xy[2 * k]; s.y[k] = xy[2 * k + 1]; }
  return s;
}
#define SHAPE(...) shape(sizeof((float[]){ __VA_ARGS__ }) / sizeof(float) / 2, (float[]){ __VA_ARGS__ })

static float curve_at(const tt_curve which, const tt_shape *s, const float x)
{
  float y[2];
  tt_curve_values(which, s, 0, x, x, 1, y);
  return y[0];
}

/* ------------------------------------------------------------- gray scale */

#define COLUMNS 16
#define ROWS 8
#define FIELDS (COLUMNS * ROWS)

/* light from 0.001 to 15 times white */
static float field_light(const int field) { return 0.001f * powf(15000.0f, field / (FIELDS - 1.0f)); }
static void gray_field(const int x, const int y, float rgb[3])
{
  rgb[0] = rgb[1] = rgb[2] = field_light(y / 60 * COLUMNS + x / 60);
}
static void warm_field(const int x, const int y, float rgb[3])
{
  const float l = field_light(y / 60 * COLUMNS + x / 60);
  rgb[0] = l; rgb[1] = 0.5f * l; rgb[2] = 0.2f * l;
}

static bool open_fields(const char *name, const int columns, const int rows, void (*field)(int, int, float *))
{
  char path[1100];
  snprintf(path, sizeof(path), "%s/%s.pfm", work, name);
  write_pfm(path, columns * 60, rows * 60, field);
  if(open_photo(path)) return true;
  failures++;
  printf("%s cannot be opened\n", path);
  return false;
}

static void field(const int k, const int columns, const int rows, float rgb[3])
{
  look((k % columns + 0.5f) / columns, (k / columns + 0.5f) / rows, rgb);
}

/* how far the picture is from what the curves say, in steps of a 0 to 1 sRGB scale */
static void color_field_of(const int x, const int y, float rgb[3]);
static float without[FIELDS][3]; // the fields as they are without curves
static double tone_error(const tt_adjust *a, int *where)
{
  double most = 0;
  for(int k = 0; k < FIELDS; k++)
  {
    float rgb[3], in[3];
    field(k, COLUMNS, ROWS, rgb);
    memcpy(in, without[k], sizeof(in));
    const tt_shape *all = &a->curves[TT_CURVE_RGB];
    if(all->count && a->values[TT_PRESERVE_COLOR])
    {
      const float l = a->values[TT_PRESERVE_COLOR] == TT_PRESERVE_BY_BRIGHTEST ? fmaxf(in[0], fmaxf(in[1], in[2]))
        : 0.2790f * in[0] + 0.6753f * in[1] + 0.0456f * in[2]; // as darktable, of BT.2020 at D50
      const float more = tt_curve_to_light(curve_at(TT_CURVE_RGB, all, tt_curve_from_light(l))) / l;
      for(int c = 0; c < 3; c++) in[c] *= more;
    }
    else if(all->count)
      for(int c = 0; c < 3; c++) in[c] = tt_curve_to_light(curve_at(TT_CURVE_RGB, all, tt_curve_from_light(in[c])));
    for(int c = 0; c < 3; c++)
    {
      const tt_shape *own = &a->curves[TT_CURVE_RED + c];
      const float wanted = own->count ? curve_at(TT_CURVE_RED + c, own, tt_curve_from_light(in[c])) : tt_curve_from_light(in[c]);
      const double error = fabs(tt_curve_from_light(rgb[c]) - wanted);
      if(wanted < 3.1f && error > most) { most = error; *where = k; }
    }
  }
  return most;
}

static void tone(void)
{
  static const struct { const char *name; float xy[2 * TT_CURVE_POINTS]; int count; double enough; } shapes[] = {
    { "a little brighter", { 0, 0, 0.5, 0.6, 1, 1 }, 3, 1.0 },
    { "strong S", { 0, 0, 0.25, 0.1, 0.75, 0.9, 1, 1 }, 4, 1.0 },
    { "very strong S", { 0, 0, 0.4, 0.08, 0.6, 0.92, 1, 1 }, 4, 3.1 },
    { "matt, ends moved", { 0, 0.12, 0.5, 0.5, 1, 0.9 }, 3, 1.0 },
    { "cut at both ends", { 0.1, 0, 0.9, 1 }, 2, 1.0 },
    { "negative", { 0, 1, 1, 0 }, 2, 1.0 },
    { "flat at white", { 0, 0, 0.6, 0.8, 0.9, 0.97, 1, 0.98 }, 4, 1.0 },
    { "points above white", { 0, 0, 0.5, 0.45, 1, 0.9, 1.5, 1.2, 2.4, 1.6 }, 5, 3.1 },
    { "brighter above white", { 0, 0, 1, 1, 1.4, 1.8, 2, 2.4 }, 4, 3.1 },
    { "14 points", { 0, 0, 0.05, 0.02, 0.1, 0.13, 0.2, 0.15, 0.3, 0.38, 0.4, 0.39, 0.5, 0.6, 0.6, 0.61, 0.7, 0.8, 0.8, 0.81, 0.9, 0.93, 1, 0.95, 1.6, 1.5, 2.4, 2.6 }, 14, 3.1 },
  };
  printf("Tone curves: the largest error, on a scale of 255 steps from black to white\n");
  for(int warm = 0; warm < 2; warm++)
  {
    if(!open_fields(warm ? "warm" : "gray", COLUMNS, ROWS, warm ? warm_field : gray_field)) return;
    tt_adjust start = photo.start;
    start.values[TT_HDR] = 1;
    set(&start);
    int where = 0;
    for(int k = 0; k < FIELDS; k++) field(k, COLUMNS, ROWS, without[k]);
    CHECK(fabsf(without[FIELDS - 1][0] / field_light(FIELDS - 1) - 1) < (warm ? 0.3f : 0.002f), "the brightest field is %.2f", without[FIELDS - 1][0]);
    for(size_t k = 0; k < sizeof(shapes) / sizeof(*shapes); k++)
      for(int kind = 0; kind < 5; kind++)
      {
        static const char *kinds[] = { "RGB", "RGB, color preserved", "blue", "RGB and red", "RGB, color preserved as in the first version" };
        if((kind == 1 || kind == 4) && !warm) continue;
        tt_adjust a = start;
        const tt_shape s = shape(shapes[k].count, shapes[k].xy);
        a.values[TT_PRESERVE_COLOR] = kind == 1 ? TT_PRESERVE_BY_BRIGHTEST : kind == 4 ? TT_PRESERVE_BY_LOOKS : TT_EACH_COLOR;
        a.curves[kind == 2 ? TT_CURVE_BLUE : TT_CURVE_RGB] = s;
        if(kind == 3) a.curves[TT_CURVE_RED] = SHAPE(0, 0, 0.4, 0.5, 1, 1);
        set(&a);
        const double error = tone_error(&a, &where) * 255;
        CHECK(error < shapes[k].enough, "%s, %s, %s: %.2f at %.3f", warm ? "warm" : "gray", shapes[k].name, kinds[kind], error, field_light(where));
      }
    // the scale is 1 for a screen without HDR: the same up to white, and white is the end
    tt_adjust a = photo.start;
    a.curves[TT_CURVE_RGB] = shape(4, shapes[1].xy);
    a.values[TT_PRESERVE_COLOR] = 0;
    a.values[TT_HDR] = 1;
    set(&a);
    float hdr[FIELDS][3], sdr[FIELDS][3];
    for(int k = 0; k < FIELDS; k++) field(k, COLUMNS, ROWS, hdr[k]);
    a.values[TT_HDR] = 0;
    set(&a);
    double most = 0;
    for(int k = 0; k < FIELDS; k++)
    {
      field(k, COLUMNS, ROWS, sdr[k]);
      if(field_light(k) < 0.98f)
        for(int c = 0; c < 3; c++) most = fmax(most, fabs(tt_curve_from_light(hdr[k][c]) - tt_curve_from_light(sdr[k][c])));
    }
    CHECK(most < 0.004, "up to white it is the same with and without HDR: %.2f", most * 255);
    CHECK(sdr[FIELDS - 1][0] <= 1.001f && hdr[FIELDS - 1][0] > 10, "the brightest is %.2f without HDR and %.2f with it", sdr[FIELDS - 1][0], hdr[FIELDS - 1][0]);
    // the panel's switch, and black and white, where only RGB counts
    a.values[TT_HDR] = 1;
    a.values[TT_TONE_CURVES] = 0;
    set(&a);
    CHECK(tone_error(&start, &where) < 0.001, "switched off they do nothing");
  }
}

/* where the engine says the fields are on the curves */
static void places(void)
{
  if(!open_fields("gray", COLUMNS, ROWS, gray_field)) return;
  tt_adjust a = photo.start;
  a.values[TT_HDR] = 1;
  for(int curved = 0; curved < 2; curved++)
    for(int c = 0; c <= TT_CURVE_BLUE; c++)
    {
      // the curves before this one move the place, and a scale for HDR must not
      a.curves[TT_CURVE_RGB] = curved ? SHAPE(0, 0, 0.5, 0.6, 1, 1.4) : SHAPE(0, 0);
      if(!curved) a.curves[TT_CURVE_RGB].count = 0;
      set(&a);
      about.answers = 0;
      tt_watch_curves(e, 1 << c);
      const double t = now_ms();
      tt_wait(e);
      const double took = now_ms() - t;
      CHECK(about.answers == 1 && about.curve == c && about.from == 0 && about.to > 3, "%s: one answer in %.0f ms, %d x %d", NAMES[c], took, about.width, about.height);
      double most = 0;
      for(int k = 0; k < FIELDS; k++)
      {
        const float in = tt_curve_from_light(field_light(k));
        const float wanted = curved && c ? curve_at(TT_CURVE_RGB, &a.curves[TT_CURVE_RGB], in) : in;
        const float is = about.places[(int)((k / COLUMNS + 0.5f) / ROWS * about.height) * about.width + (int)((k % COLUMNS + 0.5f) / COLUMNS * about.width)];
        if(wanted < 3.2f) most = fmax(most, fabs(is - wanted));
      }
      CHECK(most < 0.02, "%s: each field is where it should be, %.4f off", NAMES[c], most);
      tt_watch_curves(e, 0);
    }
  if(!open_fields("colors", 24, 8, color_field_of)) return;
  a = photo.start;
  set(&a);
  tt_watch_curves(e, 1 << TT_HUE_LUM);
  tt_wait(e);
  double sum = 0, most = 0;
  for(int k = 0; k < TT_CURVE_STEPS; k++) sum += about.histogram[k];
  for(int k = 24 * 3; k < 24 * 8; k++)
  {
    const float is = about.places[(int)((k / 24 + 0.5f) / 8 * about.height) * about.width + (int)((k % 24 + 0.5f) / 24 * about.width)];
    const double d = fabs(is - k % 24 / 24.0);
    most = fmax(most, fmin(d, 1 - d));
  }
  CHECK(about.places[about.width / 2] == -1, "gray has no hue");
  CHECK(most < 0.004, "each color is at its hue, %.2f degrees off", most * 360);
  CHECK(sum > 0.5 * about.width * about.height, "the histogram has them all");
  // a curve that begins at each of these places reaches the colors that are beyond it,
  // also when another curve comes before it
  for(int c = TT_SAT_SAT; c <= TT_SAT_LUM; c++)
  {
    if(c == TT_SAT_LUM) a.curves[TT_HUE_LUM] = SHAPE(0.2, 0, 0.3, -0.3, 0.4, 0);
    a.curves[c].count = 0;
    set(&a);
    tt_watch_curves(e, 1 << c);
    tt_wait(e);
    float at[24 * 8] = { 0 };
    for(int k = 0; k < 24 * 8; k++)
      at[k] = about.places[(int)((k / 24 + 0.5f) / 8 * about.height) * about.width + (int)((k % 24 + 0.5f) / 24 * about.width)];
    static float old[24 * 8][3], new[24 * 8][3];
    for(int k = 0; k < 24 * 8; k++) field(k, 24, 8, old[k]);
    int wrong = 0, beyond = 0;
    for(float x = 0.2f; x < 0.9f; x += 0.2f)
    {
      a.curves[c] = SHAPE(x, 0, x + 0.02f, -0.8);
      set(&a);
      tt_wait(e);
      for(int k = 0; k < 24 * 8; k++)
      {
        double change = 0;
        field(k, 24, 8, new[k]);
        for(int i = 0; i < 3; i++) change = fmax(change, fabs(new[k][i] - old[k][i]));
        if(at[k] > x + 0.03f) beyond++;
        if(at[k] < x - 0.01f ? change > 2e-3 : at[k] > x + 0.03f && change < 2e-3) { if(!wrong++) printf("  field %d is at %.3f, x %.2f, change %.5f\n", k, at[k], x, change); }
      }
    }
    CHECK(!wrong && beyond > 50, "%s: %d of %d colors beyond a place are where they should not be", NAMES[c], wrong, beyond);
    a.curves[c].count = 0;
  }
  tt_watch_curves(e, 0);
}

/* a click in the photo is answered at any time, also while something else is rendered */
static void clicks(const char *path)
{
  if(!open_photo(path)) { failures++; return; }
  tt_adjust a = photo.start;
  int colors = 0, whites = 0, curves = 0;
  for(int k = 0; k < 40; k++)
  {
    a.values[TT_EXPOSURE] = 0.02f * k;
    tt_set_adjust(e, photo.id, &a);
    tt_wait(e);
    // the pointer passes another control, for which something is prepared, and then clicks
    tt_focus_control(e, k % 4 < 2 ? TT_PART_POINT(0) : TT_EXPOSURE);
    usleep(1500 * k);
    color.answers = white.answers = about.answers = 0;
    color.found = white.found = false;
    if(k % 2) tt_find_color(e, 0.4f, 0.5f);
    else tt_find_white(e, 0.4f, 0.5f);
    if(k % 4 > 1) tt_watch_curves(e, 1 << TT_HUE_SAT);
    tt_wait(e);
    colors += k % 2 && !(color.answers == 1 && color.found);
    whites += !(k % 2) && !(white.answers == 1 && white.found);
    curves += k % 4 > 1 && about.answers != 1;
    tt_watch_curves(e, 0);
  }
  CHECK(!colors && !whites && !curves, "clicks while it renders, unanswered: %d of 20 colors, %d of 20 white, %d of 20 curves", colors, whites, curves);
}

/* ----------------------------------------------------------------- colors */

/* 24 hues, from hardly any color to a strong one, and in three brightnesses */
#define HUES 24
#define STEPS 8
static void lab_to_rgb(const double L, const double C, const double turn, float rgb[3])
{
  // CIE Lab at D50 to linear sRGB, which is what a PFM file has
  const double fy = (L + 16) / 116, fx = fy + C * cos(2 * M_PI * turn) / 500, fz = fy - C * sin(2 * M_PI * turn) / 200;
  const double f[3] = { fx, fy, fz }, white[3] = { 0.9642, 1, 0.8249 };
  static const double m[3][3] = { { 3.1338564, -1.6168668, -0.4906148 }, { -0.9787686, 1.9161416, 0.0334541 }, { 0.0719452, -0.2289913, 1.4052427 } };
  double xyz[3];
  for(int c = 0; c < 3; c++) xyz[c] = white[c] * (f[c] > 6.0 / 29 ? f[c] * f[c] * f[c] : 3 * 36.0 / 841 * (f[c] - 4.0 / 29));
  for(int c = 0; c < 3; c++) rgb[c] = m[c][0] * xyz[0] + m[c][1] * xyz[1] + m[c][2] * xyz[2];
}

static void rgb_to_lab(const float rgb[3], double *L, double *C, double *turn)
{
  static const double m[3][3] = { { 0.6734241, 0.1656411, 0.1251286 }, { 0.2790177, 0.6753402, 0.0456377 }, { -0.0019300, 0.0299784, 0.7973330 } };
  static const double white[3] = { 0.9642, 1, 0.8249 };
  double f[3];
  for(int c = 0; c < 3; c++)
  {
    const double t = (m[c][0] * rgb[0] + m[c][1] * rgb[1] + m[c][2] * rgb[2]) / white[c];
    f[c] = t > 216.0 / 24389 ? cbrt(t) : t * 841 / 108 + 4.0 / 29;
  }
  const double a = 500 * (f[0] - f[1]), b = 200 * (f[1] - f[2]);
  *L = 116 * f[1] - 16;
  *C = hypot(a, b);
  *turn = atan2(b, a) / (2 * M_PI);
  if(*turn < 0) *turn += 1;
}

static double field_chroma(const int row) { return row ? 6.0 * row : 0.0; } // 0 to 42
static void color_field(const int x, const int y, float rgb[3])
{
  lab_to_rgb(55, field_chroma(y / 60), (x / 60) / (double)HUES, rgb);
}

static void color_field_of(const int x, const int y, float rgb[3]) { color_field(x, y, rgb); }

static double apart(const double a, const double b) // of two hues, in degrees
{
  const double d = fabs(a - b) * 360;
  return fmin(d, 360 - d);
}

static void colors(void)
{
  if(!open_fields("colors", HUES, STEPS, color_field)) return;
  const tt_adjust start = photo.start;
  double L[HUES * STEPS], C[HUES * STEPS], h[HUES * STEPS], L2, C2, h2;
  float rgb[3];
  for(int k = 0; k < HUES * STEPS; k++)
  {
    field(k, HUES, STEPS, rgb);
    rgb_to_lab(rgb, &L[k], &C[k], &h[k]);
  }
  printf("Color curves\n");
  CHECK(fabs(L[100] - 55) < 0.3 && fabs(C[100] - field_chroma(100 / HUES)) < 0.3, "the fields are as drawn: L %.2f C %.2f", L[100], C[100]);

  // each hue curve: a hill in the greens, and one over the end of the axis
  for(int which = TT_HUE_HUE; which <= TT_HUE_LUM; which++)
    for(int around = 0; around < 2; around++)
      for(int sign = -1; sign <= 1; sign += 2)
      {
        tt_adjust a = start;
        a.curves[which] = around ? SHAPE(0, sign * 0.6f, 0.1, 0, 0.9, 0) : SHAPE(0.25, 0, 0.375, sign * 0.6f, 0.5, 0);
        set(&a);
        double worst = 0, still = 0, gray = 0;
        for(int k = 0; k < HUES * STEPS; k++)
        {
          field(k, HUES, STEPS, rgb);
          rgb_to_lab(rgb, &L2, &C2, &h2);
          const double y = curve_at(which, &a.curves[which], h[k]);
          if(k < HUES) gray = fmax(gray, fmax(fabs(L2 - L[k]), C2));
          else if(C[k] > 13)
          {
            const double wanted_L = which == TT_HUE_LUM ? L[k] * exp2(y) : L[k];
            const double wanted_C = which == TT_HUE_SAT ? C[k] * (1 + y) : C[k];
            const double wanted_h = which == TT_HUE_HUE ? h[k] + 0.25 * y : h[k];
            const double error = fmax(fmax(fabs(L2 - wanted_L), fabs(C2 - wanted_C)), C2 > 3 ? apart(h2, wanted_h) * M_PI / 180 * C2 : 0);
            if(y == 0) still = fmax(still, error); else worst = fmax(worst, error);
          }
        }
        CHECK(worst < 1.5, "%s %+d%s: wrong by %.2f at the most (Lab)", NAMES[which], sign, around ? ", around the end" : "", worst);
        CHECK(still < 0.3, "%s: other hues stay: %.2f", NAMES[which], still);
        CHECK(gray < 0.1, "%s: gray stays: %.3f", NAMES[which], gray);
      }

  // the same with softness, against the drawn curve
  for(int softness = 30; softness <= 100; softness += 70)
  {
    tt_adjust a = start;
    a.curves[TT_HUE_LUM] = SHAPE(0.05, 0, 0.1, -0.5, 0.15, 0, 0.6, 0.4, 0.8, 0);
    a.values[TT_SOFTNESS] = softness;
    set(&a);
    double worst = 0;
    for(int k = HUES; k < HUES * STEPS; k++)
    {
      float y[1];
      if(C[k] < 13) continue;
      tt_curve_values(TT_HUE_LUM, &a.curves[TT_HUE_LUM], softness, h[k], h[k], 1, y);
      field(k, HUES, STEPS, rgb);
      rgb_to_lab(rgb, &L2, &C2, &h2);
      worst = fmax(worst, fabs(L2 - L[k] * exp2(y[0])));
    }
    CHECK(worst < 1.0, "softness %d: as drawn, wrong by %.2f", softness, worst);
  }

  // chroma: more, less, and none
  static const float factors[] = { 0, 0.5, 1.6 };
  for(int f = 0; f < 3; f++)
  {
    tt_adjust a = start;
    a.curves[TT_CURVE_CHROMA] = factors[f] > 1 ? SHAPE(0, 0, 0.5, 0.8, 1, 1) : SHAPE(0, 0, 1, factors[f]);
    set(&a);
    double dark = 0, turned = 0, wrong = 0;
    for(int k = 0; k < HUES * STEPS; k++)
    {
      field(k, HUES, STEPS, rgb);
      rgb_to_lab(rgb, &L2, &C2, &h2);
      dark = fmax(dark, fabs(L2 - L[k]));
      if(C2 > 5 && C[k] > 5) turned = fmax(turned, apart(h2, h[k]));
      if(factors[f] < 1) wrong = fmax(wrong, fabs(C2 - factors[f] * C[k]));
      else if(C2 < C[k] - 0.1) wrong = 99;
    }
    printf("  chroma x %.1f: brightness moves by up to %.1f (L*), hue by up to %.1f degrees, chroma is off by up to %.1f\n", factors[f], dark, turned, wrong);
    CHECK(wrong < 12, "chroma x %.1f does what it says", factors[f]);
  }

  // lum vs sat, sat vs sat, sat vs lum
  for(int which = TT_LUM_SAT; which <= TT_SAT_LUM; which++)
    for(int sign = -1; sign <= 1; sign += 2)
    {
      tt_adjust a = start;
      a.curves[which] = SHAPE(0, sign * 0.5f, 1, sign * 0.5f);
      set(&a);
      double most = 0, least = 9, gray = 0;
      for(int k = 0; k < HUES * STEPS; k++)
      {
        field(k, HUES, STEPS, rgb);
        rgb_to_lab(rgb, &L2, &C2, &h2);
        if(k < HUES) gray = fmax(gray, which == TT_SAT_LUM ? 0 : C2);
        else if(k >= 3 * HUES)
        {
          const double factor = which == TT_SAT_LUM ? L2 / L[k] : C2 / C[k];
          most = fmax(most, factor);
          least = fmin(least, factor);
        }
      }
      printf("  %s %+.1f: %s x %.2f to %.2f\n", NAMES[which], sign * 0.5, which == TT_SAT_LUM ? "brightness" : "chroma", least, most);
      CHECK(sign > 0 ? least > 1.05 : most < 0.95, "%s %+d has the right direction everywhere", NAMES[which], sign);
      CHECK(gray < 0.1, "gray has no color: %.3f", gray);
    }
}

/* ------------------------------------------------------------ point color */

static tt_point pick(const int k)
{
  tt_find_color(e, (k % HUES + 0.5f) / HUES, (k / HUES + 0.5f) / STEPS);
  tt_wait(e);
  return (tt_point){ .state = color.found ? TT_POINT_ON : TT_NO_POINT, .hue = color.hue, .chroma = color.chroma,
                     .lightness = color.lightness, .range = 50 };
}

static void all_fields(float rgb[HUES * STEPS][3])
{
  for(int k = 0; k < HUES * STEPS; k++) field(k, HUES, STEPS, rgb[k]);
}

static double most_apart(const float a[HUES * STEPS][3], const float b[HUES * STEPS][3])
{
  double most = 0;
  for(int k = 0; k < HUES * STEPS; k++)
    for(int c = 0; c < 3; c++) most = fmax(most, fabs(tt_curve_from_light(a[k][c]) - tt_curve_from_light(b[k][c])) * 255);
  return most;
}

static void points(void)
{
  if(!open_fields("colors", HUES, STEPS, color_field)) return;
  tt_adjust start = photo.start;
  start.values[TT_HDR] = 1;
  set(&start);
  static float before[HUES * STEPS][3], after[HUES * STEPS][3], other[HUES * STEPS][3], third[HUES * STEPS][3];
  all_fields(before);
  printf("Point color\n");
  double L, C, h, L2, C2, h2;

  // what one point reaches, for three ranges, and that the rest stays exactly
  for(int k = 5 * HUES + 1; k < 6 * HUES; k += 5)
  {
    rgb_to_lab(before[k], &L, &C, &h);
    tt_point p = pick(k);
    float swatch[3];
    tt_point_color(&p, swatch);
    CHECK(p.state == TT_POINT_ON, "a color is found");
    double off = 0;
    for(int c = 0; c < 3; c++) off = fmax(off, fabs(tt_curve_from_light(fmaxf(before[k][c], 0)) - swatch[c]));
    if(verbose) printf("         hue %3.0f is %s, swatch %.2f %.2f %.2f\n", h * 360, tt_color_name(swatch), swatch[0], swatch[1], swatch[2]);
    int reached[3];
    for(int r = 0; r < 3; r++)
    {
      tt_adjust a = start;
      p.range = 50 * r;
      p.turn = 60;
      a.points[0] = p;
      set(&a);
      all_fields(after);
      reached[r] = 0;
      for(int j = 0; j < HUES * STEPS; j++)
        reached[r] += hypot(after[j][0] - before[j][0], after[j][1] - before[j][1]) > 0.002;
      rgb_to_lab(after[k], &L2, &C2, &h2);
      CHECK(apart(h2, h) > 40 && apart(h2, h) < 80, "range %.0f: the color itself turns by %.0f degrees", p.range, apart(h2, h));
      double gray = 0;
      for(int j = 0; j < HUES; j++)
        for(int c = 0; c < 3; c++) gray = fmax(gray, fabs(after[j][c] - before[j][c]));
      CHECK(gray < 1e-3, "range %.0f: gray stays: %g", p.range, gray);
      const int across = 5 * HUES + (k - 5 * HUES + HUES / 2) % HUES;
      CHECK(!memcmp(after[across], before[across], sizeof(after[0])), "range %.0f: the opposite color stays", p.range);
    }
    CHECK(reached[0] < reached[1] && reached[1] < reached[2], "a larger range reaches more: %d, %d, %d of %d fields", reached[0], reached[1], reached[2], HUES * STEPS);
  }

  // the three sliders
  static const char *names[] = { "saturation", "lightness" };
  tt_point p = pick(5 * HUES + 2);
  rgb_to_lab(before[5 * HUES + 2], &L, &C, &h);
  for(int slider = 0; slider < 2; slider++)
    for(int sign = -1; sign <= 1; sign++)
    {
      tt_adjust a = start;
      a.points[0] = p;
      if(slider) a.points[0].light = 60 * sign; else a.points[0].saturation = 60 * sign;
      set(&a);
      all_fields(after);
      rgb_to_lab(after[5 * HUES + 2], &L2, &C2, &h2);
      printf("  %s %+3d: L* %.1f to %.1f, chroma %.1f to %.1f, hue by %.1f degrees\n", names[slider], 60 * sign, L, L2, C, C2, apart(h, h2));
      if(!sign) CHECK(most_apart(after, before) == 0, "a point at 0 changes nothing");
      else CHECK(slider ? (L2 - L) * sign > 5 : (C2 - C) * sign > 5, "%s goes the right way", names[slider]);
    }

  // several: far apart they do what each does alone; on the same color their order does not matter
  tt_point one = pick(5 * HUES + 2), two = pick(5 * HUES + 12), near = pick(5 * HUES + 3);
  one.saturation = 50; one.turn = 30;
  two.light = -50;
  near.turn = -20; near.light = 40;
  tt_adjust a = start;
  a.points[0] = one;
  set(&a);
  all_fields(after);
  a.points[0] = two;
  set(&a);
  all_fields(other);
  a.points[0] = one; a.points[1] = two;
  set(&a);
  all_fields(third);
  double most = 0;
  for(int k = 0; k < HUES * STEPS; k++)
    for(int c = 0; c < 3; c++)
      most = fmax(most, fabs((after[k][c] - before[k][c]) + (other[k][c] - before[k][c]) - (third[k][c] - before[k][c])));
  CHECK(most < 0.001, "two far from each other are the same as each alone: %.5f", most);
  // where the point color works on what an earlier one did, its range must still be that of the photo's colors
  for(int turn = 0; turn < 2; turn++)
  {
    a = start;
    a.points[turn] = one; a.points[1 - turn] = near;
    set(&a);
    all_fields(turn ? other : after);
  }
  double strong = most = 0;
  for(int k = 0; k < HUES * STEPS; k++)
  {
    rgb_to_lab(after[k], &L, &C, &h);
    rgb_to_lab(other[k], &L2, &C2, &h2);
    const double turned = 2 * M_PI * (h - h2);
    const double d = sqrt((L - L2) * (L - L2) + C * C + C2 * C2 - 2 * C * C2 * cos(turned));
    // the very strongest colors are at the edge of what darktable keeps
    if(k < 6 * HUES) most = fmax(most, d); else strong = fmax(strong, d);
  }
  printf("  two that overlap, in the other order: %.2f apart at the most, %.2f for strong colors (Lab)\n", most, strong);
  CHECK(most < 2, "their order hardly matters");
  // whether or not another module finds the range must not show. Five points around all
  // hues, for a brightness that nothing has, change nothing, but those after them need one
  int same = 0, changed = 0;
  srand(5);
  most = 0;
  for(int round = 0; round < 60; round++)
  {
    tt_point three[3];
    for(int p = 0; p < 3; p++)
    {
      three[p] = pick(5 * HUES + rand() % HUES);
      three[p].range = rand() % 50;
      three[p].turn = rand() % 121 - 60;
      three[p].saturation = rand() % 201 - 100;
      three[p].light = rand() % 201 - 100;
    }
    a = start;
    for(int p = 0; p < 5; p++)
      a.points[p] = (tt_point){ .state = TT_POINT_ON, .hue = p / 5.0f, .chroma = 0.01f, .lightness = 100, .range = 20, .turn = 10 };
    set(&a);
    all_fields(after);
    changed += most_apart(after, before) > 0;
    for(int p = 0; p < 3; p++) a.points[5 + p] = three[p];
    set(&a);
    all_fields(after);
    a = start;
    for(int p = 0; p < 3; p++) a.points[p] = three[p];
    set(&a);
    all_fields(other);
    const double d = most_apart(after, other);
    most = fmax(most, d);
    same += d == 0;
  }
  printf("  three points, 60 times, with and without a module that finds their range: %d the same, %.4f of 255 apart at the most\n", same, most);
  CHECK(!changed, "a point that reaches nothing changes nothing");
  CHECK(most < 0.25, "who finds the range does not show");
  a = start;
  one.saturation = one.turn = 0; one.light = 30;
  a.points[0] = a.points[1] = one;
  set(&a);
  all_fields(after);
  a.points[1].state = TT_NO_POINT;
  a.points[0].light = 60;
  set(&a);
  all_fields(other);
  rgb_to_lab(after[5 * HUES + 2], &L, &C, &h);
  rgb_to_lab(other[5 * HUES + 2], &L2, &C2, &h2);
  printf("  lightness +30 twice comes to L* %.1f, +60 once to %.1f\n", L, L2);
  CHECK(fabs(L - L2) < 1, "the same point twice adds up");

  // all of them, one that is off, and gaps between them
  a = start;
  for(int k = 0; k < TT_POINTS; k++) { a.points[k] = pick(5 * HUES + 3 * k); a.points[k].light = k % 2 ? 40 : -40; a.points[k].range = 10; }
  set(&a);
  all_fields(after);
  int right = 0;
  for(int k = 0; k < TT_POINTS; k++)
  {
    rgb_to_lab(before[5 * HUES + 3 * k], &L, &C, &h);
    rgb_to_lab(after[5 * HUES + 3 * k], &L2, &C2, &h2);
    right += k % 2 ? L2 > L + 3 : L2 < L - 3;
  }
  CHECK(right == TT_POINTS, "%d of %d points do what they should", right, TT_POINTS);
  a.points[0].state = TT_POINT_OFF;
  a.points[1].state = TT_NO_POINT;
  set(&a);
  all_fields(after);
  CHECK(!memcmp(after[5 * HUES], before[5 * HUES], 12) && !memcmp(after[5 * HUES + 3], before[5 * HUES + 3], 12)
        && memcmp(after[5 * HUES + 6], before[5 * HUES + 6], 12), "without the first two, the third still works");

  // the range: what is not in it turns gray
  tt_show_range(e, 2);
  tt_wait(e);
  all_fields(other);
  rgb_to_lab(other[5 * HUES + 6], &L, &C, &h);
  rgb_to_lab(other[5 * HUES + 18], &L2, &C2, &h2);
  CHECK(C > 15 && C2 < 1, "with its range shown its color has chroma %.1f and the opposite one %.1f", C, C2);
  tt_show_range(e, -1);
  tt_wait(e);
  all_fields(other);
  CHECK(!memcmp(after, other, sizeof(after)), "and then all is back");
  // black and white: only how light it is
  a = start;
  a.points[0] = pick(5 * HUES + 9);
  a.points[0].light = -60;
  a.values[TT_BLACK_AND_WHITE] = 1;
  a.values[TT_GRAY_LAST] = 1;
  set(&a);
  all_fields(after);
  a.points[0].state = TT_NO_POINT;
  set(&a);
  all_fields(other);
  CHECK(after[5 * HUES + 9][1] < 0.8 * other[5 * HUES + 9][1] && fabsf(after[5 * HUES + 9][1] - after[5 * HUES + 9][0]) < 1e-3,
        "in black and white it is %.3f instead of %.3f", after[5 * HUES + 9][1], other[5 * HUES + 9][1]);
}

/* gray fields of 24 hues, with the mix before and after the color curves */
static void last_gray(void)
{
  if(!open_fields("colors", HUES, STEPS, color_field)) return;
  static float early[HUES * STEPS][3], late[HUES * STEPS][3];
  printf("Black and white\n");
  static const float mixes[][3] = { { 0, 0, 0 }, { 80, -50, 0 }, { -100, 100, 30 }, { 0, 0, 100 } };
  for(int m = 0; m < 4; m++)
  {
    tt_adjust a = photo.start;
    a.values[TT_BLACK_AND_WHITE] = 1;
    for(int c = 0; c < 3; c++) a.values[TT_GRAY_RED + c] = mixes[m][c];
    set(&a);
    all_fields(early);
    a.values[TT_GRAY_LAST] = 1;
    set(&a);
    all_fields(late);
    CHECK(most_apart(early, late) < 0.3, "mix %d: the same before and after the color curves, %.3f of 255", m, most_apart(early, late));
    a.curves[TT_HUE_LUM] = SHAPE(0.25, 0, 0.375, -0.8, 0.5, 0);
    set(&a);
    all_fields(early);
    const int green = 6 * HUES + 9, red = 6 * HUES + 1;
    CHECK(early[green][0] < 0.7 * late[green][0] && fabsf(early[red][0] - late[red][0]) < 1e-3, "Hue vs Lum: green %.3f to %.3f, red %.3f to %.3f",
          late[green][0], early[green][0], late[red][0], early[red][0]);
  }
}

/* ------------------------------------------------------------------ speed */

static int MOVES = 40; // or as many as MOVES in the environment tells
static int compare(const void *a, const void *b)
{
  const double d = *(const double *)a - *(const double *)b;
  return d < 0 ? -1 : d > 0;
}

/* one drag of a curve's point, or of a point color's slider */
static volatile bool spinning;
static void *spin(void *x) { pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0); while(spinning) {} return NULL; }

static void drag(const char *what, const tt_adjust *from, const int part)
{
  tt_adjust a = *from;
  double took[MOVES];
  const bool point = part >= TT_PART_POINT(0), range = part >= TT_PART_RANGE(0);
  const int which = range ? part - TT_PART_RANGE(0) : point ? part - TT_PART_POINT(0) : part - TT_CONTROLS;
  if(point && a.points[which].state == TT_NO_POINT) a.points[which] = (tt_point){ TT_POINT_ON, 0.12f * which + 0.05f, 0.008f, 0.008f, 0, 0, 20, 60 };
  set(&a);
  tt_focus_control(e, part); // the pointer is over it
  tt_wait(e);
  if(getenv("DEBUG")) printf("DRAG\n");
  tt_drag_began(e);
  int smaller = 0;
  // as the mouse does: a new value every so many ms, however long a step takes
  const char *pace = getenv("PACE");
  renders = 0;
  pthread_t spinner; spinning = getenv("SPIN") != NULL;
  if(spinning) pthread_create(&spinner, NULL, spin, NULL);
  for(int k = 0; k < MOVES; k++)
  {
    const float y = 0.2f + 0.3f * (k + 1) / MOVES;
    if(range) a.points[which].range = 100 * y;
    else if(point) a.points[which].light = 100 * y;
    else if(which <= TT_CURVE_CHROMA) a.curves[which] = SHAPE(0, 0, 0.35, y, 1, 1);
    else a.curves[which] = SHAPE(0.2, 0, 0.35, y, 0.5, 0);
    const double t = now_ms();
    tt_set_adjust(e, photo.id, &a);
    if(pace) usleep(atof(pace) * 1000);
    else tt_wait(e);
    took[k] = now_ms() - t;
    smaller += last && last->reduced;
  }
  if(spinning) { spinning = false; pthread_join(spinner, NULL); }
  if(pace)
  {
    qsort(render_ms, renders, sizeof(double), compare);
    printf("  %d changes, %d pictures, median %.0f ms, worst %.0f ms\n", MOVES, renders, render_ms[renders / 2], render_ms[renders - 1]);
  }
  const double first = took[0], ended = now_ms();
  tt_drag_ended(e);
  tt_wait(e);
  const double sharp = now_ms() - ended;
  qsort(took, MOVES, sizeof(double), compare);
  int slow = 0;
  for(int k = 0; k < MOVES; k++) slow += took[k] >= 100;
  char name[32];
  if(point) snprintf(name, sizeof(name), "%s %d", range ? "range" : "point color", which + 1);
  else snprintf(name, sizeof(name), "%s", NAMES[which]);
  printf("  %-6s %-14s first %4.0f  median %3.0f  95 of 100 %3.0f  worst %4.0f ms  over 100: %2d  smaller %2d  sharp after %4.0f\n",
         what, name, first, took[MOVES / 2], took[(int)(MOVES * 0.95) - 1], took[MOVES - 1], slow, smaller, sharp);
}

/* how much of a photo is in each tenth of every curve */
static void histograms(const char *path)
{
  if(!open_photo(path)) { failures++; return; }
  tt_adjust a = photo.start;
  for(int c = 0; c < TT_CURVES; c++)
  {
    if(getenv("HUES") && c >= TT_HUE_HUE && c <= TT_HUE_LUM) // each curve sees what the ones before it have made
    {
      a.curves[c] = SHAPE(0.654, 0, 0.737, 0.7, 0.82, 0);
      set(&a);
    }
    tt_watch_curves(e, 1 << c);
    tt_wait(e);
    double sum = 0, part[10] = { 0 };
    for(int k = 0; k < TT_CURVE_STEPS; k++) { sum += about.histogram[k]; part[k * 10 / TT_CURVE_STEPS] += about.histogram[k]; }
    printf("  %-12s", NAMES[c]);
    for(int k = 0; k < 10; k++) printf(" %5.1f", 100 * part[k] / sum);
    printf(" %%\n");
  }
  tt_watch_curves(e, 0);
}

static float chance(const float from, const float to)
{
  return from + (to - from) * random() / (float)RAND_MAX;
}

/* What is behind an area's curve is counted again with the mask that shows over the photo,
 * in many crops, as the sizes of small pictures are rounded in many ways. */
static void inside(const char *path)
{
  if(!open_photo(path)) { failures++; return; }
  printf("%s: what is behind an area's curve\n", path);
  static const float stroke[] = { 0, 0.12, 0, 1, 3, 0.2, 0.3, 0.5, 0.35, 0.8, 0.3 };
  static const char *const KINDS[] = { "a gradient", "a brush", "a color", "a brightness" };
  tt_set_headroom(e, 1);
  tt_watch_curves(e, 1 << TT_CURVE_RGB);
  tt_watch_area_curves(e, 1);
  tt_show_mask(e, 1);
  srandom(5);
  for(int k = 0; k < 16; k++)
  {
    tt_adjust a = photo.start;
    a.values[TT_FRAME] = k > 0;
    a.values[TT_CROP_SIZE] = k == 0 ? 1 : k < 4 ? chance(0.15, 0.45) : chance(0.45, 0.95);
    a.values[TT_CROP_X] = chance(0.4, 0.6);
    a.values[TT_CROP_Y] = chance(0.4, 0.6);
    a.values[TT_STRAIGHTEN] = k % 3 == 2 ? chance(-6, 6) : 0;
    a.values[TT_TURN] = k % 5 == 4 ? 6 : 0;
    set(&a);
    tt_find_color(e, 0.5f, 0.5f);
    tt_wait(e);
    for(int kind = 0; kind < 4; kind++)
    {
      tt_area area = { .id = 1, .on = true, .opacity = 100, .feather = 50, .adjust = photo.start, .mask_count = 1 };
      area.adjust.values[TT_SATURATION] = 10; // the mask of a range needs something that uses it
      const tt_mask masks[] = {
        { .kind = TT_LINEAR, .values = { 0.4, 0.2, 0.6, 0.4 } },
        { .kind = TT_BRUSH, .numbers = stroke, .count = 11 },
        { .kind = TT_COLOR_RANGE, .values = { color.hue, color.chroma, color.lightness, 50 } },
        { .kind = TT_BRIGHTNESS_RANGE, .values = { 0.45, 1 } } };
      area.masks[0] = masks[kind];
      const int answers = about.answers, shown = mask.answers;
      if(!tt_set_areas(e, photo.id, &area, 1)) { failures++; return; }
      tt_wait(e);
      if(about.answers == answers || mask.answers == shown) { CHECK(false, "%d, %s: no answer", k, KINDS[kind]); continue; }
      double wanted[64] = { 0 }, is[64] = { 0 }, all = 0, sum = 0, off = 0;
      for(int y = 0; y < about.height; y++)
        for(int x = 0; x < about.width; x++)
        {
          const int row = (y + 0.5) * mask.height / about.height, column = (x + 0.5) * mask.width / about.width;
          const double much = mask.pixels[row * mask.width + column] / 255.0;
          const int step = about.places[y * about.width + x] / about.to * (TT_CURVE_STEPS - 1) + 0.5f;
          wanted[(step < TT_CURVE_STEPS ? step : TT_CURVE_STEPS - 1) / 16] += much;
          all += much;
        }
      for(int j = 0; j < TT_CURVE_STEPS; j++) { is[j / 16] += about.histogram[j]; sum += about.histogram[j]; }
      for(int j = 0; j < 64; j++) off += fabs(is[j] - wanted[j]);
      const double size = (double)about.width * about.height;
      CHECK((about.width > 600 || about.height > 600) && off < 0.04 * size,
            "crop %d of %.2f, %s: %.1f %% of %d x %d pixels for an area with %.1f %%, and %.2f %% of them elsewhere on the curve",
            k, a.values[TT_CROP_SIZE], KINDS[kind], 100 * sum / size, about.width, about.height, 100 * all / size, 100 * off / size);
    }
  }
  tt_show_mask(e, -1);
  tt_watch_area_curves(e, 0);
  tt_watch_curves(e, 0);
  tt_set_areas(e, photo.id, NULL, 0);
  tt_wait(e);
}

static void speed(const char *path)
{
  if(getenv("MOVES")) MOVES = atoi(getenv("MOVES"));
  const char *kinds = getenv("SCOPES"); // as many as the window shows: 1 + 2 + 4
  tt_set_view(e, &(tt_view){ 2400, 1600, 0, 0.5, 0.5 });
  tt_set_scopes(e, kinds ? atoi(kinds) : 0);
  if(!open_photo(path)) { failures++; return; }
  printf("%s in %d x %d, scopes %s\n", strrchr(path, '/') ? strrchr(path, '/') + 1 : path, last->shown_width, last->shown_height, kinds ? kinds : "0");
  const char *only = getenv("ONLY"); // one part, heavy
  for(int heavy = only != NULL; heavy < 2; heavy++)
  {
    tt_adjust a = photo.start;
    if(heavy)
    {
      // everything that comes before and after it as well
      a.values[TT_TONE] = TT_FILMIC;
      a.values[TT_HIGHLIGHTS] = -40; a.values[TT_SHADOWS] = 40; a.values[TT_VIBRANCE] = 20;
      a.values[TT_SHADOWS_STRENGTH] = 20; a.values[TT_SOFTNESS] = 40;
      for(int c = 0; c < TT_CURVES; c++) a.curves[c] = c <= TT_CURVE_CHROMA ? SHAPE(0, 0, 0.3, 0.25, 1, 1) : SHAPE(0.2, 0, 0.3, 0.2, 0.4, 0);
      for(int p = 0; p < 4; p++) a.points[p] = (tt_point){ TT_POINT_ON, 0.12f * p + 0.05f, 0.008f, 0.008f, 20, 20, 10, 60 };
    }
    if(only) drag("heavy", &a, TT_CONTROLS + atoi(only));
    for(int part = TT_CONTROLS; !only && part < TT_PARTS; part++)
      if(part <= TT_PART_POINT(0) || part == TT_PART_POINT(3) || part == TT_PART_RANGE(0) || part == TT_PART_RANGE(3) || (heavy && part == TT_PART_POINT(7)))
        drag(heavy ? "heavy" : "light", &a, part);
  }
  if(only) return;
  // how much each point color costs
  printf("  drag of the last of n point colors, median:");
  for(int n = 1; n <= TT_POINTS; n++)
  {
    tt_adjust a = photo.start;
    for(int p = 0; p < n; p++) a.points[p] = (tt_point){ TT_POINT_ON, 0.12f * p + 0.05f, 0.008f, 0.008f, 20, 20, 10, 60 };
    set(&a);
    tt_focus_control(e, TT_PART_POINT(0));
    tt_wait(e);
    tt_drag_began(e);
    double took[20];
    for(int k = 0; k < 20; k++)
    {
      a.points[0].turn = k; // the first one, so that all others have to work as well
      const double t = now_ms();
      tt_set_adjust(e, photo.id, &a);
      tt_wait(e);
      took[k] = now_ms() - t;
    }
    tt_drag_ended(e);
    tt_wait(e);
    qsort(took, 20, sizeof(double), compare);
    printf("  %d: %.0f%s", n, took[10], last->reduced ? "" : "");
  }
  printf(" ms\n");
}

/* ------------------------------------------------------------------ main */

static bool values_from(const char *text, tt_adjust *a)
{
  char *copy = strdup(text), *rest = copy, *word;
  bool good = true;
  while((word = strsep(&rest, " ")))
  {
    char *is = strchr(word, '=');
    if(!*word) continue;
    if(!is) { good = false; continue; }
    *is++ = 0;
    bool known = false;
    for(int c = 0; c < TT_CONTROLS; c++)
      if(!strcmp(word, tt_control_name(c, NULL, NULL))) { a->values[c] = atof(is); known = true; }
    for(int c = 0; c < TT_CURVES; c++)
      if(!strcmp(word, NAMES[c]))
      {
        char *point;
        known = true;
        a->curves[c].count = 0;
        while((point = strsep(&is, ",")))
          if(sscanf(point, "%f:%f", &a->curves[c].x[a->curves[c].count], &a->curves[c].y[a->curves[c].count]) == 2) a->curves[c].count++;
      }
    if(!strncmp(word, "point-", 6))
    {
      tt_point *p = &a->points[atoi(word + 6) - 1];
      float x, y;
      known = true;
      // at a place in the photo: "point-1=0.5,0.4,TURN,SATURATION,LIGHT,RANGE"
      if(sscanf(is, "%f,%f,%f,%f,%f,%f", &x, &y, &p->turn, &p->saturation, &p->light, &p->range) == 6)
      {
        set(a); // not what the photo was left with
        tt_find_color(e, x, y);
        tt_wait(e);
        p->state = TT_POINT_ON;
        p->hue = color.hue; p->chroma = color.chroma; p->lightness = color.lightness;
        float rgb[3];
        tt_point_color(p, rgb);
        printf("%s: hue %.1f chroma %.4f lightness %.4f: %s\n", word, p->hue * 360, p->chroma, p->lightness, tt_color_name(rgb));
      }
      else good = false;
    }
    if(!known) { printf("what is %s?\n", word); good = false; }
  }
  free(copy);
  return good;
}

/* the settings of all masks as they would be saved now, in an order of their own */
static int by_text(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }
static int masks_saved(char *masks[64])
{
  char path[1200], *line = NULL;
  size_t size = 0;
  int count = 0;
  snprintf(path, sizeof(path), "%s/masks.xmp", work);
  tt_save_settings(e, path);
  tt_wait(e);
  FILE *f = fopen(path, "r");
  while(f && getline(&line, &size, f) > 0)
    if(strstr(line, "blendop_params=") && count < 64) masks[count++] = strdup(strstr(line, "blendop_params="));
  if(f) fclose(f);
  free(line);
  remove(path);
  qsort(masks, count, sizeof(*masks), by_text);
  return count;
}

/* Small pictures in a drag leave out what can't be seen in them. Nothing of that may stay. */
static void masks(const char *path)
{
  tt_set_view(e, &(tt_view){ 2400, 1600, 0, 0.5, 0.5 });
  if(!open_photo(path)) { failures++; return; }
  tt_adjust a = photo.start;
  a.values[TT_TONE] = TT_FILMIC;
  a.curves[TT_HUE_LUM] = SHAPE(0.2, 0, 0.3, -0.5, 0.4, 0);
  for(int p = 0; p < 6; p++) a.points[p] = (tt_point){ TT_POINT_ON, 0.05f * p + 0.05f, 0.008f, 0.008f, 20, 20, 10, 60 };
  set(&a);
  tt_frame *before = tt_frame_retain(last);
  char *saved[4][64];
  int count[4];
  count[0] = masks_saved(saved[0]);
  tt_focus_control(e, TT_PART_POINT(0));
  tt_wait(e);
  count[1] = masks_saved(saved[1]); // right after a small picture was prepared
  int reduced = 0;
  tt_drag_began(e);
  for(int k = 0; k < 12; k++)
  {
    a.points[0].turn = 20 + k % 11;
    tt_set_adjust(e, photo.id, &a);
    tt_wait(e);
    reduced += last->reduced;
  }
  count[2] = masks_saved(saved[2]);
  tt_drag_ended(e);
  tt_wait(e);
  count[3] = masks_saved(saved[3]);
  static const char *when[] = { "", "when a drag was prepared", "in a drag", "after it" };
  CHECK(reduced > 6, "only %d of 12 pictures in the drag were small ones: nothing to test", reduced);
  CHECK(count[0] >= 7, "%d masks saved", count[0]);
  for(int k = 1; k < 4; k++)
  {
    int other = abs(count[k] - count[0]);
    for(int m = 0; m < count[0] && m < count[k]; m++) other += strcmp(saved[k][m], saved[0][m]) != 0;
    // the first point color's turn is not in its mask, so all of them are the same
    CHECK(!other, "saved %s: %d of %d masks differ", when[k], other, count[0]);
  }
  bool same = before && !last->reduced && before->width == last->width && before->height == last->height;
  for(int y = 0; same && y < last->height; y++)
    same = !memcmp((const char *)last->pixels + y * last->bytes_per_row, (const char *)before->pixels + y * before->bytes_per_row, 8 * last->width);
  CHECK(same, "the picture after a drag is not the one before");
  tt_frame_release(before);
  for(int k = 0; k < 4; k++) for(int m = 0; m < count[k]; m++) free(saved[k][m]);
}

static void look_at(const char *text, const char *path, const char *out)
{
  if(!open_photo(path)) { failures++; return; }
  tt_adjust a = photo.start;
  if(!values_from(text, &a)) failures++;
  set(&a);
  FILE *f = fopen(out, "wb");
  if(!f) { failures++; return; }
  fprintf(f, "PF\n%d %d\n-1.0\n", last->width, last->height);
  for(int y = last->height - 1; y >= 0; y--)
  {
    const __fp16 *p = (const __fp16 *)((const char *)last->pixels + y * last->bytes_per_row);
    for(int x = 0; x < last->width; x++)
    {
      const float rgb[3] = { p[4 * x], p[4 * x + 1], p[4 * x + 2] };
      fwrite(rgb, sizeof(float), 3, f);
    }
  }
  fclose(f);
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
  const char *size = getenv("SIZE"), *headroom = getenv("HEADROOM");
  snprintf(config, sizeof(config), "%s/config", argv[2]);
  snprintf(cache, sizeof(cache), "%s/cache", argv[2]);
  snprintf(work, sizeof(work), "%s", argv[3]);
  const char *options[] = { "--conf", "plugins/imageio/format/tiff/bpp=32", getenv("DEBUG") ? "-d" : NULL, getenv("DEBUG"), NULL };
  const tt_config settings = { .engine_dir = argv[1], .config_dir = config, .cache_dir = cache, .options = options,
                               .library = ":memory:" };
  const tt_callbacks callbacks = { .started = on_started, .opened = on_opened, .frame = on_frame, .saved = on_saved,
                                   .adjusted = on_adjusted, .white = on_white, .curve = on_curve, .color = on_color,
                                   .places = on_places, .mask = on_mask };
  e = tt_start(&settings, &callbacks, NULL);
  if(!e) return 2;
  tt_set_headroom(e, headroom ? atof(headroom) : 16);
  tt_set_view(e, &(tt_view){ size ? atoi(size) : 1500, size ? atoi(size) : 1000, 0, 0.5, 0.5 });
  tt_wait(e);
  for(int k = 4; k < argc; k++)
  {
    if(!strcmp(argv[k], "-v")) verbose = true;
    else if(!strcmp(argv[k], "tone")) tone();
    else if(!strcmp(argv[k], "places")) places();
    else if(!strcmp(argv[k], "color")) colors();
    else if(!strcmp(argv[k], "points")) points();
    else if(!strcmp(argv[k], "speed") && k + 1 < argc) speed(argv[++k]);
    else if(!strcmp(argv[k], "histograms") && k + 1 < argc) histograms(argv[++k]);
    else if(!strcmp(argv[k], "inside") && k + 1 < argc) inside(argv[++k]);
    else if(!strcmp(argv[k], "masks") && k + 1 < argc) masks(argv[++k]);
    else if(!strcmp(argv[k], "clicks") && k + 1 < argc) clicks(argv[++k]);
    else if(!strcmp(argv[k], "gray")) last_gray();
    else if(!strcmp(argv[k], "look") && k + 3 < argc) { look_at(argv[k + 1], argv[k + 2], argv[k + 3]); k += 3; }
    else { printf("unknown suite %s\n", argv[k]); failures++; }
  }
  tt_frame_release(last);
  tt_stop(e);
  printf("%d checks, %d wrong\n", checks, failures);
  return failures > 0;
}

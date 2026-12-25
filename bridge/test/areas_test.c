/*
    Tests of areas and their masks through the Timor bridge.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * usage: areas_test ENGINE_DIR WORK_DIR OUT_DIR SUITE...
 *
 *   masks      every kind of mask on an even gray, and how they are combined
 *   ranges     color and brightness ranges on patches of color
 *   same PHOTO     an area over all of the photo does what the photo's own controls do, and
 *                  nothing outside of it
 *   stored SEED PHOTO   areas are the same when the photo is opened again, in the export
 *                  and in thumbnails; from 4 on the photo is cropped and straightened, too
 *   places PHOTO   a mask lands where places() says
 *   framed PHOTO   the same in a photo that is cropped, turned, straightened and in perspective
 *   alone PHOTO    a photo with nothing but an area or a spot: kept, switched off and taken away
 *   paste PHOTO PHOTO   a look that is pasted into a photo, undone or reset leaves its areas alone
 *   retouch    healing and cloning on a picture with dust, and where to take it from
 *   spots PHOTO    the same photo with a hundred spots: opened again, exported, and how long
 *                  that takes
 *   objects    clicking on things in a made up picture, with the model from object-data.sh.
 *                  With a LIBRARY, a second run finds what the first one has selected there
 *   speed PHOTO    how long steps take, of sliders and of masks
 *   -v         also print what is right
 */

#include "helpers.h"

/* --------------------------------------------------------- what comes back */

static tt_places places;
static int places_came;
static struct { int came, area, width, height; bool small; uint8_t *pixels; } mask_now;
static int small_came[TT_AREAS + 1];
static tt_area areas_then[TT_AREAS]; // of the photo as it was opened
static int areas_count;
static struct { bool on; int count; float first[4]; } retouch_then;

static void on_places(void *c, const tt_places *p)
{
  places = *p;
  places_came++;
}

static void on_mask(void *c, const tt_mask_picture *m)
{
  if(m->small) { small_came[m->area]++; return; }
  const size_t size = (size_t)m->width * m->height;
  mask_now.came++;
  mask_now.area = m->area;
  mask_now.width = m->width;
  mask_now.height = m->height;
  mask_now.pixels = realloc(mask_now.pixels, size);
  memcpy(mask_now.pixels, m->pixels, size);
}

static struct { int came, area; float middle, inside; } graph; // of the RGB curve

/* the middle of what the histogram has, and the share of it that is close to that */
static void on_curve(void *c, const tt_curve_photo *p)
{
  double all = 0, sum = 0, inside = 0;
  for(int k = 0; k < TT_CURVE_STEPS; k++)
  {
    all += p->histogram[k];
    sum += p->histogram[k] * (p->from + (p->to - p->from) * k / (TT_CURVE_STEPS - 1));
  }
  graph.middle = all > 0 ? sum / all : -1;
  for(int k = 0; k < TT_CURVE_STEPS; k++)
    if(fabs(p->from + (p->to - p->from) * k / (TT_CURVE_STEPS - 1) - graph.middle) < 0.02) inside += p->histogram[k];
  graph.inside = all > 0 ? inside / all : 0;
  graph.area = p->area;
  graph.came++;
}

static float *copy_numbers(const float *numbers, const int count)
{
  return count ? memcpy(malloc(sizeof(float) * count), numbers, sizeof(float) * count) : NULL;
}

static void on_opened_areas(void *c, const tt_photo *p, const char *error)
{
  on_opened(c, p, error);
  retouch_then.on = p && p->retouch.on;
  retouch_then.count = p ? p->retouch.count : 0;
  if(retouch_then.count)
  {
    const tt_spot *s = &p->retouch.spots[retouch_then.count - 1];
    const float first[4] = { s->size, s->source[0], s->points[2 * s->count - 1], s->kind };
    memcpy(retouch_then.first, first, sizeof(first));
  }
  for(int k = 0; k < areas_count; k++)
    for(int m = 0; m < areas_then[k].mask_count; m++) free((void *)areas_then[k].masks[m].numbers);
  areas_count = p ? p->area_count : 0;
  for(int k = 0; k < areas_count; k++)
  {
    areas_then[k] = p->areas[k];
    for(int m = 0; m < areas_then[k].mask_count; m++)
    {
      tt_mask *mask = &areas_then[k].masks[m];
      mask->numbers = copy_numbers(mask->numbers, mask->count);
    }
  }
}

static void set_areas(const tt_area *areas, const int count)
{
  if(!tt_set_areas(e, photo.id, areas, count)) { failures++; printf("  WRONG  the photo is not open\n"); }
  tt_wait(e);
}

/* ----------------------------------------------------------- one gray, areas */

#define WIDE 1200
#define HIGH 800
#define GRAY 0.1845f
#define TALL ((float)HIGH / WIDE) // the picture's height, where its width is 1

static void gray_color(const int x, const int y, float rgb[3])
{
  rgb[0] = rgb[1] = rgb[2] = GRAY;
}

static void open_picture(const char *name, void (*color)(int x, int y, float rgb[3]))
{
  char path[1100];
  snprintf(path, sizeof(path), "%s/%s.pfm", work, name);
  write_pfm(path, WIDE, HIGH, color);
  if(!open_photo(path)) { printf("%s cannot be opened\n", path); exit(2); }
  tt_adjust a = photo.start;
  a.values[TT_HDR] = 1;
  set(&a);
}

static tt_area area(const int id)
{
  tt_area a = { .id = id, .on = true, .opacity = 100, .adjust = photo.start };
  snprintf(a.name, sizeof(a.name), "Area %d", id);
  return a;
}

static tt_mask linear(const float x0, const float y0, const float x1, const float y1)
{
  return (tt_mask){ .kind = TT_LINEAR, .values = { x0, y0, x1, y1 } };
}

static tt_mask radial(const float x, const float y, const float a, const float b, const float turned)
{
  return (tt_mask){ .kind = TT_RADIAL, .values = { x, y, a, b, turned } };
}

static tt_mask shape(const float *numbers, const int count)
{
  return (tt_mask){ .kind = TT_SHAPE, .numbers = numbers, .count = count };
}

static tt_mask brush(const float *numbers, const int count)
{
  return (tt_mask){ .kind = TT_BRUSH, .numbers = numbers, .count = count };
}

#define COLUMNS 48
#define ROWS 32
typedef double grid[ROWS][COLUMNS];

static void look_all(double all[ROWS][COLUMNS][3])
{
  for(int j = 0; j < ROWS; j++)
    for(int i = 0; i < COLUMNS; i++)
    {
      float rgb[3];
      look((i + 0.5) / COLUMNS, (j + 0.5) / ROWS, rgb);
      for(int c = 0; c < 3; c++) all[j][i][c] = rgb[c];
    }
}

static double before[ROWS][COLUMNS][3];

/* How much an area selects everywhere: one stop more light there doubles it. */
static void measure(tt_area a, grid mask)
{
  double after[ROWS][COLUMNS][3];
  a.adjust = photo.start;
  a.adjust.values[TT_EXPOSURE] = 1;
  set_areas(&a, 1);
  look_all(after);
  for(int j = 0; j < ROWS; j++)
    for(int i = 0; i < COLUMNS; i++)
    {
      double sum = 0, was = 0;
      for(int c = 0; c < 3; c++) { sum += after[j][i][c]; was += before[j][i][c]; }
      mask[j][i] = sum / was - 1;
    }
}

/* x from 0 to 1, y from 0 to 1: the nearest of them */
static double at(grid m, const double x, const double y)
{
  return m[(int)(y * ROWS)][(int)(x * COLUMNS)];
}

#define NEAR(m, x, y, value, tolerance, what) \
  CHECK(fabs(at(m, x, y) - (value)) <= (tolerance), "%s: %.3f at %.2f, %.2f, not %.3f", what, at(m, x, y), (double)(x), (double)(y), (double)(value))

static void every_kind(void)
{
  grid m, n;
  printf("every kind of mask\n");
  tt_area a = area(1);
  a.mask_count = 1;

  a.masks[0] = linear(0.2, 0.3, 0.6, 0.3);
  measure(a, m);
  NEAR(m, 0.05, 0.5, 1, 0.01, "linear, before it begins");
  NEAR(m, 0.4, 0.2, 0.48, 0.02, "linear, in the middle");
  NEAR(m, 0.4, 0.9, 0.48, 0.02, "linear, in the middle and further down");
  NEAR(m, 0.7, 0.5, 0, 0.01, "linear, after its end");
  bool falls = true;
  for(int i = 1; i < COLUMNS; i++) falls &= m[5][i] <= m[5][i - 1] + 0.002;
  CHECK(falls, "linear: it only falls");

  a.masks[0] = radial(0.5, 0.5 * TALL, 0.3, 0.1, 0);
  a.feather = 0;
  measure(a, m);
  NEAR(m, 0.5, 0.5, 1, 0.01, "radial, in the middle");
  NEAR(m, 0.74, 0.5, 1, 0.01, "radial, inside on the right");
  NEAR(m, 0.85, 0.5, 0, 0.01, "radial, outside on the right");
  NEAR(m, 0.5, 0.75, 0, 0.01, "radial, outside below");
  a.masks[0].values[4] = 90;
  measure(a, n);
  NEAR(n, 0.74, 0.5, 0, 0.01, "radial, turned, on the right");
  NEAR(n, 0.5, 0.86, 1, 0.01, "radial, turned, below");
  a.masks[0].values[4] = 30; // to the right: from the middle to the right and down
  measure(a, n);
  NEAR(n, 0.7, 0.5 + 0.115 / TALL, 1, 0.01, "radial, turned a little, to the right and down");
  NEAR(n, 0.7, 0.5 - 0.115 / TALL, 0, 0.01, "radial, turned a little, to the right and up");
  a.masks[0].values[4] = 0;
  a.feather = 100;
  measure(a, n);
  CHECK(at(n, 0.5, 0.5) > 0.96 && at(n, 0.65, 0.5) > 0.4 && at(n, 0.65, 0.5) < 0.6 && at(n, 0.77, 0.5) < 0.1,
        "radial, very soft: %.2f, %.2f, %.2f", at(n, 0.5, 0.5), at(n, 0.65, 0.5), at(n, 0.77, 0.5));

  const float triangle[] = { 0.2, 0.1, 0.8, 0.1, 0.5, 0.6 };
  a.masks[0] = shape(triangle, 6);
  a.feather = 0;
  measure(a, m);
  NEAR(m, 0.5, 0.4, 1, 0.01, "shape, inside");
  NEAR(m, 0.3, 0.2, 1, 0.01, "shape, inside on the left");
  NEAR(m, 0.2, 0.6, 0, 0.01, "shape, outside on the left");
  NEAR(m, 0.5, 0.05, 0, 0.01, "shape, above");
  a.feather = 60;
  measure(a, n);
  CHECK(at(n, 0.5, 0.4) > 0.95 && at(n, 0.5, 0.15) > 0.2 && at(n, 0.5, 0.15) < 0.5 && at(n, 0.05, 0.9) < 0.01,
        "shape, soft: %.2f, just outside %.2f, %.2f", at(n, 0.5, 0.4), at(n, 0.5, 0.15), at(n, 0.05, 0.9));

  float strokes[] = { 0, 0.06, 0, 1, 3, 0.1, 0.2, 0.5, 0.2, 0.9, 0.2,
                      1, 0.05, 0, 1, 2, 0.5, 0.1, 0.5, 0.3,
                      0, 0.05, 0, 0.5, 2, 0.1, 0.5, 0.9, 0.5,
                      0, 0.1, 1, 1, 1, 0.5, 0.4 };
  a.masks[0] = brush(strokes, 20);
  a.feather = 0;
  measure(a, m);
  NEAR(m, 0.2, 0.3, 1, 0.01, "brush, on the stroke");
  NEAR(m, 0.8, 0.3, 1, 0.01, "brush, on its other half");
  NEAR(m, 0.5, 0.3, 0, 0.01, "brush, where it was taken away again");
  NEAR(m, 0.2, 0.5, 0, 0.01, "brush, beside it");
  NEAR(m, 0.97, 0.3, 0, 0.01, "brush, after its end");
  a.masks[0].count = 29;
  measure(a, n);
  NEAR(n, 0.2, 0.75, 0.5, 0.01, "brush, a stroke of half the strength");
  NEAR(n, 0.2, 0.3, 1, 0.01, "brush, the first stroke is still there");
  a.masks[0].count = 36;
  measure(a, n);
  NEAR(n, 0.5, 0.6, 0.97, 0.03, "brush, one soft dot");
  CHECK(at(n, 0.55, 0.6) > 0.3 && at(n, 0.55, 0.6) < 0.8, "brush, the dot is soft: %.2f", at(n, 0.55, 0.6));

  a.mask_count = 1;
  a.masks[0] = linear(0.2, 0.3, 0.6, 0.3);
  measure(a, m);
  a.masks[0].inverted = true;
  measure(a, n);
  NEAR(n, 0.3, 0.5, 1 - at(m, 0.3, 0.5), 0.01, "an inverted mask");
  a.inverted = true;
  measure(a, n);
  NEAR(n, 0.3, 0.5, at(m, 0.3, 0.5), 0.01, "an inverted mask in an inverted area");
  a.opacity = 50;
  measure(a, n);
  NEAR(n, 0.3, 0.5, at(m, 0.3, 0.5) / 2, 0.01, "half the opacity");
  NEAR(n, 0.05, 0.5, 0.5, 0.01, "half the opacity");
  a.masks[0].inverted = false;
  measure(a, n);
  NEAR(n, 0.05, 0.5, 0, 0.01, "half the opacity in an inverted area");
  NEAR(n, 0.95, 0.5, 0.5, 0.01, "half the opacity in an inverted area");
  a.on = false;
  measure(a, n);
  NEAR(n, 0.95, 0.5, 0, 0, "an area that is off");
  a.on = true;
  a.mask_count = 0;
  measure(a, n);
  NEAR(n, 0.95, 0.5, 0, 0, "an inverted area without any mask");
}

/* -------------------------------------------------------- several together */

static float chance(void)
{
  return random() / (float)RAND_MAX;
}

static tt_mask random_mask(const bool ranges)
{
  tt_mask m = { 0 };
  const int kind = random() % (ranges ? 6 : 4);
  float *n = NULL;
  if(kind == 0) m = linear(chance(), TALL * chance(), chance(), TALL * chance());
  if(kind == 1) m = radial(chance(), TALL * chance(), 0.1f + 0.4f * chance(), 0.1f + 0.4f * chance(), 180 * chance());
  if(kind == 2)
  {
    m = shape(NULL, 8);
    m.numbers = n = malloc(sizeof(float) * 8);
    for(int k = 0; k < 4; k++) { n[2 * k] = chance(); n[2 * k + 1] = TALL * chance(); }
  }
  if(kind == 3)
  {
    m = brush(NULL, 2 * (TT_STROKE + 6));
    m.numbers = n = malloc(sizeof(float) * m.count);
    for(int k = 0; k < m.count; k++) n[k] = chance() * (k % 2 ? 1 : TALL);
    n[0] = 0; n[1] = 0.05f + 0.1f * n[1]; n[4] = 3;
    n[11] = random() % 2; n[12] = 0.05f + 0.1f * n[12]; n[15] = 3;
  }
  if(kind == 4) m = (tt_mask){ .kind = TT_COLOR_RANGE, .values = { 360 * chance(), 30 + 60 * chance(), 60, 30 + 70 * chance() } };
  if(kind == 5) m = (tt_mask){ .kind = TT_BRIGHTNESS_RANGE, .values = { 0.4f * chance(), 0.5f + 0.4f * chance() } };
  m.inverted = random() % 3 == 0;
  return m;
}

static void free_masks(tt_area *a)
{
  for(int k = 0; k < a->mask_count; k++) free((void *)a->masks[k].numbers);
  a->mask_count = 0;
}

/* each mask alone, and then what the words add, subtract and intersect mean */
static void together(const int tries, const bool ranges, const double tolerance)
{
  static const char *USES[] = { "add", "subtract", "intersect" };
  printf("masks together%s\n", ranges ? ", with ranges" : "");
  for(int t = 0; t < tries; t++)
  {
    grid all, one, expected;
    tt_area a = area(1 + t % TT_AREAS);
    a.mask_count = 2 + t % 4;
    a.feather = t % 3 * 20;
    char words[200] = "";
    for(int k = 0; k < a.mask_count; k++)
    {
      a.masks[k] = random_mask(ranges);
      a.masks[k].use = random() % 3;
      snprintf(words + strlen(words), sizeof(words) - strlen(words), " %s %d%s", USES[k ? a.masks[k].use : 0], a.masks[k].kind,
               a.masks[k].inverted ? "i" : "");
    }
    for(int k = 0; k < a.mask_count; k++)
    {
      tt_area alone = area(a.id);
      alone.feather = a.feather;
      alone.mask_count = 1;
      alone.masks[0] = a.masks[k];
      measure(alone, one);
      for(int j = 0; j < ROWS; j++)
        for(int i = 0; i < COLUMNS; i++)
        {
          const double was = expected[j][i], m = one[j][i];
          expected[j][i] = !k ? m : a.masks[k].use == TT_ADD ? was + m - was * m : a.masks[k].use == TT_SUBTRACT ? was * (1 - m) : was * m;
        }
    }
    measure(a, all);
    double most = 0, mean = 0;
    for(int j = 0; j < ROWS; j++)
      for(int i = 0; i < COLUMNS; i++)
      {
        const double d = fabs(all[j][i] - expected[j][i]);
        most = fmax(most, d);
        mean += d / (ROWS * COLUMNS);
      }
    CHECK(most < tolerance && mean < 0.005, "together as each alone:%s, feather %.0f: at most %.4f, mean %.4f", words, a.feather, most, mean);

    // the same as the window hears
    mask_now.came = 0;
    tt_show_mask(e, a.id);
    tt_wait(e);
    CHECK(mask_now.came > 0 && mask_now.area == a.id, "the window hears of the mask");
    most = mean = 0;
    for(int j = 0; j < ROWS && mask_now.came; j++)
      for(int i = 0; i < COLUMNS; i++)
      {
        const int x = (i + 0.5) / COLUMNS * mask_now.width, y = (j + 0.5) / ROWS * mask_now.height;
        const double d = fabs(all[j][i] - mask_now.pixels[(size_t)y * mask_now.width + x] / 255.0);
        most = fmax(most, d);
        mean += d / (ROWS * COLUMNS);
      }
    CHECK(mean < 0.01, "the mask that the window shows, %d x %d: at most %.4f, mean %.4f", mask_now.width, mask_now.height, most, mean);

    // while a range is dragged a quick one comes, and after that the same as if it had been set at once
    tt_mask *range = NULL;
    for(int m = 0; m < a.mask_count; m++)
      if(a.masks[m].kind == TT_BRIGHTNESS_RANGE) range = &a.masks[m];
    if(range && mask_now.came)
    {
      const size_t size = (size_t)mask_now.width * mask_now.height;
      uint8_t *exact = malloc(size);
      memcpy(exact, mask_now.pixels, size);
      const float first = range->values[0];
      tt_drag_began(e);
      for(int step = 4; step >= 0; step--)
      {
        mask_now.came = 0;
        range->values[0] = first + 0.02f * step;
        tt_set_areas(e, photo.id, &a, 1);
        for(int k = 0; k < 2000 && !mask_now.came; k++) usleep(1000);
        CHECK(mask_now.came > 0, "a mask comes during the drag");
      }
      mask_now.came = 0;
      tt_drag_ended(e);
      tt_wait(e);
      CHECK(mask_now.came > 0 && (size_t)mask_now.width * mask_now.height == size && !memcmp(exact, mask_now.pixels, size),
            "after the drag the exact mask comes");
      free(exact);
    }
    tt_show_mask(e, -1);
    free_masks(&a);
  }
}

static void masks(void)
{
  open_picture("gray", gray_color);
  CHECK(places_came && places.photo == photo.id && places.width == 1 && fabs(places.height - TALL) < 1e-4
        && fabs(places.at[0][0]) < 1e-3 && fabs(places.at[TT_PLACES * TT_PLACES - 1][0] - 1) < 1e-3
        && fabs(places.at[TT_PLACES * TT_PLACES - 1][1] - TALL) < 1e-3, "places of a picture that is not cropped: %.4f, %.4f to %.4f, %.4f",
        places.at[0][0], places.at[0][1], places.at[TT_PLACES * TT_PLACES - 1][0], places.at[TT_PLACES * TT_PLACES - 1][1]);
  set_areas(NULL, 0);
  look_all(before);
  every_kind();
  srandom(7);
  together(16, false, 0.03);
}

/* ----------------------------------------------------------------- ranges */

/* patches of color above, a gray scale below */
#define PATCHES 8
static const float COLORS[PATCHES][3] = { { 0.6f, 0.05f, 0.05f }, { 0.05f, 0.5f, 0.05f }, { 0.05f, 0.05f, 0.6f }, { 0.5f, 0.5f, 0.05f },
                                          { 0.05f, 0.5f, 0.5f }, { 0.5f, 0.05f, 0.5f }, { 0.4f, 0.25f, 0.18f }, { 0.2f, 0.2f, 0.2f } };

static void patch_color(const int x, const int y, float rgb[3])
{
  const int column = x * PATCHES / WIDE;
  if(y < HIGH / 2)
    for(int c = 0; c < 3; c++) rgb[c] = COLORS[column][c];
  else
    rgb[0] = rgb[1] = rgb[2] = GRAY * exp2f(column - 5);
}

static struct { bool found; float hue, chroma, lightness; } color;

static void on_color(void *c, int32_t id, bool found, float hue, float chroma, float lightness)
{
  color.found = found;
  color.hue = hue;
  color.chroma = chroma;
  color.lightness = lightness;
}

static tt_shape bend(float x, float y, float low, float high);

/* What an area's curve is shown with: the photo as it is there after the photo's own curve,
 * and only what is in the area. */
static void graphs(void)
{
  static const float corners[] = { 5.2f / PATCHES, 0.6f * TALL, 5.8f / PATCHES, 0.6f * TALL, 5.8f / PATCHES, 0.9f * TALL, 5.2f / PATCHES, 0.9f * TALL };
  static const float half[] = { 0, 0.55f * TALL, 1, 0.55f * TALL, 1, TALL, 0, TALL };
  const float gray = tt_curve_from_light(GRAY);
  // a range is found before the curves
  tt_adjust a = photo.start;
  a.values[TT_HDR] = 1;
  a.curves[TT_CURVE_RGB] = bend(gray, gray + 0.1f, 0, 1);
  set(&a);
  for(int k = 0; k < 2; k++)
  {
    tt_area one = area(4);
    one.mask_count = 1 + k;
    one.masks[0] = shape(k ? half : corners, 8);
    one.masks[1] = (tt_mask){ .kind = TT_BRIGHTNESS_RANGE, .use = TT_INTERSECT, .values = { gray - 0.05f, gray + 0.05f } };
    one.adjust.values[TT_SATURATION] = 10; // the mask of a range needs something that uses it
    set_areas(&one, 1);
    tt_watch_area_curves(e, 4);
    tt_watch_curves(e, 1 << TT_CURVE_RGB);
    tt_wait(e);
    CHECK(graph.area == 4 && fabsf(graph.middle - gray - 0.1f) < 0.012 && graph.inside > (k ? 0.8 : 0.97),
          "the curve of an area by %s: %.3f where the photo has %.3f, and %.0f %% of it there", k ? "brightness" : "shape", graph.middle,
          gray + 0.1f, 100 * graph.inside);
    tt_watch_area_curves(e, 0);
    tt_wait(e);
    CHECK(graph.area == 0 && graph.inside < 0.5, "the photo's curve has all of the photo: %.0f %%", 100 * graph.inside);
    tt_watch_curves(e, 0);
  }
}

static void ranges(void)
{
  grid m;
  printf("ranges\n");
  open_picture("patches", patch_color);
  set_areas(NULL, 0);
  look_all(before);
  tt_area a = area(3);
  a.mask_count = 1;
  a.feather = 50;
  for(int p = 0; p < 7; p++)
  {
    color.found = false;
    tt_find_color(e, (p + 0.5f) / PATCHES, 0.25f);
    tt_wait(e);
    CHECK(color.found, "patch %d has a color", p);
    a.masks[0] = (tt_mask){ .kind = TT_COLOR_RANGE, .values = { color.hue, color.chroma, color.lightness, 50 } };
    measure(a, m);
    double others = 0;
    for(int q = 0; q < 6; q++)
      if(q != p) others = fmax(others, at(m, (q + 0.5) / PATCHES, 0.25));
    CHECK(at(m, (p + 0.5) / PATCHES, 0.25) > 0.98 && others < (p == 6 ? 0.5 : 0.15) && at(m, 0.7, 0.75) < 0.02,
          "color %d: itself %.3f, the others up to %.3f, gray %.3f", p, at(m, (p + 0.5) / PATCHES, 0.25), others, at(m, 0.7, 0.75));
  }
  // middle gray is the sixth of the scale and about 0.46 as it looks
  static const float from_to[][2] = { { 0, 0.3 }, { 0.4, 0.55 }, { 0.62, 1 }, { 0, 1 } };
  for(int k = 0; k < 4; k++)
  {
    a.masks[0] = (tt_mask){ .kind = TT_BRIGHTNESS_RANGE, .values = { from_to[k][0], from_to[k][1] } };
    a.feather = 20;
    measure(a, m);
    double steps[PATCHES];
    for(int p = 0; p < PATCHES; p++) steps[p] = at(m, (p + 0.5) / PATCHES, 0.75);
    if(verbose)
    {
      printf("  brightness %.2f to %.2f:", from_to[k][0], from_to[k][1]);
      for(int p = 0; p < PATCHES; p++) printf(" %.2f", steps[p]);
      printf("\n");
    }
    const bool dark = steps[1] > 0.98, middle = steps[5] > 0.98, bright = steps[7] > 0.98;
    const bool no_dark = steps[1] < 0.02, no_middle = steps[5] < 0.02, no_bright = steps[7] < 0.02;
    CHECK(k == 0 ? dark && no_middle && no_bright : k == 1 ? no_dark && middle && no_bright : k == 2 ? no_dark && no_middle && bright
                                                                                                    : dark && middle && bright,
          "brightness %.2f to %.2f: dark %.3f, middle gray %.3f, bright %.3f", from_to[k][0], from_to[k][1], steps[1], steps[5], steps[7]);
  }
  // two areas: the second looks for the photo's own colors, not for what the first has made of them
  tt_area two[2] = { area(1), area(2) };
  for(int k = 0; k < 2; k++)
  {
    two[k].mask_count = 1;
    two[k].feather = 50;
    two[k].masks[0] = (tt_mask){ .kind = TT_BRIGHTNESS_RANGE, .values = { 0.4, 0.55 } };
    two[k].adjust.values[TT_EXPOSURE] = 2;
  }
  double after[ROWS][COLUMNS][3];
  set_areas(two, 2);
  look_all(after);
  const int column = 5.5 / PATCHES * COLUMNS, row = 0.75 * ROWS;
  const double times = after[row][column][1] / before[row][column][1];
  CHECK(fabs(times - 16) < 0.3, "two areas with the same range and two stops each: %.2f times as bright", times);
  srandom(11);
  together(10, true, 0.6); // a range also softens the edges of what is drawn a little
  graphs();
}

/* ---------------------------------------------------------------- the same */

static tt_frame *shot(void)
{
  pthread_mutex_lock(&lock);
  tt_frame *f = tt_frame_retain(last);
  pthread_mutex_unlock(&lock);
  return f;
}

/* the largest and the mean difference in a part of two pictures, x from 0 to 1 */
static double part_differs(const tt_frame *a, const tt_frame *b, const double from, const double to, double *mean)
{
  double most = 0, sum = 0;
  int count = 0;
  if(a->width != b->width || a->height != b->height) return INFINITY;
  for(int y = 0; y < a->height; y++)
  {
    const __fp16 *p = (const __fp16 *)((const char *)a->pixels + y * a->bytes_per_row);
    const __fp16 *q = (const __fp16 *)((const char *)b->pixels + y * b->bytes_per_row);
    for(int x = 4 * (int)(from * a->width); x < 4 * (int)(to * a->width); x++, count++)
    {
      if(x % 4 == 3) continue; // the marks for clipping
      const double d = fabs((double)p[x] - q[x]);
      most = fmax(most, d);
      sum += d;
    }
  }
  if(mean) *mean = sum / count;
  return most;
}

/* values: a control and what it is set to, up to -1 */
static void change(tt_adjust *a, const float *values)
{
  for(int k = 0; values[2 * k] >= 0; k++) a->values[(int)values[2 * k]] = values[2 * k + 1];
}

static tt_shape bend(const float x, const float y, const float low, const float high)
{
  return (tt_shape){ .count = 3, .x = { 0, x, 1 }, .y = { low, y, high } };
}

#define EDGE 0.01 // so far from it nothing may be left of the other side

/* An area over everything, and one over the left half with a hard edge. */
static void same(const char *path)
{
  static const struct { const char *what; float values[12]; } SLIDERS[] = {
    { "exposure", { TT_EXPOSURE, 1.3, -1 } },
    { "highlights", { TT_HIGHLIGHTS, -80, -1 } },
    { "shadows", { TT_SHADOWS, 60, -1 } },
    { "lifted blacks", { TT_BLACKS, 60, -1 } },
    { "deeper blacks", { TT_BLACKS, -40, -1 } },
    { "whites", { TT_WHITES, 60, -1 } },
    { "darker whites", { TT_WHITES, -80, -1 } },
    { "white balance", { TT_WHITE_CHOSEN, 1, TT_TEMPERATURE, 7000, TT_TINT, 20, -1 } },
    { "saturation", { TT_SATURATION, 50, -1 } },
    { "vibrance and a wheel", { TT_VIBRANCE, -70, TT_SHADOWS_HUE, 200, TT_SHADOWS_STRENGTH, 60, -1 } },
    { "clarity", { TT_CLARITY, 70, -1 } },
    { "texture", { TT_TEXTURE, 80, -1 } },
    { "dehaze", { TT_DEHAZE, 60, -1 } },
    { "noise", { TT_NOISE, 80, TT_NOISE_BRIGHTNESS, 80, TT_NOISE_COLOR, 80, -1 } },
    { "sharpness", { TT_SHARPNESS, 90, -1 } },
    { "tone curve", { -1 } },
    { "red curve", { -1 } },
    { "chroma curve", { -1 } },
    { "a hue curve", { -1 } },
    { "saturation by hue", { -1 } },
    { "a brightness curve", { -1 } },
  };
  static const int CURVES[][2] = { { 15, TT_CURVE_RGB }, { 16, TT_CURVE_RED }, { 17, TT_CURVE_CHROMA }, { 18, TT_HUE_HUE },
                                   { 19, TT_HUE_SAT }, { 20, TT_LUM_SAT } };
  if(!open_photo(path)) { failures++; return; }
  printf("%s: areas and the whole photo\n", path);
  tt_set_headroom(e, 1);
  tt_adjust plain = photo.start;
  set(&plain);
  set_areas(NULL, 0);
  tt_frame *none = shot();
  const float all[] = { -1, -1, 2, -1, 2, 2, -1, 2 };
  // the photo's left half as it is shown
  float half[8];
  const int middle = TT_PLACES / 2;
  const float *corners[] = { places.at[0], places.at[middle], places.at[(TT_PLACES - 1) * TT_PLACES + middle], places.at[(TT_PLACES - 1) * TT_PLACES] };
  // and more, as lens correction bends the edges
  const float *center = places.at[middle * TT_PLACES + middle];
  for(int k = 0; k < 8; k++) half[k] = corners[k / 2][k % 2] + 0.2 * (corners[k / 2][k % 2] - center[k % 2]);
  for(size_t k = 0; k < sizeof(SLIDERS) / sizeof(SLIDERS[0]); k++)
  {
    const char *what = SLIDERS[k].what;
    // a photo of 46 megapixels that is made small has no use for more sharpness
    const bool close = !strcmp(what, "sharpness");
    tt_frame *before = none;
    if(close)
    {
      set_areas(NULL, 0);
      set(&plain);
      tt_set_view(e, &(tt_view){ 1600, 1000, 1, 0.5, 0.5 });
      tt_wait(e);
      before = shot();
    }
    tt_adjust a = photo.start;
    change(&a, SLIDERS[k].values);
    for(int c = 0; c < 6; c++)
      if(CURVES[c][0] == (int)k)
        a.curves[CURVES[c][1]] = CURVES[c][1] <= TT_CURVE_CHROMA ? bend(0.5, 0.65, 0, 1) : (tt_shape){ .count = 3, .x = { 0.1, 0.4, 0.8 }, .y = { 0.5, -0.4, 0.2 } };
    set_areas(NULL, 0);
    set(&a);
    tt_frame *whole = shot();
    set(&plain);
    tt_area one = area(1);
    one.adjust = a;
    one.mask_count = 1;
    one.masks[0] = shape(all, 8);
    set_areas(&one, 1);
    tt_frame *over = shot();
    double mean, did, outside, inside;
    const double most = difference(whole, over, &mean);
    difference(whole, before, &did);
    // these three go by brightness and by the haze's color, and what an area gets is corrected
    // for the photo's light already
    const bool light = photo.raw && (!strcmp(what, "highlights") || !strcmp(what, "shadows") || !strcmp(what, "dehaze"));
    const double allowed = fmax((light ? 0.35 : 0.02) * did, 1e-4);
    CHECK(did > 0.0001 && mean < allowed, "%s: an area over everything as the photo: at most %.4f, mean %.5f of %.5f",
          what, most, mean, did);
    one.masks[0] = shape(half, 8);
    set_areas(&one, 1);
    tt_frame *left = shot();
    part_differs(left, before, 0.5 + EDGE, 1, &outside);
    part_differs(left, whole, 0, 0.5 - EDGE, &inside);
    CHECK(outside < 1e-5 && inside < allowed, "%s: only in the left half: mean %.6f outside, %.5f inside", what, outside, inside);
    if(close)
    {
      tt_set_view(e, &(tt_view){ 1600, 1000, 0, 0.5, 0.5 });
      tt_wait(e);
      tt_frame_release(before);
    }
    tt_frame_release(left);
    tt_frame_release(over);
    tt_frame_release(whole);
  }
  // what an area's panels are switched off for, and what does not count in an area
  tt_area one = area(1);
  one.mask_count = 1;
  one.masks[0] = shape(all, 8);
  one.adjust.values[TT_EXPOSURE] = 2;
  one.adjust.values[TT_LIGHT] = 0;
  one.adjust.values[TT_BLACK_AND_WHITE] = 1;
  one.adjust.values[TT_VIGNETTE] = 100;
  one.adjust.values[TT_TONE] = TT_AGX;
  one.adjust.values[TT_GRAIN] = 100;
  set_areas(&one, 1);
  tt_frame *off = shot();
  double mean;
  double most = difference(off, none, &mean);
  CHECK(most == 0, "panels that are off, and what is only for the whole photo: %.5f", most);
  // contrast is steeper around middle gray, both ways. What is far from it has no room to become darker or brighter
  const double gray = log2(0.1845);
  double spread[3];
  static double at_start[100 * 100];
  set_areas(NULL, 0);
  for(int k = 0; k < 100 * 100; k++)
  {
    float rgb[3];
    look((k % 100 + 0.5) / 100, (k / 100 + 0.5) / 100, rgb);
    at_start[k] = log2(fmax(rgb[1], 0.001));
  }
  one.adjust = photo.start;
  for(int k = 0; k < 3; k++)
  {
    double sum = 0, square = 0;
    int places_near = 0;
    one.adjust.values[TT_CONTRAST] = 60 * (k - 1);
    set_areas(&one, 1);
    for(int j = 0; j < 100; j++)
      for(int i = 0; i < 100; i++)
      {
        if(fabs(at_start[100 * j + i] - gray) > 1.5) continue;
        float rgb[3];
        look((i + 0.5) / 100, (j + 0.5) / 100, rgb);
        const double v = log2(fmax(rgb[1], 0.001));
        sum += v;
        square += v * v;
        places_near++;
      }
    spread[k] = places_near < 100 ? 0 : sqrt(square / places_near - pow(sum / places_near, 2));
  }
  CHECK(spread[0] < 0.9 * spread[1] && spread[2] > 1.1 * spread[1], "contrast in an area: spread of %.3f, %.3f, %.3f stops", spread[0], spread[1], spread[2]);
  tt_frame_release(off);
  tt_frame_release(none);
}

/* ----------------------------------------------------------------- storing */

static const tt_control COUNTS[] = {
  TT_CONTRAST, TT_EXPOSURE, TT_HIGHLIGHTS, TT_SHADOWS, TT_WHITES, TT_BLACKS, TT_SHADOWS_HUE, TT_SHADOWS_STRENGTH, TT_HIGHS_BRIGHTNESS,
  TT_VIBRANCE, TT_SATURATION, TT_TEXTURE, TT_CLARITY, TT_DEHAZE, TT_NOISE, TT_SHARPNESS };

static tt_area random_area(const int id, const bool ranges)
{
  tt_area a = area(id);
  snprintf(a.name, sizeof(a.name), "%s %d = 50%%, \n?", id % 2 ? "Himmel & S\u00f8" : "Face", id);
  a.feather = random() % 101;
  a.opacity = 40 + random() % 61;
  a.inverted = random() % 4 == 0;
  a.mask_count = 1 + random() % 4;
  for(int k = 0; k < a.mask_count; k++)
  {
    a.masks[k] = random_mask(ranges);
    a.masks[k].use = k ? random() % 3 : TT_ADD;
  }
  for(size_t k = 0; k < sizeof(COUNTS) / sizeof(COUNTS[0]); k++)
  {
    float low, high;
    tt_control_name(COUNTS[k], &low, &high);
    if(random() % 2) a.adjust.values[COUNTS[k]] = low + (high - low) * (0.25f + 0.5f * chance());
  }
  if(random() % 2)
  {
    a.adjust.values[TT_WHITE_CHOSEN] = 1;
    a.adjust.values[TT_TEMPERATURE] = 3000 + 5000 * chance();
    a.adjust.values[TT_TINT] = 60 * chance() - 30;
  }
  for(int c = 0; c < TT_CURVES; c++)
    if(random() % 3 == 0)
      a.adjust.curves[c] = c <= TT_CURVE_CHROMA ? bend(0.3f + 0.4f * chance(), 0.3f + 0.4f * chance(), 0, 1)
        : (tt_shape){ .count = 3, .x = { 0.1, 0.4, 0.8 }, .y = { chance() - 0.5f, chance() - 0.5f, chance() - 0.5f } };
  return a;
}

static bool near(const float a, const float b) // as many digits as are kept
{
  return fabsf(a - b) <= 2e-6f * fmaxf(1, fabsf(a));
}

static bool equal_areas(const tt_area *a, const tt_area *b)
{
  if(a->id != b->id || a->on != b->on || strcmp(a->name, b->name) || !near(a->feather, b->feather) || !near(a->opacity, b->opacity)
     || a->inverted != b->inverted || a->mask_count != b->mask_count) return false;
  for(int k = 0; k < a->mask_count; k++)
  {
    const tt_mask *m = &a->masks[k], *n = &b->masks[k];
    if(m->kind != n->kind || m->use != n->use || m->inverted != n->inverted || m->count != n->count
       || strcmp(m->object, n->object)) return false;
    for(int i = 0; i < 8; i++) if(!near(m->values[i], n->values[i])) return false;
    for(int i = 0; i < m->count; i++) if(!near(m->numbers[i], n->numbers[i])) return false;
  }
  for(int c = 0; c < TT_CONTROLS; c++) if(!near(a->adjust.values[c], b->adjust.values[c])) return false;
  for(int c = 0; c < TT_CURVES; c++)
  {
    if(a->adjust.curves[c].count != b->adjust.curves[c].count) return false;
    for(int k = 0; k < a->adjust.curves[c].count; k++)
      if(!near(a->adjust.curves[c].x[k], b->adjust.curves[c].x[k]) || !near(a->adjust.curves[c].y[k], b->adjust.curves[c].y[k])) return false;
  }
  return true;
}

/* as an sRGB file has it, which knows no colors that are stronger than its own */
static void clip(float rgb[3])
{
  static const float to[3][3] = { { 1.660491f, -0.587641f, -0.072850f }, { -0.124550f, 1.132900f, -0.008349f }, { -0.018151f, -0.100579f, 1.118730f } };
  static const float back[3][3] = { { 0.627404f, 0.329283f, 0.043313f }, { 0.069097f, 0.919540f, 0.011362f }, { 0.016391f, 0.088013f, 0.895595f } };
  float in[3] = { 0 }, out[3] = { 0 };
  for(int c = 0; c < 3; c++)
    for(int k = 0; k < 3; k++) in[c] += to[c][k] * rgb[k];
  for(int c = 0; c < 3; c++)
    for(int k = 0; k < 3; k++) out[c] += back[c][k] * fminf(fmaxf(in[k], 0), 1);
  memcpy(rgb, out, sizeof(out));
}

/* The mean of each of these parts of a picture, and how much of it is at the limit of what the screen shows */
static void cells(grid means[4])
{
  static int count[ROWS][COLUMNS];
  memset(means, 0, 4 * sizeof(grid));
  memset(count, 0, sizeof(count));
  for(int y = 0; y < last->height; y++)
  {
    const __fp16 *p = (const __fp16 *)((const char *)last->pixels + y * last->bytes_per_row);
    const int j = y * ROWS / last->height;
    for(int x = 0; x < last->width; x++, p += 4)
    {
      const int i = x * COLUMNS / last->width;
      float rgb[3] = { p[0], p[1], p[2] };
      means[3][j][i] += fmaxf(rgb[0], fmaxf(rgb[1], rgb[2])) > 0.999f || fminf(rgb[0], fminf(rgb[1], rgb[2])) < 0.001f;
      clip(rgb);
      for(int c = 0; c < 3; c++) means[c][j][i] += rgb[c];
      count[j][i]++;
    }
  }
  for(int c = 0; c < 4; c++)
    for(int j = 0; j < ROWS; j++)
      for(int i = 0; i < COLUMNS; i++) means[c][j][i] /= fmax(count[j][i], 1);
}

/* Without the parts that are mostly at the limit, as a file cuts that off in another way. */
static double cells_differ(grid a[4], grid b[4], double *most)
{
  double sum = 0;
  int count = 0;
  *most = 0;
  for(int c = 0; c < 3; c++)
    for(int j = 0; j < ROWS; j++)
      for(int i = 0; i < COLUMNS; i++)
      {
        if(a[3][j][i] > 0.5 || b[3][j][i] > 0.5) continue;
        const double d = fabs(a[c][j][i] - b[c][j][i]);
        sum += d;
        *most = fmax(*most, d);
        count++;
      }
  CHECK(count / 3 > ROWS * COLUMNS / 4, "%d parts of the picture can be compared", count / 3);
  return count ? sum / count : 1;
}

static double thumbnail_mean;

static void on_thumbnail(void *c, const tt_thumbnail *t)
{
  double sum = 0;
  const uint8_t *p = t->pixels;
  for(int k = 0; p && k < t->width * t->height; k++) sum += p[4 * k + 1];
  thumbnail_mean = p ? sum / (t->width * t->height) : -1;
}

static double thumbnail(void)
{
  thumbnail_mean = -1;
  tt_render_thumbnail(e, photo.id, 440);
  tt_wait(e);
  return thumbnail_mean;
}

static void on_saved(void *c, const char *path, const char *error)
{
  if(error) { failures++; printf("  WRONG  %s: %s\n", path, error); }
}

/* As the file that an export makes looks when it is opened. */
/* what a file shows */
static void file_cells(const char *file, grid means[4])
{
  if(!open_photo(file)) { failures++; return; }
  tt_adjust a = photo.start;
  a.values[TT_TONE] = TT_AS_IN_FILE;
  set(&a);
  cells(means);
}

static void exported(grid means[4])
{
  char file[1200];
  snprintf(file, sizeof(file), "%s/exported.tif", work);
  unlink(file);
  tt_export(e, file);
  tt_wait(e);
  file_cells(file, means);
}

static int frozen, delivered;
static void on_frozen(void *c, int32_t failed) { frozen = failed ? -1 : 1; }
static void on_delivered(void *c, const tt_delivered *result)
{
  delivered = !result->problem;
  if(result->problem) printf("%s: %s\n", result->path, result->problem);
}

/* as the Export tab does it: the edits are written down, and another photo gets them */
static void queued(const char *path, const int32_t id, grid means[4])
{
  char other[1200], settings[1200], file[1200], command[4000];
  const char *ending = strrchr(path, '.');
  snprintf(other, sizeof(other), "%s/other%s", work, ending ? ending : "");
  snprintf(settings, sizeof(settings), "%s/%d.xmp", work, id);
  snprintf(file, sizeof(file), "%s/queued.tif", work);
  snprintf(command, sizeof(command), "cp '%s' '%s'", path, other);
  unlink(file);
  // without metadata, as the engine's own export here: darktable makes files with and without
  // a camera's facts smaller in two ways, and then the same pixels look a little different
  const tt_recipe recipe = { .type = TT_TIFF, .bits = 16, .color = TT_SRGB, .metadata = TT_METADATA_NONE };
  frozen = delivered = 0;
  CHECK(!system(command) && tt_freeze(e, &id, 1, work, on_frozen, NULL), "the edits are written down");
  tt_wait(e);
  CHECK(frozen == 1 && tt_deliver(e, other, settings, &recipe, file, on_delivered, NULL), "and given to another photo");
  tt_wait(e);
  CHECK(delivered, "there is a file");
  unlink(other);
  file_cells(file, means);
}

static void close_photo(void)
{
  tt_close(e);
  tt_wait(e);
}

#define PARTS 5

/* what is on screen at 100 %, in the middle and near the corners */
static void parts(tt_frame *to[PARTS])
{
  static const float at[PARTS][2] = { { 0.5, 0.5 }, { 0.2, 0.2 }, { 0.8, 0.2 }, { 0.2, 0.8 }, { 0.8, 0.8 } };
  for(int k = 0; k < PARTS; k++)
  {
    tt_set_view(e, &(tt_view){ 1200, 900, 1, at[k][0], at[k][1] });
    tt_wait(e);
    to[k] = shot();
  }
  tt_set_view(e, &(tt_view){ 1600, 1000, 0, 0.5, 0.5 });
  tt_wait(e);
}

/* The mean difference of squares of 32 pixels, where only few pixels are at a limit. Both are released. */
static double parts_apart(tt_frame *a[PARTS], tt_frame *b[PARTS], double *most)
{
  double sum = 0;
  int count = 0;
  *most = 0;
  for(int k = 0; k < PARTS; k++)
  {
    CHECK(a[k]->width == b[k]->width && a[k]->height == b[k]->height && a[k]->left == b[k]->left && a[k]->top == b[k]->top,
          "part %d is at the same place in both", k);
    for(int y = 0; y + 32 <= a[k]->height && y + 32 <= b[k]->height; y += 32)
      for(int x = 0; x + 32 <= a[k]->width && x + 32 <= b[k]->width; x += 32)
      {
        double means[2][3] = { { 0 } };
        int limit = 0;
        for(int n = 0; n < 2 * 32 * 32; n++)
        {
          const tt_frame *f = n & 1 ? b[k] : a[k];
          const __fp16 *p = (const __fp16 *)((const char *)f->pixels + (y + n / 64) * f->bytes_per_row) + 4 * (x + n / 2 % 32);
          float rgb[3] = { p[0], p[1], p[2] };
          limit += fmaxf(rgb[0], fmaxf(rgb[1], rgb[2])) > 0.999f || fminf(rgb[0], fminf(rgb[1], rgb[2])) < 0.001f;
          clip(rgb);
          for(int c = 0; c < 3; c++) means[n & 1][c] += rgb[c] / 1024;
        }
        for(int c = 0; c < 3 && limit < 100; c++, count++)
        {
          const double d = fabs(means[0][c] - means[1][c]);
          sum += d;
          *most = fmax(*most, d);
        }
      }
    tt_frame_release(a[k]);
    tt_frame_release(b[k]);
  }
  CHECK(count > 1000, "%d values can be compared at 100 %%", count);
  return count ? sum / count : 1;
}

static void stored_areas(const char *path, const unsigned seed)
{
  grid view[4], file[4], second[4], plain_view[4], plain_file[4];
  tt_frame *on_screen[PARTS], *in_file[PARTS];
  double mean, most;
  if(!open_photo(path)) { failures++; return; }
  printf("%s: areas are kept, seed %u\n", path, seed);
  tt_set_headroom(e, 1);
  srandom(seed);
  set_areas(NULL, 0);
  const tt_adjust start = photo.start;
  set(&start);
  tt_frame *none = shot();
  const double plain_small = thumbnail();

  const int count = 2 + seed % 3;
  tt_area a[4];
  for(int k = 0; k < count; k++) a[k] = random_area(2 + 3 * k, k != 1);
  a[count - 1].on = seed % 2;
  tt_adjust values = photo.start;
  values.values[TT_EXPOSURE] = 0.4f;
  values.values[TT_SATURATION] = 20;
  if(seed > 3)
  {
    values.values[TT_STRAIGHTEN] = 3;
    values.values[TT_CROP_SIZE] = 0.7;
    values.values[TT_CROP_X] = 0.4;
  }
  // A small picture is never quite the file made smaller: a crop, for one, begins at a whole
  // pixel of the screen. So what matters is how far this one is from it without areas.
  set(&values);
  tt_wait(e);
  cells(plain_view);
  exported(plain_file);
  const double usual = cells_differ(plain_view, plain_file, &most);
  open_photo(path);
  set(&values);
  tt_frame *without = shot();
  set_areas(a, count);
  tt_frame *with = shot();
  cells(view);
  const double small = thumbnail();
  difference(without, with, &mean);
  CHECK(mean > 0.001, "%d areas change something: mean %.4f", count, mean);
  close_photo();
  CHECK(edited == 1, "the photo counts as edited");

  open_photo(path);
  bool all = areas_count == count;
  for(int k = 0; all && k < count; k++) all = equal_areas(&a[k], &areas_then[k]);
  CHECK(all, "all %d areas are there again", count);
  tt_frame *again = shot();
  most = difference(with, again, &mean);
  // Numbers are kept with seven digits. The haze's color differs in the last ones between two searches, as the
  // pieces they are made in depend on the time each takes, and strong haze removal shows it in single pixels.
  bool hazy = false;
  for(int k = 0; k < count; k++) hazy |= a[k].on && a[k].adjust.values[TT_DEHAZE] != 0;
  CHECK(most < (hazy ? 0.05 : 0.004) && mean < (hazy ? 5e-5 : 1e-5), "opened again, it is the same picture: at most %.5f, mean %.6f", most, mean);
  const double small_again = thumbnail();
  CHECK(small > 0 && fabs(small - small_again) < 0.2, "and the same thumbnail: %.2f, %.2f, without areas %.2f", small, small_again, plain_small);
  const int32_t id = photo.id;
  parts(on_screen);
  exported(file);
  const double looks = cells_differ(view, file, &most), looks_most = most;
  parts(in_file);
  mean = parts_apart(on_screen, in_file, &most);
  CHECK(mean < 0.0005 && most < 0.01, "at 100 %% it is the export: mean %.5f, at most %.4f", mean, most);
  queued(path, id, second);
  mean = cells_differ(file, second, &most);
  // that one has 16 bits, which cut off a raw photo's noise above white and below black
  CHECK(mean < 0.001 && most < 0.02, "and so does one from the queue: mean %.5f, at most %.4f", mean, most);

  open_photo(path);
  for(int k = 0; k < areas_count; k++) areas_then[k].on = false;
  set_areas(areas_then, areas_count);
  tt_frame *off = shot();
  most = difference(off, without, NULL);
  CHECK(most == 0, "all areas switched off: %.5f", most);
  close_photo();
  open_photo(path);
  CHECK(areas_count == count, "and they are still there: %d", areas_count);
  set_areas(NULL, 0);
  set(&photo.start);
  tt_frame *back = shot();
  most = difference(back, none, NULL);
  CHECK(most == 0, "without areas and adjustments: %.5f", most);
  close_photo();
  CHECK(edited == 0, "the photo does not count as edited any more");
  open_photo(path);
  CHECK(areas_count == 0, "and no areas are left");

  // Dehaze, sharpness, noise, clarity and texture go by a pixel's surroundings and look a little different in a
  // fitted view than in the whole picture, in Adjust as well. At 100 %, above, they are the same. Without them the
  // fitted view has to be right, too.
  static const tt_control SURROUNDINGS[] = { TT_DEHAZE, TT_SHARPNESS, TT_NOISE, TT_CLARITY, TT_TEXTURE };
  const double limit = usual + 0.004;
  printf("  the export and a fitted view: mean %.4f, at most %.4f, without areas %.4f\n", looks, looks_most, usual);
  if(looks >= limit)
  {
    tt_area simple[4];
    for(int k = 0; k < count; k++)
    {
      simple[k] = a[k];
      for(int c = 0; c < 5; c++) simple[k].adjust.values[SURROUNDINGS[c]] = photo.start.values[SURROUNDINGS[c]];
    }
    open_photo(path);
    set(&values);
    set_areas(simple, count);
    tt_wait(e);
    cells(plain_view);
    exported(plain_file);
    mean = cells_differ(plain_view, plain_file, &most);
    CHECK(mean < limit, "without what goes by a pixel's surroundings the export looks the same: mean %.4f, at most %.4f, limit %.4f", mean, most, limit);
    open_photo(path);
    set_areas(NULL, 0);
  }
  open_photo(path);
  set(&photo.start);
  close_photo();

  for(int k = 0; k < count; k++) free_masks(&a[k]);
  tt_frame *const frames[] = { none, without, with, again, off, back };
  for(int k = 0; k < 6; k++) tt_frame_release(frames[k]);
}

/* ------------------------------------------------------------------ places */

static void set_retouch(const tt_spot *spots, int count, bool on);
static tt_spot spot(int kind, const float *points, int count, float size, float dx, float dy);

/* The middle of all that is not the same in both, from 0 to 1 over the picture; returns how many pixels. */
static double changed_at(const tt_frame *a, const tt_frame *b, double *x, double *y)
{
  double sum = 0;
  *x = *y = 0;
  if(a->width != b->width || a->height != b->height) return 0;
  for(int j = 0; j < a->height; j++)
  {
    const __fp16 *p = (const __fp16 *)((const char *)a->pixels + j * a->bytes_per_row);
    const __fp16 *q = (const __fp16 *)((const char *)b->pixels + j * b->bytes_per_row);
    for(int i = 0; i < a->width; i++)
    {
      const bool changed = fabs((double)p[4 * i + 1] - q[4 * i + 1]) > 0.002;
      sum += changed;
      *x += changed * i;
      *y += changed * j;
    }
  }
  *x /= sum * a->width;
  *y /= sum * a->height;
  return sum;
}

/* some small areas in the photo as it shows now, without any */
static void small_areas(const int tries)
{
  tt_frame *none = shot();
  for(int k = 0; k < tries; k++)
  {
    const int column = 4 + random() % (TT_PLACES - 8), row = 4 + random() % (TT_PLACES - 8);
    const float *at = places.at[row * TT_PLACES + column];
    tt_area a = area(1);
    a.mask_count = 1;
    a.masks[0] = radial(at[0], at[1], 0.03, 0.03, 0);
    a.adjust.values[TT_EXPOSURE] = 3;
    set_areas(&a, 1);
    double x, y;
    const double sum = changed_at(none, last, &x, &y);
    const double wanted_x = column / (TT_PLACES - 1.0), wanted_y = row / (TT_PLACES - 1.0);
    CHECK(sum > 100 && fabs(x - wanted_x) < 0.01 && fabs(y - wanted_y) < 0.01, "a spot for %.3f, %.3f is at %.3f, %.3f", wanted_x, wanted_y, x, y);
  }
  set_areas(NULL, 0);
  tt_frame_release(none);
}

/* A turned photo at 100 %, after it was shown at other sizes: areas and spots are where they are in the
 * photo that was opened just now */
static void zoomed(const char *path)
{
  static const float turns[] = { 6, 5, 3 };
  static const tt_view whole = { 1600, 1000, 0, 0.5, 0.5 }, close = { 1600, 1000, 1, 0.45, 0.55 }, half = { 1600, 1000, 0.5, 0.5, 0.5 };
  const float at[2] = { 0.45, 0.35 };
  const tt_spot s = spot(TT_CLONE, at, 1, 0.02, 0.05, 0.04);
  for(size_t k = 0; k < sizeof(turns) / sizeof(turns[0]); k++)
  {
    tt_adjust a = photo.start;
    a.values[TT_FRAME] = 1;
    a.values[TT_TURN] = turns[k];
    set(&a);
    tt_area one = area(1);
    one.adjust.values[TT_EXPOSURE] = 2;
    tt_frame *first = NULL, *second = NULL;
    tt_places before = { 0 };
    float furthest = 0;
    for(int again = 0; again < 2; again++)
    {
      tt_close(e);
      open_photo(path);
      set(&a);
      if(again)
      {
        // the edits come while the turned picture is still in memory from another size
        tt_set_view(e, &whole); tt_wait(e);
        tt_set_view(e, &close); tt_wait(e);
        tt_set_view(e, &half); tt_wait(e);
        tt_set_view(e, &whole); tt_wait(e);
      }
      tt_set_view(e, &close);
      tt_wait(e);
      set_areas(&one, 1);
      set_retouch(&s, 1, true);
      tt_wait(e);
      if(!again) { first = shot(); before = places; }
      else second = shot();
      set_retouch(NULL, 0, true);
      set_areas(NULL, 0);
    }
    for(int p = 0; p < TT_PLACES * TT_PLACES; p++)
      for(int c = 0; c < 2; c++) furthest = fmaxf(furthest, fabsf(places.at[p][c] - before.at[p][c]));
    double mean;
    const double most = part_differs(first, second, 0, 1, &mean);
    CHECK(furthest == 0 && most < 0.002, "turned (%g) and zoomed before: places %.6f and the picture %.4f away", turns[k], furthest, most);
    tt_frame_release(first);
    tt_frame_release(second);
    tt_set_view(e, &whole);
    set(&photo.start);
  }
}

static void where(const char *path)
{
  if(!open_photo(path)) { failures++; return; }
  printf("%s: places\n", path);
  tt_set_headroom(e, 1);
  set(&photo.start);
  set_areas(NULL, 0);
  CHECK(places.photo == photo.id, "the window knows where the photo's places are");
  small_areas(6);
  zoomed(path);
}

/* ------------------------------------------------ a photo that is cropped */

/* Another color everywhere, so that a color tells the place. */
static void place_color(const int x, const int y, float rgb[3])
{
  rgb[0] = 0.05f + 0.5f * x / WIDE;
  rgb[1] = 0.05f + 0.5f * y / HIGH;
  rgb[2] = 0.3f;
}

/* Where in the picture this color is, as masks count. */
static void place_of(const tt_frame *whole, const float rgb[3], double place[2])
{
  double least = INFINITY;
  for(int j = 0; j < whole->height; j++)
  {
    const __fp16 *p = (const __fp16 *)((const char *)whole->pixels + j * whole->bytes_per_row);
    for(int i = 0; i < whole->width; i++, p += 4)
    {
      const double off = pow(p[0] - rgb[0], 2) + pow(p[1] - rgb[1], 2) + pow(p[2] - rgb[2], 2);
      if(off >= least) continue;
      least = off;
      place[0] = (i + 0.5) / whole->width;
      place[1] = (j + 0.5) / whole->height * TALL;
    }
  }
}

static const struct { const char *name; float turn, straighten, vertical, horizontal, size, x, y; } FRAMES[] = {
  { "turned right", 6, 0, 0, 0, 1, 0.5, 0.5 }, { "turned left", 5, 0, 0, 0, 1, 0.5, 0.5 }, { "mirrored", 1, 0, 0, 0, 1, 0.5, 0.5 },
  { "straightened", 0, 9, 0, 0, 1, 0.5, 0.5 }, { "in perspective", 0, 0, 40, -25, 1, 0.5, 0.5 }, { "cropped", 0, 0, 0, 0, 0.5, 0.35, 0.6 },
  { "all of it", 6, -5, 20, 15, 0.6, 0.55, 0.45 } };

static void put_frame(tt_adjust *a, const int k)
{
  float *v = a->values;
  v[TT_FRAME] = 1;
  v[TT_TURN] = FRAMES[k].turn;
  v[TT_STRAIGHTEN] = FRAMES[k].straighten;
  v[TT_VERTICAL] = FRAMES[k].vertical;
  v[TT_HORIZONTAL] = FRAMES[k].horizontal;
  v[TT_CROP_SIZE] = FRAMES[k].size;
  v[TT_CROP_X] = FRAMES[k].x;
  v[TT_CROP_Y] = FRAMES[k].y;
}

/* areas and spots stay on the thing they were made for */
static void framed(const char *path)
{
  open_picture("places", place_color);
  printf("areas and spots in a photo that is cropped, turned and straightened\n");
  tt_adjust plain = photo.start;
  set(&plain);
  tt_frame *whole = shot();
  for(size_t k = 0; k < sizeof(FRAMES) / sizeof(FRAMES[0]); k++)
  {
    tt_adjust a = plain;
    put_frame(&a, k);
    const int came = places_came;
    set(&a);
    CHECK(places_came > came, "%s: the window hears about the places", FRAMES[k].name);
    double most = 0;
    for(int t = 0; t < 12; t++)
    {
      const int column = 2 + random() % (TT_PLACES - 4), row = 2 + random() % (TT_PLACES - 4);
      const float *at = places.at[row * TT_PLACES + column];
      float rgb[3];
      double there[2] = { 0 };
      look(column / (TT_PLACES - 1.0), row / (TT_PLACES - 1.0), rgb);
      place_of(whole, rgb, there);
      most = fmax(most, hypot(there[0] - at[0], there[1] - at[1]));
    }
    CHECK(most < 0.004, "  and they are right, up to %.4f", most);
    small_areas(3);

    // something cloned from far away changes the picture where the spot is, and only there
    tt_frame *none = shot();
    const int column = 10 + random() % 13, row = 10 + random() % 13;
    const float *at = places.at[row * TT_PLACES + column], *from = places.at[(row + 6) * TT_PLACES + column + 6];
    const tt_spot s = spot(TT_CLONE, at, 1, 0.03, from[0] - at[0], from[1] - at[1]);
    set_retouch(&s, 1, true);
    double x, y;
    const double sum = changed_at(none, last, &x, &y), wanted_x = column / (TT_PLACES - 1.0), wanted_y = row / (TT_PLACES - 1.0);
    CHECK(sum > 100 && fabs(x - wanted_x) < 0.01 && fabs(y - wanted_y) < 0.01, "  a clone for %.3f, %.3f is at %.3f, %.3f", wanted_x, wanted_y, x, y);
    float now[3], there[3];
    look(wanted_x, wanted_y, now);
    set_retouch(NULL, 0, true);
    look((column + 6) / (TT_PLACES - 1.0), (row + 6) / (TT_PLACES - 1.0), there);
    CHECK(fabsf(now[0] - there[0]) < 0.02 && fabsf(now[1] - there[1]) < 0.02, "  and shows what is at its source: %.3f, %.3f for %.3f, %.3f", now[0], now[1], there[0], there[1]);
    tt_frame_release(none);
  }

  // while the crop is changed, all of the photo shows
  tt_adjust a = plain;
  put_frame(&a, 5);
  set(&a);
  const tt_places cropped = places;
  tt_show_whole(e, true);
  tt_wait(e);
  CHECK(last->uncropped && memcmp(&places, &cropped, sizeof(places)), "around the crop the places are others");
  small_areas(2);
  tt_show_whole(e, false);
  tt_wait(e);
  CHECK(!last->uncropped && !memcmp(&places, &cropped, sizeof(places)), "and then as before");
  tt_frame_release(whole);

  if(!open_photo(path)) { failures++; return; }
  printf("%s: the same\n", path);
  tt_set_headroom(e, 1);
  for(size_t k = 0; k < sizeof(FRAMES) / sizeof(FRAMES[0]); k++)
  {
    a = photo.start;
    put_frame(&a, k);
    set(&a);
    small_areas(2);
  }
  set(&photo.start);
}

/* the mask that the window has now, for free() */
static uint8_t *shown_mask(size_t *size)
{
  *size = (size_t)mask_now.width * mask_now.height;
  uint8_t *copy = malloc(*size + 1);
  if(*size) memcpy(copy, mask_now.pixels, *size);
  return copy;
}

/* While the range of a mask is dragged the window gets quick masks, which are a little different. Whatever
 * happens then, the last one has to be the exact one. */
static void follow(const char *path)
{
  if(!open_photo(path)) { failures++; return; }
  printf("%s: the exact mask follows a drag\n", path);
  set(&photo.start);
  const tt_view whole = { 1600, 1000, 0, 0.5f, 0.5f }, close = { 1600, 1000, 1, 0.3f, 0.4f };
  tt_set_view(e, &whole);
  tt_area areas[3] = { area(1), area(2), area(3) };
  areas[0].masks[0] = (tt_mask){ .kind = TT_BRIGHTNESS_RANGE, .values = { 0.2, 0.5 } };
  areas[1].masks[0] = (tt_mask){ .kind = TT_BRIGHTNESS_RANGE, .values = { 0.5, 1 } };
  areas[2].masks[0] = radial(0.5, 0.35, 0.3, 0.2, 0);
  uint8_t *exact[3];
  size_t size[3];
  for(int k = 0; k < 3; k++)
  {
    areas[k].mask_count = 1;
    areas[k].feather = 10;
    areas[k].adjust.values[TT_EXPOSURE] = 0.5f;
  }
  set_areas(areas, 3);
  for(int k = 0; k < 3; k++)
  {
    tt_show_mask(e, areas[k].id);
    tt_wait(e);
    exact[k] = shown_mask(&size[k]);
  }
  static const char *const cases[] = {
    "it ends without a last movement", "it ends right after a step", "the view is zoomed in at once", "the view is zoomed in during it",
    "the view is moved after it", "another area is shown during it", "another area is shown after it", "an area with a drawn mask is shown",
    "the mask is hidden and shown again", "the next drag begins at once", "another area is chosen", "another photo is opened in between" };
  for(int round = 0; round < 3; round++)
    for(int k = 0; k < (int)(sizeof(cases) / sizeof(cases[0])); k++)
    {
      tt_show_mask(e, 1);
      tt_wait(e);
      int expected = 0;
      tt_drag_began(e);
      for(int step = 6; step >= 0; step--)
      {
        mask_now.came = 0;
        areas[0].masks[0].values[1] = 0.5f + 0.03f * step;
        tt_set_areas(e, photo.id, areas, 3);
        usleep(16000);
      }
      if(k == 0)
      {
        usleep(400000);
        size_t now;
        uint8_t *quick = shown_mask(&now);
        // otherwise this test could not tell them apart
        CHECK(mask_now.came > 0 && (now != size[0] || memcmp(quick, exact[0], now)), "the one during the drag is another");
        free(quick);
      }
      if(k == 3) tt_set_view(e, &close);
      if(k == 5) tt_show_mask(e, 1 + (expected = 1));
      if(k == 8) { tt_show_mask(e, -1); usleep(random() % 50000); tt_show_mask(e, 1); }
      tt_drag_ended(e);
      if(k > 1) usleep(random() % 300000);
      if(k == 2) tt_set_view(e, &close);
      for(int move = 0; k == 4 && move < 10; move++)
      {
        tt_set_view(e, &(tt_view){ 1600, 1000, 1, 0.3f + 0.03f * move, 0.4f });
        usleep(random() % 60000);
      }
      if(k == 6) tt_show_mask(e, 1 + (expected = 1));
      if(k == 7) tt_show_mask(e, 1 + (expected = 2));
      if(k == 9) { tt_drag_began(e); usleep(random() % 100000); tt_drag_ended(e); }
      if(k == 10) tt_focus_area(e, 2, -1);
      if(k == 11)
      {
        tt_close(e);
        open_photo(path);
        tt_set_areas(e, photo.id, areas, 3);
        tt_show_mask(e, 1);
      }
      tt_wait(e);
      size_t now;
      uint8_t *last_one = shown_mask(&now);
      double mean = 0;
      for(size_t i = 0; now == size[expected] && i < now; i++) mean += abs(last_one[i] - exact[expected][i]) / (double)now;
      CHECK(mask_now.area == areas[expected].id && now == size[expected] && mean == 0, "exact at the end: %s, %.4f of 255 away", cases[k], mean);
      free(last_one);
      tt_focus_area(e, 0, -1);
      tt_set_view(e, &whole);
    }
  for(int k = 0; k < 3; k++) free(exact[k]);
  tt_show_mask(e, -1);
  set_areas(NULL, 0);
}

/* a photo with nothing but an area or a spot, and nothing changed in Adjust */
static void alone(const char *path)
{
  if(!open_photo(path)) { failures++; return; }
  printf("%s: only an area, only a spot\n", path);
  tt_set_headroom(e, 1);
  set(&photo.start);
  set_areas(NULL, 0);
  set_retouch(NULL, 0, true);
  tt_frame *none = shot();
  const double plain = thumbnail();
  tt_area one = area(1);
  one.mask_count = 1;
  one.masks[0] = radial(0.5, 0.35, 0.3, 0.2, 0);
  one.adjust.values[TT_EXPOSURE] = 1.5;
  one.adjust.values[TT_CLARITY] = 40;
  const float at[2] = { 0.4, 0.3 };
  const tt_spot s = spot(TT_CLONE, at, 1, 0.05, 0.2, 0.05);
  for(int k = 0; k < 2; k++)
  {
    const char *what = k ? "spot" : "area";
#define PUT(count, is_on) do { if(k) set_retouch(&s, count, is_on); else { one.on = is_on; set_areas(&one, count); } } while(0)
    double mean, most;
    PUT(1, true);
    tt_frame *with = shot();
    CHECK(difference(none, with, NULL) > 0.01, "the %s changes something", what);
    close_photo();
    CHECK(edited == 1, "%s: the photo counts as edited", what);
    for(int again = 0; again < 2; again++)
    {
      open_photo(path);
      tt_wait(e);
      most = difference(with, last, &mean);
      CHECK(most < 0.004 && mean < 1e-5, "%s: opened again, it is the same picture: at most %.5f", what, most);
      if(!again) close_photo();
    }
    PUT(1, false);
    most = difference(none, last, NULL);
    CHECK(most == 0, "%s: switched off, nothing of it is left: %.5f", what, most);
    close_photo();
    const double small = thumbnail();
    CHECK(fabs(small - plain) < 0.2, "%s: nor in the thumbnail: %.2f, before %.2f", what, small, plain);
    open_photo(path);
    tt_wait(e);
    most = difference(none, last, NULL);
    CHECK(most == 0, "%s: nor when it is opened again: %.5f", what, most);
    PUT(1, true);
    most = difference(with, last, &mean);
    CHECK(most < 0.004 && mean < 1e-5, "%s: and switched on it is back: at most %.5f", what, most);
    PUT(0, true);
    most = difference(none, last, NULL);
    CHECK(most == 0, "%s: taken away, nothing is left: %.5f", what, most);
    close_photo();
    CHECK(edited == 0, "%s: and the photo does not count as edited any more", what);
    open_photo(path);
    tt_frame_release(with);
#undef PUT
  }
  close_photo();
  tt_frame_release(none);
}

/* a look that is pasted leaves areas and spots alone */

static struct { int step, changed, failed; bool over; } news;

static void on_pasting(void *c, const tt_pasting *p)
{
  news.step = p->step;
  news.changed = p->photos_changed;
  news.failed = p->failed;
  news.over = p->finished;
  if(p->problem) printf("  photo %d: %s\n", p->photo, p->problem);
}

static void paste(char **paths)
{
  const uint32_t all = (1u << TT_PANELS) - 1;
  int32_t ids[2];
  tt_area areas[2][2];
  tt_frame *before[2], *start[2];
  printf("%s and %s: looks and areas\n", paths[0], paths[1]);
  tt_set_headroom(e, 1);
  srandom(7);
  for(int k = 0; k < 2; k++)
  {
    if(!open_photo(paths[k])) { failures++; return; }
    ids[k] = photo.id;
    set(&photo.start);
    for(int i = 0; i < 2; i++) areas[k][i] = random_area(1 + i, true);
    set_areas(areas[k], 2);
    const float at[2] = { 0.4, 0.3 };
    const tt_spot s = spot(TT_CLONE, at, 1, 0.02, 0.1, 0.05);
    set_retouch(&s, 1, true);
    start[k] = shot();
    if(!k)
    {
      tt_adjust a = photo.start;
      a.values[TT_EXPOSURE] = 0.5;
      a.values[TT_STRAIGHTEN] = 4;
      a.values[TT_CROP_SIZE] = 0.8;
      a.values[TT_CLARITY] = 20;
      set(&a);
    }
    before[k] = shot();
    close_photo();
  }
#define THERE(k, what)                                                                                   \
  do                                                                                                     \
  {                                                                                                      \
    bool good = open_photo(paths[k]) && areas_count == 2 && retouch_then.count == 1;                     \
    for(int i = 0; good && i < 2; i++) good = equal_areas(&areas[k][i], &areas_then[i]);                 \
    CHECK(good, "%s: photo %d has its own areas and its spot", what, k);                                 \
  } while(0)
  char *look = tt_copy_look(e, ids[0]);
  CHECK(!strstr(look, "area") && !strstr(look, "spot") && strstr(look, "straighten"), "the look is only the photo's: “%s”", look);
  open_photo(paths[0]);
  for(int k = 0; k < 2; k++) // first into one that is not open, and then into the open one
  {
    const char *what = k ? "pasted into the open photo" : "pasted";
    int step = tt_paste_look(e, &ids[1], 1, look, all);
    tt_wait(e);
    CHECK(news.over && news.changed == 1 && !news.failed, "%s: %d changed, %d failed", what, news.changed, news.failed);
    THERE(1, what);
    CHECK(photo.adjust.values[TT_CLARITY] == 20 && photo.adjust.values[TT_STRAIGHTEN] == 4, "  and the look");
    tt_frame *with = shot();
    set_areas(NULL, 0);
    double mean;
    difference(with, last, &mean);
    CHECK(mean > 0.0005, "  and the areas do something: mean %.4f", mean);
    set_areas(areas[1], 2);
    tt_frame_release(with);
    if(!k) { close_photo(); open_photo(paths[0]); }
    tt_restore_looks(e, step, false);
    tt_wait(e);
    CHECK(edited == 1, "  after undo it is still an edited photo");
    THERE(1, "undone");
    const double most = difference(last, before[1], &mean);
    CHECK(most < 0.004 && mean < 1e-5, "  and looks as before: at most %.5f, mean %.6f", most, mean);
  }
  // Reset all, with one of them open
  int step = tt_paste_look(e, ids, 2, "", all);
  tt_wait(e);
  CHECK(news.over && news.changed == 1 && edited == 1, "reset: %d changed", news.changed);
  for(int k = 0; k < 2; k++)
  {
    THERE(k, "reset");
    double mean;
    const double most = difference(last, start[k], &mean);
    CHECK(most < 0.004 && mean < 1e-5, "  and looks as if only they had been made: at most %.5f, mean %.6f", most, mean);
  }
  tt_restore_looks(e, step, false);
  tt_wait(e);
  for(int k = 0; k < 2; k++)
  {
    THERE(k, "reset undone");
    double mean;
    const double most = difference(last, before[k], &mean);
    CHECK(most < 0.004 && mean < 1e-5, "  and looks as before: at most %.5f, mean %.6f", most, mean);
  }
  tt_forget_looks(e, step);
  free(look);
  for(int k = 0; k < 2; k++)
  {
    for(int i = 0; i < 2; i++) free_masks(&areas[k][i]);
    tt_frame_release(before[k]);
    tt_frame_release(start[k]);
  }
#undef THERE
}

/* ------------------------------------------------------------------ speed */

#define STEPS 30

static int compare(const void *a, const void *b)
{
  const double d = *(const double *)a - *(const double *)b;
  return (d > 0) - (d < 0);
}

static void drag(const char *what, tt_area *areas, const int count, void (*step)(tt_area *a, int k), const int part)
{
  double took[STEPS];
  int smaller = 0;
  step(areas, 0);
  set_areas(areas, count);
  tt_focus_area(e, areas->id, part);
  tt_wait(e);
  tt_drag_began(e);
  for(int k = 0; k < STEPS; k++)
  {
    step(areas, k + 1);
    const double t = now_ms();
    tt_set_areas(e, photo.id, areas, count);
    tt_wait(e);
    took[k] = now_ms() - t;
    smaller += last->reduced;
  }
  const double first = took[0], ended = now_ms();
  tt_drag_ended(e);
  tt_wait(e);
  const double sharp = now_ms() - ended;
  qsort(took, STEPS, sizeof(double), compare);
  printf("  %-34s first %4.0f  median %3.0f  95 of 100 %3.0f  worst %4.0f ms  smaller %2d  sharp after %4.0f\n", what, first, took[STEPS / 2],
         took[(int)(STEPS * 0.95) - 1], took[STEPS - 1], smaller, sharp);
}

static void step_exposure(tt_area *a, const int k) { a->adjust.values[TT_EXPOSURE] = -1 - 0.02f * k; }
static void step_highlights(tt_area *a, const int k) { a->adjust.values[TT_HIGHLIGHTS] = -30 - k; }
static void step_clarity(tt_area *a, const int k) { a->adjust.values[TT_CLARITY] = 30 + k; }
static void step_curve(tt_area *a, const int k) { a->adjust.curves[TT_CURVE_RGB] = bend(0.5, 0.5 + 0.005 * k, 0, 1); }
static void step_opacity(tt_area *a, const int k) { a->opacity = 90 - k; }
static void step_gradient(tt_area *a, const int k) { a->masks[0].values[3] = 0.3f + 0.003f * k; }
static void step_radial(tt_area *a, const int k) { a->masks[0].values[0] = 0.3f + 0.01f * k; }
static void step_feather(tt_area *a, const int k) { a->feather = 30 + k; }
static void step_range(tt_area *a, const int k) { a->masks[0].values[1] = 0.6f + 0.005f * k; }

static float painted[TT_STROKE + 2 * STEPS + 2];
static void step_brush(tt_area *a, const int k)
{
  a->masks[0].count = TT_STROKE + 2 * (k + 1);
  painted[4] = k + 1;
}

static void speed(const char *path)
{
  if(!open_photo(path)) { failures++; return; }
  printf("%s in %d x %d\n", strrchr(path, '/') ? strrchr(path, '/') + 1 : path, last->shown_width, last->shown_height);
  painted[1] = 0.04;
  painted[2] = 0.5;
  painted[3] = 1;
  for(int k = 0; k <= STEPS; k++)
  {
    painted[TT_STROKE + 2 * k] = 0.2 + 0.015 * k;
    painted[TT_STROKE + 2 * k + 1] = 0.3 + 0.05 * sin(k / 4.0);
  }
  for(int several = 0; several < 2; several++)
  {
    // one area, or five with something in all of them
    tt_area a[5];
    const int count = several ? 5 : 1;
    printf(" %d area%s\n", count, several ? "s" : "");
    for(int k = 0; k < 5; k++)
    {
      a[k] = area(k + 1);
      a[k].mask_count = 1;
      a[k].masks[0] = k % 2 ? radial(0.2 + 0.15 * k, 0.3, 0.2, 0.2, 0) : linear(0.5, 0, 0.5, 0.3);
      a[k].feather = 50;
      a[k].adjust.values[TT_EXPOSURE] = -1;
      if(!k) continue;
      a[k].adjust.values[TT_SATURATION] = 20;
      a[k].adjust.values[TT_CLARITY] = 20;
      a[k].adjust.values[TT_SHADOWS] = 30;
    }
    drag("exposure", a, count, step_exposure, TT_EXPOSURE);
    drag("highlights", a, count, step_highlights, TT_HIGHLIGHTS);
    drag("clarity", a, count, step_clarity, TT_CLARITY);
    drag("tone curve", a, count, step_curve, TT_CONTROLS + TT_CURVE_RGB);
    drag("opacity", a, count, step_opacity, -1);
    drag("moving a gradient", a, count, step_gradient, -1);
    a->masks[0] = radial(0.3, 0.3, 0.2, 0.15, 20);
    drag("moving a radial gradient", a, count, step_radial, -1);
    drag("feather of a radial gradient", a, count, step_feather, -1);
    a->masks[0] = brush(painted, TT_STROKE + 2);
    a->feather = 10;
    drag("painting", a, count, step_brush, -1);
    a->feather = 50;
    a->masks[0] = (tt_mask){ .kind = TT_BRIGHTNESS_RANGE, .values = { 0.4, 0.7 } };
    drag("moving a brightness range", a, count, step_range, -1);
    drag("exposure in a brightness range", a, count, step_exposure, TT_EXPOSURE);
  }
}

/* ------------------------------------------------------------------- main */

/* -------------------------------------------------------------- retouching */

static void set_retouch(const tt_spot *spots, const int count, const bool on)
{
  if(!tt_set_retouch(e, photo.id, &(tt_retouch){ on, count, spots })) { failures++; printf("  WRONG  the photo is not open\n"); }
  tt_wait(e);
}

/* light from the left with a pattern as fine as cloth, darker below, and dust on it */
static const float DUST[][3] = { { 300, 200, 9 }, { 800, 250, 14 }, { 620, 610, 11 } };
static float clean(const int x, const int y)
{
  const float light = 0.12f + 0.2f * x / WIDE, cloth = 1 + 0.06f * sinf(x * 0.9f) * sinf(y * 0.7f);
  return light * cloth * (y < 500 ? 1 : 0.4f);
}
static void clean_color(const int x, const int y, float rgb[3])
{
  rgb[0] = clean(x, y);
  rgb[1] = rgb[0] * 0.9f;
  rgb[2] = rgb[0] * 0.7f;
}
static void dusty_color(const int x, const int y, float rgb[3])
{
  clean_color(x, y, rgb);
  float dust = 0;
  for(int k = 0; k < 3; k++) dust = fmaxf(dust, fminf(fmaxf(DUST[k][2] - hypotf(x + 0.5f - DUST[k][0], y + 0.5f - DUST[k][1]), 0) / 3, 1));
  // and a scratch
  if(x > 850 && x < 1050 && fabsf(y + 0.5f - (0.3f * (x - 850) + 100)) < 3) dust = 1;
  for(int c = 0; c < 3; c++) rgb[c] *= 1 - 0.8f * dust;
}

static tt_spot spot(const int kind, const float *points, const int count, const float size, const float dx, const float dy)
{
  return (tt_spot){ .kind = kind, .size = size, .feather = 40, .opacity = 100, .source = { points[0] + dx, points[1] + dy },
                    .count = count, .points = points };
}

/* the mean difference of two pictures around a place, in the picture's own units */
static double around(const tt_frame *a, const tt_frame *b, const float x, const float y, const float reach, const float dx, const float dy)
{
  double sum = 0;
  int count = 0;
  const float scale = a->width;
  for(int j = (y - reach) * scale; j < (y + reach) * scale; j++)
    for(int i = (x - reach) * scale; i < (x + reach) * scale; i++)
    {
      if(hypotf((i + 0.5f) / scale - x, (j + 0.5f) / scale - y) > reach) continue;
      const __fp16 *p = (const __fp16 *)((const char *)a->pixels + j * a->bytes_per_row) + 4 * i;
      const __fp16 *q = (const __fp16 *)((const char *)b->pixels + (j + (int)lroundf(dy * scale)) * b->bytes_per_row) + 4 * (i + (int)lroundf(dx * scale));
      for(int c = 0; c < 3; c++) sum += fabs((double)p[c] - q[c]);
      count += 3;
    }
  return sum / count;
}

static void retouch(void)
{
  open_picture("clean", clean_color);
  tt_frame *good = shot();
  open_picture("dusty", dusty_color);
  tt_frame *dusty = shot();
  printf("healing and cloning, %d x %d\n", dusty->width, dusty->height);

  float at[3][2];
  for(int k = 0; k < 3; k++) { at[k][0] = DUST[k][0] / WIDE; at[k][1] = DUST[k][1] / WIDE; }
  for(int k = 0; k < 3; k++)
    for(int kind = TT_HEAL; kind <= TT_CLONE; kind++)
    {
      const float size = 1.7f * DUST[k][2] / WIDE, dx = 60.0f / WIDE, dy = 20.0f / WIDE;
      const tt_spot one = spot(kind, at[k], 1, size, dx, dy);
      set_retouch(&one, 1, true);
      tt_frame *with = shot();
      const double before = around(dusty, good, at[k][0], at[k][1], size, 0, 0), after = around(with, good, at[k][0], at[k][1], size, 0, 0);
      const double copied = around(with, dusty, at[k][0], at[k][1], size * 0.5f, dx, dy);
      // cloning brings the light of the other place, too
      CHECK(after < (kind == TT_HEAL ? 0.15 : 0.25) * before, "%s of spot %d: %.4f from the clean picture, before %.4f", kind == TT_HEAL ? "heal" : "clone", k, after, before);
      if(kind == TT_CLONE) CHECK(copied < 0.005, "it is what is at the other place: %.5f", copied);
      double most = 0;
      for(int o = 0; o < 3; o++) if(o != k) most = fmax(most, around(with, dusty, at[o][0], at[o][1], size, 0, 0));
      CHECK(most < 1e-6, "nothing else changes: %.7f", most);
      if(kind == TT_HEAL && k == 1)
      {
        tt_spot half = one;
        half.opacity = 50;
        set_retouch(&half, 1, true);
        tt_frame *less = shot();
        const double left = around(less, good, at[k][0], at[k][1], size * 0.5f, 0, 0) / around(dusty, good, at[k][0], at[k][1], size * 0.5f, 0, 0);
        CHECK(left > 0.35 && left < 0.65, "half of it with 50 %% opacity: %.2f", left);
        tt_frame_release(less);
        set_retouch(&one, 1, false);
        less = shot();
        CHECK(difference(less, dusty, NULL) == 0, "switched off");
        tt_frame_release(less);
      }
      tt_frame_release(with);
    }

  const float line[] = { 845, 98.5, 900, 115, 960, 133, 1010, 148, 1055, 161.5 };
  float scratch[10];
  for(int k = 0; k < 10; k++) scratch[k] = line[k] / WIDE;
  tt_spot all[4] = { spot(TT_HEAL, scratch, 5, 9.0f / WIDE, 0, 40.0f / WIDE) };
  set_retouch(all, 1, true);
  tt_frame *with = shot();
  double before = 0, after = 0;
  for(int x = 860; x < 1040; x += 10)
  {
    const float y = (0.3f * (x - 850) + 100) / WIDE;
    before += around(dusty, good, (float)x / WIDE, y, 4.0f / WIDE, 0, 0) / 18;
    after += around(with, good, (float)x / WIDE, y, 4.0f / WIDE, 0, 0) / 18;
  }
  CHECK(after < 0.15 * before, "a stroke along a scratch: %.4f from the clean picture, before %.4f", after, before);
  tt_frame_release(with);

  // all of it with sources that are suggested, one after the other
  const float scale = dusty->width;
  float avoid[12];
  for(int k = 0; k < 4; k++)
  {
    if(k) all[k] = spot(TT_HEAL, at[k - 1], 1, 1.7f * DUST[k - 1][2] / WIDE, 0, 0);
    const float *points = all[k].points;
    float place[10], move[2] = { 0 };
    for(int i = 0; i < 2 * all[k].count; i++) place[i] = points[i] * scale;
    tt_frame *now = shot();
    const double t = now_ms();
    const bool found = tt_suggest_source(now, all[k].size * scale, place, all[k].count, avoid, k, move);
    const double took = now_ms() - t;
    tt_frame_release(now);
    for(int c = 0; c < 2; c++) all[k].source[c] = points[c] + move[c] / scale;
    avoid[3 * k] = place[0];
    avoid[3 * k + 1] = place[1];
    avoid[3 * k + 2] = all[k].size * scale;
    CHECK(found && took < 60, "a place for spot %d: %.0f, %.0f pixels away, found in %.1f ms", k, move[0], move[1], took);
    set_retouch(all, k + 1, true);
  }
  with = shot();
  double mean, was;
  difference(dusty, good, &was);
  difference(with, good, &mean);
  CHECK(mean < 0.12 * was, "healed from suggested places: %.6f from the clean picture, before %.6f", mean, was);
  const float whole[2] = { 0.5f * dusty->width, 0.5f * dusty->height };
  float move[2];
  CHECK(!tt_suggest_source(dusty, 0.45f * dusty->height, whole, 1, NULL, 0, move), "no place for a spot as large as the picture");

  // with an area, and kept
  tt_area a = area(3);
  a.adjust.values[TT_EXPOSURE] = -1;
  a.mask_count = 1;
  a.masks[0] = radial(at[1][0], at[1][1], 0.1, 0.1, 0);
  set_areas(&a, 1);
  tt_frame *both = shot();
  char path[1100];
  snprintf(path, sizeof(path), "%s/dusty.pfm", work);
  tt_close(e);
  tt_wait(e);
  CHECK(edited == 1, "the photo counts as edited");
  open_photo(path);
  tt_frame *again = shot();
  CHECK(retouch_then.count == 4 && retouch_then.on && areas_count == 1, "opened again, there are %d spots and %d area", retouch_then.count, areas_count);
  CHECK(difference(both, again, NULL) < 1e-6, "and the picture is the same");
  set_areas(NULL, 0);
  tt_frame *only = shot();
  CHECK(difference(only, with, NULL) < 1e-6, "without the area, only the spots");
  set_retouch(NULL, 0, true);
  tt_frame *none = shot();
  CHECK(difference(none, dusty, NULL) == 0, "and without them, as before");
  tt_adjust start = photo.start;
  set(&start);
  tt_close(e);
  tt_wait(e);
  CHECK(edited == 0, "the photo does not count as edited any more");
  tt_frame *frames[] = { good, dusty, with, both, again, only, none };
  for(int k = 0; k < 7; k++) tt_frame_release(frames[k]);
}

/* spots at random, in the middle of the photo */
static void random_spots(tt_spot *spots, float (*points)[8], const int count)
{
  for(int k = 0; k < count; k++)
  {
    const int length = k % 5 ? 1 : 4;
    points[k][0] = 0.15f + 0.7f * chance();
    points[k][1] = places.height * (0.15f + 0.7f * chance());
    for(int i = 2; i < 2 * length; i++) points[k][i] = points[k][i - 2] + 0.02f * (chance() - 0.3f);
    spots[k] = spot(1 + k % 2, points[k], length, 0.003f + 0.008f * chance(), 0.06f * (chance() - 0.5f), 0.03f + 0.03f * chance());
    spots[k].feather = 100 * chance();
    spots[k].opacity = 50 + 50 * chance();
  }
}

static void many_spots(const char *path)
{
  enum { MANY = 100 };
  tt_spot spots[MANY];
  float points[MANY][8];
  grid view[4], file[4], second[4], plain[4];
  double most, mean;
  if(!open_photo(path)) { failures++; return; }
  printf("%s: a hundred spots\n", path);
  tt_set_headroom(e, 1);
  tt_wait(e);
  srandom(7);
  random_spots(spots, points, MANY);
  tt_adjust values = photo.start;
  values.values[TT_EXPOSURE] = 0.3f;
  set(&values);
  tt_frame *without = shot();
  cells(plain);
  const int counts[] = { 1, 10, MANY };
  for(int k = 0; k < 3; k++)
  {
    tt_drag_began(e);
    double took[STEPS];
    for(int i = 0; i < STEPS; i++)
    {
      spots[0].source[0] += 0.0005f;
      const double t = now_ms();
      set_retouch(spots, counts[k], true);
      took[i] = now_ms() - t;
    }
    const double ended = now_ms();
    tt_drag_ended(e);
    tt_wait(e);
    const double sharp = now_ms() - ended, first = took[0];
    qsort(took, STEPS, sizeof(double), compare);
    printf("  moving where one of %3d spots comes from: first %4.0f  median %3.0f  worst %4.0f ms  sharp after %4.0f\n", counts[k],
           first, took[STEPS / 2], took[STEPS - 1], sharp);
  }
  tt_frame *with = shot();
  cells(view);
  difference(without, with, &mean);
  CHECK(mean > 1e-5, "they change something: mean %.6f", mean);
  close_photo();
  open_photo(path);
  const tt_spot *l = &spots[MANY - 1];
  CHECK(retouch_then.count == MANY && near(retouch_then.first[0], l->size) && near(retouch_then.first[1], l->source[0])
        && near(retouch_then.first[2], l->points[2 * l->count - 1]) && retouch_then.first[3] == l->kind, "they are there again");
  tt_frame *again = shot();
  most = difference(with, again, &mean);
  CHECK(most < 0.02 && mean < 1e-5, "opened again, it is the same picture: at most %.5f, mean %.6f", most, mean);
  const int32_t id = photo.id;
  exported(file);
  mean = cells_differ(view, file, &most);
  const double usual = cells_differ(plain, view, &most);
  CHECK(mean < 0.004, "the export looks the same: mean %.4f, and the spots are %.4f", mean, usual);
  queued(path, id, second);
  mean = cells_differ(file, second, &most);
  // that one has 16 bits, which cut off a raw photo's noise above white and below black
  CHECK(mean < 0.001 && most < 0.02, "and so does one from the queue: mean %.5f, at most %.4f", mean, most);
  tt_frame_release(without);
  tt_frame_release(with);
  tt_frame_release(again);
}

/* ---------------------------------------------------------------- objects */

static struct { int came; char name[TT_NAME], problem[200]; int count; float first; } object;

static void on_object(void *c, const tt_object *o)
{
  object.came++;
  snprintf(object.name, sizeof(object.name), "%s", o->name ? o->name : "");
  snprintf(object.problem, sizeof(object.problem), "%s", o->problem ? o->problem : "");
  object.count = o->count;
  object.first = o->count ? o->clicks[0] : -1;
}

/* two balls and a box on a table, pixels in a picture of WIDE x HIGH */
static const float BALL[2][3] = { { 330, 420, 130 }, { 850, 300, 90 } }, BOX[4] = { 700, 520, 980, 680 };

static bool on_ball(const int k, const float x, const float y)
{
  return hypotf(x - BALL[k][0], y - BALL[k][1]) < BALL[k][2];
}

static bool on_box(const float x, const float y)
{
  return x > BOX[0] && x < BOX[2] && y > BOX[1] && y < BOX[3];
}

static void things_color(const int x, const int y, float rgb[3])
{
  static const float colors[4][3] = { { 0.5f, 0.05f, 0.04f }, { 0.05f, 0.15f, 0.5f }, { 0.5f, 0.35f, 0.05f }, { 0.25f, 0.25f, 0.24f } };
  const int what = on_ball(0, x, y) ? 0 : on_ball(1, x, y) ? 1 : on_box(x, y) ? 2 : 3;
  float light = 0.8f + 0.4f * y / HIGH;
  if(what < 2)
  {
    // lit from the top left
    const float dx = (x - BALL[what][0]) / BALL[what][2], dy = (y - BALL[what][1]) / BALL[what][2];
    light = 0.25f + 0.9f * fmaxf(0.0f, (sqrtf(fmaxf(1.0f - dx * dx - dy * dy, 0.0f)) - 0.6f * dx - 0.6f * dy) / 1.31f);
  }
  const float noise = 1.0f + 0.03f * sinf(12.9898f * x + 78.233f * y);
  for(int c = 0; c < 3; c++) rgb[c] = colors[what][c] * light * noise;
}

static const char *ask(const float *clicks, const int count)
{
  object.came = 0;
  tt_find_object(e, clicks, 3 * count);
  tt_wait(e);
  return object.name;
}

/* How well the mask of an area fits: what both select, as a part of what one of them does. */
static double fits(const tt_area *a, const bool balls[2], const bool box)
{
  mask_now.came = 0;
  set_areas(a, 1);
  tt_show_mask(e, a->id);
  tt_wait(e);
  tt_show_mask(e, -1);
  if(!mask_now.came) return -1;
  size_t both = 0, any = 0;
  for(int y = 0; y < mask_now.height; y++)
    for(int x = 0; x < mask_now.width; x++)
    {
      const float at_x = (x + 0.5f) * WIDE / mask_now.width - 0.5f, at_y = (y + 0.5f) * HIGH / mask_now.height - 0.5f;
      const bool is = (balls[0] && on_ball(0, at_x, at_y)) || (balls[1] && on_ball(1, at_x, at_y)) || (box && on_box(at_x, at_y));
      const bool selected = mask_now.pixels[(size_t)y * mask_now.width + x] > 127;
      both += is && selected;
      any += is || selected;
    }
  return any ? (double)both / any : 0;
}

static tt_mask thing(const char *name)
{
  tt_mask m = { .kind = TT_OBJECT };
  snprintf(m.object, sizeof(m.object), "%s", name);
  return m;
}

static void objects(void)
{
  static const bool NONE[2] = { 0, 0 }, FIRST[2] = { 1, 0 }, BOTH[2] = { 1, 1 };
  grid view[4], file[4], second[4];
  double most, mean;
  char path[1100];
  snprintf(path, sizeof(path), "%s/things.pfm", work);
  if(access(path, F_OK)) write_pfm(path, WIDE, HIGH, things_color);
  if(!open_photo(path)) { printf("%s cannot be opened\n", path); failures++; return; }
  printf("objects, %d areas are there already\n", areas_count);
  if(areas_count)
  {
    const double fit = fits(&areas_then[0], BOTH, false);
    CHECK(fit > 0.96, "the area from the last time fits: %.3f", fit);
  }
  set_areas(NULL, 0);
  set(&photo.start);
  tt_frame *none = shot();
  if(!tt_can_find_objects(e)) { printf("  there is no model to find objects with, see object-data.sh\n"); return; }

  const double start = now_ms();
  ask(NULL, 0);
  printf("  looking at the photo: %.0f ms\n", now_ms() - start);
  CHECK(object.came == 1 && !object.name[0] && !object.problem[0] && !object.count, "it has looked at the photo: %d answers, %s", object.came, object.problem);

  const float first[] = { BALL[0][0] / WIDE, BALL[0][1] / WIDE, TT_CLICK_IN }, blue[] = { BALL[1][0] / WIDE, BALL[1][1] / WIDE, TT_CLICK_IN };
  const float both[] = { first[0], first[1], first[2], blue[0], blue[1], blue[2] };
  const float around[] = { (BOX[2] + 20) / WIDE, (BOX[1] - 20) / WIDE, TT_CLICK_CORNER, (BOX[0] - 20) / WIDE, (BOX[3] + 20) / WIDE, TT_CLICK_CORNER };
  char red[TT_NAME], other[TT_NAME];
  tt_area a = area(3);
  a.mask_count = 1;
  const double before = now_ms();
  a.masks[0] = thing(ask(first, 1));
  printf("  one click: %.0f ms\n", now_ms() - before);
  snprintf(red, sizeof(red), "%s", object.name);
  double fit = fits(&a, FIRST, false);
  CHECK(red[0] && object.count == 3 && object.first == first[0] && fit > 0.97, "a click on the red ball selects it: %.3f %s", fit, object.problem);
  CHECK(!strcmp(ask(first, 1), red), "the same click finds the same");

  a.masks[0] = thing(ask(both, 2));
  fit = fits(&a, BOTH, false);
  CHECK(fit > 0.97, "clicks on both balls select both: %.3f", fit);
  a.masks[0] = thing(ask(around, 2));
  fit = fits(&a, NONE, true);
  CHECK(fit > 0.97, "corners around the box select it: %.3f", fit);

  // only the last one counts
  object.came = 0;
  tt_find_object(e, first, 3);
  tt_find_object(e, both, 6);
  tt_find_object(e, blue, 3);
  tt_wait(e);
  CHECK(object.came >= 1 && object.came <= 3 && object.first == blue[0] && object.name[0], "the last answer is for the last question");
  snprintf(other, sizeof(other), "%s", object.name);

  a.mask_count = 2;
  a.masks[0] = thing(red);
  a.masks[0].numbers = first;
  a.masks[0].count = 3;
  a.masks[1] = thing(other);
  fit = fits(&a, BOTH, false);
  CHECK(fit > 0.97, "two objects in one area: %.3f", fit);
  a.masks[1].use = TT_INTERSECT;
  fit = fits(&a, NONE, false);
  CHECK(fit == 0, "what is in both of them is nothing: %.3f", fit);
  a.masks[1].use = TT_ADD;
  a.adjust.values[TT_EXPOSURE] = -1;
  set_areas(&a, 1);
  tt_frame *with = shot();
  cells(view);
  difference(none, with, &mean);
  close_photo();
  open_photo(path);
  CHECK(areas_count == 1 && equal_areas(&a, &areas_then[0]), "the area is there again");
  tt_frame *again = shot();
  most = difference(with, again, NULL);
  CHECK(mean > 0.001 && most < 0.004, "opened again, it is the same picture: at most %.5f, the area does %.4f", most, mean);
  const int32_t id = photo.id;
  exported(file);
  mean = cells_differ(view, file, &most);
  CHECK(mean < 0.004, "the export looks the same: mean %.4f", mean);
  queued(path, id, second);
  mean = cells_differ(file, second, &most);
  CHECK(mean < 0.001 && most < 0.02, "and so does one from the queue: mean %.5f, at most %.4f", mean, most);

  open_photo(path);
  tt_area lost = area(3);
  lost.mask_count = 1;
  lost.masks[0] = thing("0123456789abcdef");
  lost.adjust.values[TT_EXPOSURE] = -1;
  set_areas(&lost, 1);
  tt_frame *nothing = shot();
  CHECK(difference(none, nothing, NULL) == 0, "an object that is not there selects nothing");
  set_areas(&a, 1); // for the next run
  close_photo();
  tt_frame *const frames[] = { none, with, again, nothing };
  for(int k = 0; k < 4; k++) tt_frame_release(frames[k]);
}

/* Between two changes most of the work is kept. After a few steps of a drag the picture still has to be the one that the photo
 * has when it is opened again, whatever was changed: nothing may be left of what was there before. */
static void steps(const char *path)
{
  static const tt_control ANY[] = { TT_EXPOSURE, TT_HIGHLIGHTS, TT_SHADOWS, TT_WHITES, TT_BLACKS, TT_CONTRAST, TT_TINT, TT_SATURATION,
                                    TT_VIBRANCE, TT_CLARITY, TT_TEXTURE };
  if(!open_photo(path)) { failures++; return; }
  printf("%s: what is kept between two steps\n", path);
  tt_area a[3] = { area(1), area(2), area(3) };
  a[0].masks[0] = linear(0.5, 0.05, 0.5, 0.6);
  a[1].masks[0] = (tt_mask){ .kind = TT_BRIGHTNESS_RANGE, .values = { 0.35, 0.7 } };
  a[2].masks[0] = radial(0.4, 0.5, 0.3, 0.2, 20);
  a[2].masks[1] = (tt_mask){ .kind = TT_BRIGHTNESS_RANGE, .use = TT_INTERSECT, .values = { 0.1, 0.6 } };
  for(int k = 0; k < 3; k++)
  {
    a[k].mask_count = 1 + k / 2;
    a[k].feather = 30;
    a[k].adjust.values[TT_EXPOSURE] = 0.4 * (k - 1);
    a[k].adjust.values[TT_WHITE_CHOSEN] = 1;
  }
  tt_adjust whole = photo.start;
  set(&whole);
  set_areas(a, 3);
  srand(5);
  for(int k = 0; k < 36; k++)
  {
    tt_set_view(e, &(tt_view){ 1200, 800, k / 6 % 2, 0.5, 0.5 });
    const int id = rand() % 4; // 0 is the whole photo
    const tt_control c = ANY[rand() % (sizeof(ANY) / sizeof(ANY[0]))];
    const bool moves = id && rand() % 5 == 0;
    if(id) tt_focus_area(e, id, moves ? -1 : (int)c); else tt_focus_control(e, c);
    tt_wait(e);
    tt_drag_began(e);
    for(int step = 0; step < 4; step++)
    {
      const float value = c == TT_EXPOSURE ? chance() * 2 - 1 : 120 * chance() - 60;
      if(moves) a[id - 1].masks[0].values[1] = 0.05f + 0.4f * chance();
      else if(id) a[id - 1].adjust.values[c] = value;
      else whole.values[c] = value;
      if(id) tt_set_areas(e, photo.id, a, 3); else tt_set_adjust(e, photo.id, &whole);
      if(rand() % 2) tt_wait(e);
    }
    tt_drag_ended(e);
    tt_wait(e);
    tt_frame *kept = shot();
    tt_close(e);
    tt_wait(e);
    if(!open_photo(path)) { failures++; tt_frame_release(kept); return; }
    double mean;
    const double most = difference(kept, last, &mean);
    CHECK(kept != last && most < 1e-4, "%s of %s%d: at most %.5f from the photo opened again, mean %.6f", moves ? "the mask" : tt_control_name(c, NULL, NULL),
          id ? "area " : "the photo ", id, most, mean);
    tt_frame_release(kept);
  }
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
  const tt_callbacks callbacks = { .started = on_started, .opened = on_opened_areas, .frame = on_frame, .adjusted = on_adjusted,
                                   .saved = on_saved, .thumbnail = on_thumbnail, .places = on_places, .mask = on_mask,
                                   .color = on_color, .curve = on_curve, .object = on_object,
                                   .pasting = on_pasting };
  e = tt_start(&settings, &callbacks, NULL);
  if(!e) return 2;
  tt_set_headroom(e, 1000);
  tt_set_view(e, &(tt_view){ 1600, 1000, 0, 0.5, 0.5 });
  tt_wait(e);
  for(int k = 4; k < argc; k++)
  {
    if(!strcmp(argv[k], "-v")) verbose = true;
    else if(!strcmp(argv[k], "masks")) masks();
    else if(!strcmp(argv[k], "follow") && k + 1 < argc) follow(argv[++k]);
    else if(!strcmp(argv[k], "ranges")) ranges();
    else if(!strcmp(argv[k], "same") && k + 1 < argc) same(argv[++k]);
    else if(!strcmp(argv[k], "stored") && k + 2 < argc) { stored_areas(argv[k + 2], atoi(argv[k + 1])); k += 2; }
    else if(!strcmp(argv[k], "places") && k + 1 < argc) where(argv[++k]);
    else if(!strcmp(argv[k], "framed") && k + 1 < argc) framed(argv[++k]);
    else if(!strcmp(argv[k], "alone") && k + 1 < argc) alone(argv[++k]);
    else if(!strcmp(argv[k], "paste") && k + 2 < argc) { paste(&argv[k + 1]); k += 2; }
    else if(!strcmp(argv[k], "retouch")) retouch();
    else if(!strcmp(argv[k], "spots") && k + 1 < argc) many_spots(argv[++k]);
    else if(!strcmp(argv[k], "objects")) objects();
    else if(!strcmp(argv[k], "steps") && k + 1 < argc) steps(argv[++k]);
    else if(!strcmp(argv[k], "speed") && k + 1 < argc)
    {
      tt_set_headroom(e, 1);
      tt_set_view(e, &(tt_view){ 2400, 1600, 0, 0.5, 0.5 });
      speed(argv[++k]);
    }
    else { printf("unknown suite %s\n", argv[k]); failures++; }
  }
  tt_frame_release(last);
  tt_stop(e);
  printf("%d checks, %d wrong\n", checks, failures);
  return failures > 0;
}

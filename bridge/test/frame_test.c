/*
    Test program for Frame and for the look of many photos. Uses only the bridge's public header.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/
/* frame_test ENGINE_DIR DATA_DIR WORK_DIR [-v] suite...
 *
 *   numbers       only the numbers: crops, handles, shapes, turning and level lines, many at random
 *   sizes PHOTO   whether the engine's pictures have the size that the numbers say, and show that part
 *   drag PHOTO    straightening and perspective in drags: how long each step takes, that the pictures
 *                 show the right part, and that nothing is left of them after it
 *   lens PHOTO... what is known about each photo's lens, and if correcting it changes anything
 *   choose PHOTO... all lenses that can be chosen for a photo, and what some of them do; one that the
 *                 engine finds by itself has to do the same if it is chosen
 *   upright PHOTO...  what Auto finds, and that it finds the same when the photo is tilted, and nothing
 *                 more to do in a photo that it has straightened.  LOOK=FOLDER: with pictures there,
 *                 ONCE=1: only the first of these
 *   thin PHOTO    crops as long and thin as they can be, in small windows and drags: they come to an end
 *   paste PHOTO...  the look of the first one for the others, back, again, stopped, and reset
 */

#include "helpers.h"

#include <signal.h>

static double any(const double low, const double high)
{
  return low + (high - low) * drand48();
}

static tt_adjust anything(const tt_adjust *start, const bool perspective)
{
  tt_adjust a = *start;
  float *v = a.values;
  v[TT_FRAME] = 1;
  if(drand48() < 0.7) v[TT_STRAIGHTEN] = drand48() < 0.2 ? any(-45, 45) : any(-8, 8);
  if(perspective && drand48() < 0.5) v[TT_VERTICAL] = any(-60, 60);
  if(perspective && drand48() < 0.5) v[TT_HORIZONTAL] = any(-60, 60);
  for(int k = lrand48() % 4; k > 0; k--) tt_turn(&a, lrand48() % 4);
  v[TT_CROP_SHAPE] = lrand48() % 4;
  static const float shapes[][2] = { { 1, 1 }, { 4, 5 }, { 5, 4 }, { 3, 2 }, { 2, 3 }, { 16, 9 }, { 9, 16 }, { 2.35, 1 }, { 21, 9 } };
  const int s = lrand48() % 9;
  v[TT_SHAPE_WIDTH] = shapes[s][0];
  v[TT_SHAPE_HEIGHT] = shapes[s][1];
  v[TT_CROP_ASPECT] = exp(any(-1.5, 1.5));
  v[TT_CROP_SIZE] = drand48() < 0.3 ? 1 : any(0.1, 1.2);
  v[TT_CROP_X] = any(0, 1);
  v[TT_CROP_Y] = any(0, 1);
  return a;
}

/* how far the crop's corners are out of the photo, in pixels */
static double outside(const tt_outline *o)
{
  double most = -INFINITY, area = 0;
  for(int k = 0; k < 4; k++)
  {
    const float *p = o->corners[k], *q = o->corners[(k + 1) % 4];
    area += (double)p[0] * q[1] - (double)q[0] * p[1];
  }
  const double way = area > 0 ? 1 : -1;
  for(int k = 0; k < 4; k++)
  {
    const float *p = o->corners[k], *q = o->corners[(k + 1) % 4];
    const double x = q[0] - p[0], y = q[1] - p[1], length = hypot(x, y);
    for(int c = 0; c < 4; c++)
    {
      const double at_x = o->left + (c & 1 ? o->width : 0), at_y = o->top + (c & 2 ? o->height : 0);
      most = fmax(most, way * -(x * (at_y - p[1]) - y * (at_x - p[0])) / length);
    }
  }
  return most;
}

static tt_adjust nothing(void)
{
  tt_adjust a = { 0 };
  a.values[TT_FRAME] = 1;
  a.values[TT_SHAPE_WIDTH] = a.values[TT_SHAPE_HEIGHT] = a.values[TT_CROP_ASPECT] = a.values[TT_CROP_SIZE] = 1;
  a.values[TT_CROP_X] = a.values[TT_CROP_Y] = 0.5;
  return a;
}

static bool same_box(const tt_outline *a, const tt_outline *b, const int apart)
{
  return abs(a->left - b->left) <= apart && abs(a->top - b->top) <= apart && abs(a->width - b->width) <= apart
    && abs(a->height - b->height) <= apart;
}
#define BOX(o) (o).left, (o).top, (o).width, (o).height
#define BOX_IS "%d %d %d x %d"

static bool in_shape(const tt_outline *o, const float *v)
{
  return o->width * (int)v[TT_SHAPE_HEIGHT] == o->height * (int)v[TT_SHAPE_WIDTH];
}

static void numbers(void)
{
  static const int turns[] = { 0, 3, 5, 6, 1, 2, 4, 7 };
  const tt_adjust start = nothing();
  double worst = -INFINITY;
  int moved = 0, grown = 0;
  for(int k = 0; k < 20000; k++)
  {
    const tt_sheet sheet = { any(600, 9000), any(600, 7000), turns[lrand48() % 8] };
    tt_adjust a = anything(&start, true);
    float *v = a.values;
    tt_outline o, p;
    tt_outline_of(&sheet, &a, &o);
    const bool upright = v[TT_STRAIGHTEN] == 0 && v[TT_VERTICAL] == 0 && v[TT_HORIZONTAL] == 0;
    const double out = outside(&o);
    worst = fmax(worst, out);
    if(out > 0.76) CHECK(false, "%d: " BOX_IS " is %.2f outside of the photo", k, BOX(o), out);
    if(o.left < 0 || o.top < 0 || o.left + o.width > o.whole_width || o.top + o.height > o.whole_height || o.width < 1 || o.height < 1)
      CHECK(false, "%d: " BOX_IS " of %d x %d", k, BOX(o), o.whole_width, o.whole_height);
    if(v[TT_CROP_SHAPE] == TT_SHAPE_FIXED && v[TT_SHAPE_WIDTH] == roundf(v[TT_SHAPE_WIDTH]) && o.width > 32)
    {
      // darktable leaves out the last pixel of the photo, unless the crop begins at the first
      tt_outline whole = o;
      if(o.left > 0 && o.left + o.width == o.whole_width - 1) whole.width++;
      if(o.top > 0 && o.top + o.height == o.whole_height - 1) whole.height++;
      tt_outline wide = o, high = o;
      wide.width = whole.width;
      high.height = whole.height;
      if(!in_shape(&o, v) && !in_shape(&wide, v) && !in_shape(&high, v) && !in_shape(&whole, v))
        CHECK(false, "%d: %d x %d is not %g:%g", k, o.width, o.height, v[TT_SHAPE_WIDTH], v[TT_SHAPE_HEIGHT]);
    }

    // the handles: only what is dragged moves, and it stays inside
    static const int handles[] = { 0, TT_LEFT, TT_RIGHT, TT_TOP, TT_BOTTOM, TT_LEFT | TT_TOP, TT_RIGHT | TT_TOP, TT_LEFT | TT_BOTTOM, TT_RIGHT | TT_BOTTOM };
    const int handle = handles[lrand48() % 9];
    tt_adjust b;
    tt_drag_crop(&sheet, &a, handle, 0, 0, &b);
    tt_outline_of(&sheet, &b, &p);
    if(!same_box(&o, &p, 1)) CHECK(false, "%d: handle %d not moved makes " BOX_IS " to " BOX_IS, k, handle, BOX(o), BOX(p));
    tt_drag_crop(&sheet, &a, handle, any(-1500, 1500), any(-1500, 1500), &b);
    tt_outline_of(&sheet, &b, &p);
    if(outside(&p) > 0.76) CHECK(false, "%d: dragged, it is %.2f outside", k, outside(&p));
    // one that the user has moved is always in shape
    if(v[TT_CROP_SHAPE] == TT_SHAPE_FIXED && v[TT_SHAPE_WIDTH] == roundf(v[TT_SHAPE_WIDTH]) && p.width > 32 && !in_shape(&p, v))
      CHECK(false, "%d: dragged, " BOX_IS " of %d x %d is not %g:%g", k, BOX(p), p.whole_width, p.whole_height, v[TT_SHAPE_WIDTH], v[TT_SHAPE_HEIGHT]);
    const bool free = v[TT_CROP_SHAPE] == TT_SHAPE_FREE;
    const int right = p.left + p.width - o.left - o.width, bottom = p.top + p.height - o.top - o.height;
    // the least size may have to push a side that was closer
    if(p.width > 40 && p.height > 40 && o.width > 40 && o.height > 40)
    {
      if(!handle && (abs(p.width - o.width) > 1 || abs(p.height - o.height) > 1)) moved++;
      if((handle & TT_LEFT && abs(right) > 1) || (handle & TT_RIGHT && abs(p.left - o.left) > 1)
         || (handle & TT_TOP && abs(bottom) > 1) || (handle & TT_BOTTOM && abs(p.top - o.top) > 1)
         || (free && handle && !(handle & (TT_LEFT | TT_RIGHT)) && (abs(p.left - o.left) > 1 || abs(right) > 1))
         || (free && handle && !(handle & (TT_TOP | TT_BOTTOM)) && (abs(p.top - o.top) > 1 || abs(bottom) > 1)))
      {
        if(++moved < 4) printf("  %d: handle %d, shape %g: " BOX_IS " to " BOX_IS "\n", k, handle, v[TT_CROP_SHAPE], BOX(o), BOX(p));
      }
    }

    // to free and nothing else changes
    b = a;
    tt_shape_crop(&sheet, &b, TT_SHAPE_FREE, 0, 0);
    tt_outline_of(&sheet, &b, &p);
    if(!same_box(&o, &p, 1)) CHECK(false, "%d: free makes " BOX_IS " to " BOX_IS, k, BOX(o), BOX(p));

    // all the way round, and there and back
    const tt_turning how = lrand48() % 4;
    b = a;
    tt_turn(&b, how);
    tt_outline_of(&sheet, &b, &p);
    tt_outline q = o;
    if(how == TT_TURN_LEFT) q = (tt_outline){ .left = o.top, .top = o.whole_width - o.left - o.width, .width = o.height, .height = o.width };
    if(how == TT_TURN_RIGHT) q = (tt_outline){ .left = o.whole_height - o.top - o.height, .top = o.left, .width = o.height, .height = o.width };
    if(how == TT_FLIP_ACROSS) q.left = o.whole_width - o.left - o.width;
    if(how == TT_FLIP_DOWN) q.top = o.whole_height - o.top - o.height;
    if(!same_box(&p, &q, 2)) CHECK(false, "%d: turning %d makes " BOX_IS " to " BOX_IS ", not " BOX_IS, k, how, BOX(o), BOX(p), BOX(q));
    for(int t = 1; t < (how < TT_FLIP_ACROSS ? 4 : 2); t++) tt_turn(&b, how);
    for(int c = TT_FRAME; c <= TT_CROP_Y; c++)
      if(fabsf(b.values[c] - v[c]) > 1e-5) CHECK(false, "%d: after a full turn %s is %g, not %g", k, tt_control_name(c, NULL, NULL), b.values[c], v[c]);

    // a level line, only if 45 degrees are enough
    const float from[2] = { any(0.2, 0.8) * o.whole_width, any(0.2, 0.8) * o.whole_height };
    const double angle = any(-15, 15) * M_PI / 180, length = any(100, 0.4 * o.whole_width);
    const bool vertical = drand48() < 0.5;
    const float to[2] = { from[0] + length * (vertical ? sin(angle) : cos(angle)), from[1] + length * (vertical ? cos(angle) : sin(angle)) };
    const float level = tt_level(&sheet, &a, from, to);
    if(upright && fabs(level - (vertical ? angle : -angle) * 180 / M_PI) > 0.02 && fabsf(level) < 45)
      CHECK(false, "%d: a line at %.2f degrees asks for %.2f", k, angle * 180 / M_PI, level);

    // straightened further and back
    b = a;
    b.values[TT_STRAIGHTEN] = any(-45, 45);
    tt_outline_of(&sheet, &b, &p);
    b.values[TT_STRAIGHTEN] = v[TT_STRAIGHTEN];
    tt_outline_of(&sheet, &b, &p);
    if(!same_box(&o, &p, 0)) CHECK(false, "%d: it does not come back", k);

    // nothing larger fits: a crop at full size can't be made larger by its corner
    if(v[TT_CROP_SIZE] >= 1 && upright && v[TT_CROP_SHAPE] != TT_SHAPE_FREE)
    {
      const double aspect = (double)o.width / o.height, widest = fmin(o.whole_width, o.whole_height * aspect);
      if(widest - o.width > 17) grown++;
    }
  }
  CHECK(moved <= 2, "%d drags moved what should stay", moved);
  CHECK(grown == 0, "%d crops could be larger", grown);
  printf("  at most %.2f pixels outside\n", worst);
}

/* how far the average pixel of a smaller picture is from the same place of a larger one, or from
 * one that is so many pixels beside it */
static double apart(const tt_frame *small, const tt_frame *large, const int across, const int down)
{
  double sum = 0;
  int n = 0;
  for(int y = 4; y < small->height - 4; y += 3)
    for(int x = 4; x < small->width - 4; x += 3, n++)
    {
      const int left = x * large->width / small->width, right = fmax(left + 1, (x + 1) * large->width / small->width);
      const int top = y * large->height / small->height, bottom = fmax(top + 1, (y + 1) * large->height / small->height);
      double v = 0;
      for(int j = top; j < bottom; j++)
        for(int i = left; i < right; i++)
          v += ((const __fp16 *)((const char *)large->pixels + j * large->bytes_per_row))[4 * i + 1] / (double)((right - left) * (bottom - top));
      sum += fabs(v - ((const __fp16 *)((const char *)small->pixels + (y + down) * small->bytes_per_row))[4 * (x + across) + 1]);
    }
  return sum / n;
}

static void drag(const char *path)
{
  static const struct { const char *name; int control; float from, step; bool crop, whole, much; float zoom; } ways[] = {
    { "from level", TT_STRAIGHTEN, 0, 0.13f, false, false, false, 0 },
    { "over level", TT_STRAIGHTEN, -1.3f, 0.1f, false, false, false, 0 },
    { "the whole one", TT_STRAIGHTEN, 0, 0.7f, false, true, false, 0 },
    { "a small crop", TT_STRAIGHTEN, 2, 0.2f, true, false, false, 0 },
    { "at 100 %", TT_STRAIGHTEN, 1, 0.05f, false, false, false, 1 },
    { "vertical", TT_VERTICAL, 0, 1.5f, false, false, false, 0 },
    { "horizontal, the whole one", TT_HORIZONTAL, -10, 1.5f, false, true, false, 0 },
    { "with much else", TT_STRAIGHTEN, 0, 0.13f, false, false, true, 0 },
    { "a crop with much else", TT_VERTICAL, 5, 1, true, true, true, 0 } };
  if(!open_photo(path)) { failures++; return; }
  const tt_adjust start = photo.start;
  for(int k = 0; k < (int)(sizeof(ways) / sizeof(ways[0])); k++)
  {
    tt_adjust a = start;
    a.values[TT_FRAME] = 1;
    a.values[ways[k].control] = ways[k].from;
    if(ways[k].crop)
    {
      a.values[TT_CROP_SIZE] = 0.3f;
      a.values[TT_CROP_X] = 0.4f;
    }
    if(ways[k].much)
    {
      a.values[TT_DEHAZE] = 30; a.values[TT_CLARITY] = 25; a.values[TT_NOISE] = 40; a.values[TT_SHARPNESS] = 40;
      a.values[TT_HIGHLIGHTS] = -30; a.values[TT_SHADOWS] = 20; a.values[TT_VIBRANCE] = 20; a.values[TT_GRAIN] = 20;
    }
    tt_set_view(e, &(tt_view){ 2400, 1600, ways[k].zoom, 0.5, 0.5 });
    tt_show_whole(e, ways[k].whole);
    set(&a);
    tt_focus_control(e, ways[k].control);
    tt_wait(e);
    tt_drag_began(e);
    double ms[24], most = 0, sum = 0, worst = 0;
    int slow = 0;
    enum { STEPS_OF_IT = 24 };
    for(int n = 0; n < STEPS_OF_IT; n++)
    {
      a.values[ways[k].control] = ways[k].from + (n + 1) * ways[k].step;
      const double t = now_ms();
      set(&a);
      ms[n] = now_ms() - t;
      most = fmax(most, ms[n]);
      sum += ms[n];
      slow += ms[n] > 60;
    }
    tt_frame *dragged = tt_frame_retain(last);
    tt_drag_ended(e);
    tt_wait(e);
    // haze is only looked for again when the whole photo does not show any more
    const bool whole = ways[k].whole && !ways[k].much;
    tt_frame *released = tt_frame_retain(last);
    CHECK(dragged->reduced && !released->reduced, "%s: a drag's picture is followed by an exact one", ways[k].name);
    CHECK(dragged->full_width == released->full_width && dragged->full_height == released->full_height, "%s: %d x %d in the drag, %d x %d after it", ways[k].name,
          dragged->full_width, dragged->full_height, released->full_width, released->full_height);
    // darktable's crop begins at a whole pixel of the smaller picture, up to one before the right place
    int best = 0;
    for(int beside = 0; beside < 49; beside++)
    {
      const double here = apart(dragged, released, beside % 7 - 3, beside / 7 - 3);
      if(beside == 0 || here < worst) { worst = here; best = beside; }
    }
    CHECK(abs(best % 7 - 3) <= 1 && abs(best / 7 - 3) <= 1, "%s: the drag's picture is %d, %d of its pixels beside the right place", ways[k].name, best % 7 - 3, best / 7 - 3);
    // from the library again, without anything in the cache
    if(!whole)
    {
      tt_show_whole(e, false);
      tt_wait(e);
      tt_frame_release(released);
      released = tt_frame_retain(last);
    }
    if(!open_photo(path)) { failures++; return; }
    CHECK(!memcmp(&photo.adjust, &a, sizeof(a)), "%s: it is stored as it was set", ways[k].name);
    tt_show_whole(e, whole);
    tt_wait(e);
    double mean;
    const double off = difference(released, last, &mean);
    // where the pieces lie that haze is looked for in depends on how fast they went
    CHECK(off <= (ways[k].much ? 0.001 : 0) && mean < 1e-5, "%s: the picture after the drag is up to %.5f from that of a photo just opened, %.7f on average", ways[k].name, off, mean);
    tt_frame_release(dragged);
    tt_frame_release(released);
    printf("  %-28s %5.1f ms on average, %5.1f at most, %d of %d over 60; %.4f away from the exact one\n", ways[k].name, sum / STEPS_OF_IT, most, slow, STEPS_OF_IT, worst);
    tt_show_whole(e, false);
  }
}

static void sizes(const char *path)
{
  if(!open_photo(path)) { failures++; return; }
  const tt_adjust start = photo.start;
  // the turns by name: each place of the picture before is where it should be after
  tt_set_view(e, &(tt_view){ 600, 600, 0, 0.5, 0.5 });
  tt_wait(e);
  tt_adjust turned = start;
  for(int k = 0; k < 9; k++)
  {
    const int how = k < 4 ? TT_TURN_RIGHT : k < 6 ? TT_FLIP_ACROSS : k == 6 ? TT_FLIP_DOWN : k == 7 ? TT_TURN_LEFT : TT_FLIP_ACROSS;
    tt_frame *was = tt_frame_retain(last);
    tt_turn(&turned, how);
    set(&turned);
    double apart = 0, wrong = 0;
    for(int n = 0; n < 400; n++)
    {
      const double x = any(0.1, 0.9), y = any(0.1, 0.9);
      const double to[4][2] = { [TT_TURN_LEFT] = { y, 1 - x }, [TT_TURN_RIGHT] = { 1 - y, x }, [TT_FLIP_ACROSS] = { 1 - x, y }, [TT_FLIP_DOWN] = { x, 1 - y } };
      float before[3], after[3], other[3];
      look(to[how][0], to[how][1], after);
      look(to[(how + 1) % 4][0], to[(how + 1) % 4][1], other);
      tt_frame *now = last;
      last = was;
      look(x, y, before);
      last = now;
      apart += fabsf(before[1] - after[1]);
      wrong += fabsf(before[1] - other[1]);
    }
    CHECK(apart < 0.35 * wrong, "turning %d: %.4f apart, and %.4f for another turn", how, apart / 400, wrong / 400);
    tt_frame_release(was);
  }
  for(int k = 0; k < 24; k++)
  {
    tt_adjust a = k ? anything(&start, k % 2) : start;
    if(k) a.values[TT_LENS] = k % 3 ? start.values[TT_LENS] : 0;
    tt_outline o;
    tt_outline_of(&photo.sheet, &a, &o);
    tt_set_view(e, &(tt_view){ 1200, 900, 0, 0.5, 0.5 });
    set(&a);
    CHECK(last->full_width == o.width && last->full_height == o.height, "%d: %d x %d instead of %d x %d (straighten %g, vertical %g, horizontal %g, turn %g)",
          k, last->full_width, last->full_height, o.width, o.height, a.values[TT_STRAIGHTEN], a.values[TT_VERTICAL], a.values[TT_HORIZONTAL], a.values[TT_TURN]);
    // the whole one, and the same part in both
    tt_set_view(e, &(tt_view){ 300, 300, 1, 0.5, 0.5 });
    tt_wait(e);
    tt_frame *part = tt_frame_retain(last);
    tt_set_view(e, &(tt_view){ 1200, 900, 0, 0.5, 0.5 });
    tt_show_whole(e, true);
    tt_wait(e);
    CHECK(last->uncropped, "%d: the whole one does not show", k);
    CHECK(last->full_width == o.whole_width && last->full_height == o.whole_height, "%d: the whole is %d x %d instead of %d x %d", k,
          last->full_width, last->full_height, o.whole_width, o.whole_height);
    // average brightness of the same part, seen from both
    const double scale = last->whole_width / last->full_width;
    double sum[2] = { 0, 0 }, n[2] = { 0, 0 };
    for(int y = 0; y < part->height; y++)
    {
      const __fp16 *p = (const __fp16 *)((const char *)part->pixels + y * part->bytes_per_row);
      for(int x = 0; x < part->width; x++, n[0]++) sum[0] += p[4 * x + 1];
    }
    const double x0 = (o.left + part->left) * scale, y0 = (o.top + part->top) * scale;
    for(int y = 0; y < last->height; y++)
      for(int x = 0; x < last->width; x++)
        if(x + 0.5 >= x0 && y + 0.5 >= y0 && x + 0.5 < x0 + part->width * scale && y + 0.5 < y0 + part->height * scale)
        {
          sum[1] += ((const __fp16 *)((const char *)last->pixels + y * last->bytes_per_row))[4 * x + 1];
          n[1]++;
        }
    CHECK(n[1] > 20 && fabs(sum[0] / n[0] - sum[1] / n[1]) < 0.02 + 0.05 * sum[0] / n[0], "%d: %.4f in the crop, %.4f in the whole (%g places)",
          k, sum[0] / n[0], sum[1] / n[1], n[1]);
    tt_frame_release(part);
    tt_show_whole(e, false);
    tt_wait(e);
    CHECK(!last->uncropped && last->full_width == o.width, "%d: the crop does not come back", k);
  }
}

static void lens(const char *path)
{
  static const char *states[] = { "not told", "unknown", "known", "in the file" };
  if(!open_photo(path)) { failures++; return; }
  tt_adjust a = photo.start;
  tt_set_view(e, &(tt_view){ 1200, 900, 0, 0.5, 0.5 });
  tt_wait(e);
  tt_frame *first = tt_frame_retain(last);
  a.values[TT_LENS] = !a.values[TT_LENS];
  set(&a);
  double mean = 0;
  difference(first, last, &mean);
  printf("  %-24s %-11s starts %-3s  the other way changes %.4f  “%s”, %s\n", strrchr(path, '/') + 1, states[photo.lens],
         photo.start.values[TT_LENS] ? "on" : "off", mean, photo.lens_name, photo.raw ? "raw" : "finished picture");
  CHECK((mean > 1e-5) == (photo.lens >= TT_LENS_KNOWN), "correcting it changes %g", mean);
  CHECK(photo.raw && photo.lens >= TT_LENS_KNOWN ? photo.start.values[TT_LENS] == 1 : photo.start.values[TT_LENS] == 0, "the start");
  tt_frame_release(first);
}

static struct { int count, adapters; char id[4000][TT_NAME]; float shortest[4000], longest[4000]; } lenses;

static void on_lens(void *c, const tt_lens *lens)
{
  if(lenses.count >= 4000) return;
  if(verbose) printf("    %s, %s, %g-%g\n", lens->maker, lens->model, lens->shortest, lens->longest);
  CHECK(*lens->maker && *lens->model, "“%s” has no name", lens->id);
  CHECK(lens->shortest > 0 && lens->longest >= lens->shortest, "“%s”: %g to %g mm", lens->id, lens->shortest, lens->longest);
  strcpy(lenses.id[lenses.count], lens->id);
  lenses.shortest[lenses.count] = lens->shortest;
  lenses.longest[lenses.count++] = lens->longest;
  lenses.adapters += lens->adapter;
}

static void choose(const char *path)
{
  if(!open_photo(path)) { failures++; return; }
  const char *name = strrchr(path, '/') + 1;
  const int32_t id = photo.id;
  const tt_lens_state state = photo.lens;
  const float focal = photo.focal_length;
  const tt_adjust start = photo.start;
  char own[TT_NAME];
  snprintf(own, sizeof(own), "%s", photo.lens_name);
  tt_set_view(e, &(tt_view){ 1200, 900, 0, 0.5, 0.5 });
  tt_wait(e);
  lenses.count = lenses.adapters = 0;
  double began = now_ms();
  tt_lenses(e, id, on_lens, NULL);
  printf("  %s: %d lenses in %.0f ms, %d with an adapter, %g mm, f/%g\n", name, lenses.count, now_ms() - began, lenses.adapters, focal, photo.aperture);

  tt_adjust a = start;
  a.values[TT_LENS] = 0;
  set(&a);
  tt_frame *off = tt_frame_retain(last);
  if(state == TT_LENS_KNOWN && start.values[TT_LENS] == 1)
  {
    set(&start);
    tt_frame *found = tt_frame_retain(last);
    int same = 0;
    for(int k = 0; k < lenses.count && !same; k++)
    {
      const char *model = strchr(lenses.id[k], '|') + 1;
      if(strcasecmp(model, own)) continue;
      same++;
      a = start;
      strcpy(a.lens, lenses.id[k]);
      set(&a);
      double mean = 0;
      const double most = difference(found, last, &mean);
      CHECK(most < 1e-4, "“%s” chosen is not what was found: %g", a.lens, most);
    }
    printf("    the one that was found: %s\n", same ? "compared" : "has another name in the list");
    tt_frame_release(found);
  }
  int does = 0, tried = 0;
  double slowest = 0;
  for(int n = 0; n < 12 && lenses.count; n++, tried++)
  {
    const int k = lrand48() % lenses.count;
    a = start;
    a.values[TT_LENS] = 1;
    if(focal <= 0 || focal < lenses.shortest[k] || focal > lenses.longest[k]) a.values[TT_LENS_FOCAL] = lenses.shortest[k];
    strcpy(a.lens, lenses.id[k]);
    began = now_ms();
    set(&a);
    slowest = fmax(slowest, now_ms() - began);
    double mean = 0;
    difference(off, last, &mean);
    does += mean > 1e-5;
    if(verbose || mean <= 1e-5) printf("    %s at %g mm changes %.4f\n", a.lens, a.values[TT_LENS_FOCAL] ?: focal, mean);
    // it is still there when the photo is opened again
    char *look = tt_copy_look(e, id);
    CHECK(strstr(look, "lens-name="), "“%s” does not name the lens", look);
    free(look);
    if(n) continue;
    tt_frame *before = tt_frame_retain(last);
    if(!open_photo(path)) { failures++; return; }
    tt_wait(e);
    CHECK(!strcmp(photo.adjust.lens, a.lens) && photo.adjust.values[TT_LENS_FOCAL] == a.values[TT_LENS_FOCAL], "opened again it is “%s”", photo.adjust.lens);
    CHECK(difference(before, last, &mean) < 1e-4, "opened again it looks different");
    tt_frame_release(before);
  }
  printf("    %d of %d change the photo, the slowest took %.0f ms\n", does, tried, slowest);
  CHECK(does == tried, "%d do nothing", tried - does);
  // one that is not there
  a = start;
  a.values[TT_LENS] = 1;
  strcpy(a.lens, "Nobody|Nothing 50mm");
  set(&a);
  double mean = 0;
  difference(off, last, &mean);
  CHECK(mean < 1e-5, "a lens that does not exist changes %g", mean);
  set(&start);
  tt_frame_release(off);
}

static struct { int calls; bool found; float x[3]; } lines;

static void on_upright(void *c, int32_t id, bool found, float straighten, float vertical, float horizontal)
{
  lines.calls++;
  lines.found = found;
  lines.x[0] = straighten;
  lines.x[1] = vertical;
  lines.x[2] = horizontal;
}

static void picture(const char *name)
{
  const char *folder = getenv("LOOK");
  if(!folder) return;
  char path[1200];
  snprintf(path, sizeof(path), "%s/%s.look", folder, name);
  FILE *f = fopen(path, "wb"); // its size, and then the pixels as they are
  if(!f) return;
  fwrite(&(int32_t[]){ last->width, last->height }, sizeof(int32_t), 2, f);
  for(int y = 0; y < last->height; y++) fwrite((const char *)last->pixels + y * last->bytes_per_row, 8, last->width, f);
  fclose(f);
}

static void upright(const char *path, const int number)
{
  if(!open_photo(path)) { failures++; return; }
  char name[100];
  tt_adjust a = photo.start;
  set(&a);
  snprintf(name, sizeof(name), "%d-before", number);
  picture(name);
  const double began = now_ms();
  lines.calls = 0;
  tt_find_upright(e);
  tt_wait(e);
  CHECK(lines.calls == 1, "%d answers", lines.calls);
  printf("  photo %d: %s in %.0f ms: %.2f, %.0f, %.0f\n", number, lines.found ? "found" : "nothing", now_ms() - began, lines.x[0], lines.x[1], lines.x[2]);
  if(!lines.found || getenv("ONCE")) return;
  const float first[3] = { lines.x[0], lines.x[1], lines.x[2] };
  for(int k = 0; k < 3; k++) a.values[TT_STRAIGHTEN + k] = first[k];
  set(&a);
  snprintf(name, sizeof(name), "%d-after", number);
  picture(name);
  // what is set already is of no matter
  tt_find_upright(e);
  tt_wait(e);
  CHECK(lines.found && !memcmp(first, lines.x, sizeof(first)), "a second time it finds %.2f, %.0f, %.0f", lines.x[0], lines.x[1], lines.x[2]);
  // the straightened photo as a file, and one that leans in another way
  static const float more[][3] = { { 0, 0, 0 }, { 4, 0, 0 }, { -3, 25, 0 }, { 2, -30, 0 } };
  for(int k = 0; k < 4; k++)
  {
    char file[1200];
    snprintf(file, sizeof(file), "%s/upright-%d-%d.tif", work, number, k);
    if(!open_photo(path)) return;
    tt_adjust b = a;
    for(int c = 0; c < 3; c++) b.values[TT_STRAIGHTEN + c] += more[k][c];
    set(&b);
    tt_export(e, file);
    tt_wait(e);
    if(!open_photo(file)) { failures++; return; }
    tt_find_upright(e);
    tt_wait(e);
    tt_close(e);
    tt_wait(e);
    remove(file);
    printf("    made to lean by %.0f, %.0f: %s %.2f, %.0f, %.0f\n", more[k][0], more[k][1], lines.found ? "found" : "nothing", lines.x[0], lines.x[1], lines.x[2]);
    // a horizon alone can't tell how walls would lean, and few lines may be too few for a photo that leans more
    const bool leans = first[1] || first[2];
    if(!leans && !lines.found) continue;
    CHECK(lines.found && fabsf(lines.x[0] + more[k][0]) < 0.6 && (!leans || fabsf(lines.x[1] + more[k][1]) < 9), "it should be %.0f, %.0f", -more[k][0], -more[k][1]);
  }
}

/* ----------------------------------------------------------- many photos */

static struct { int step, calls, done, total, changed, failed, open; bool over; tt_adjust now; } news;
static int stop_after;

static void on_pasting(void *c, const tt_pasting *p)
{
  news.step = p->step;
  news.calls++;
  news.done = p->done;
  news.total = p->total;
  news.changed = p->photos_changed;
  news.failed = p->failed;
  news.over = p->finished;
  if(p->open) { news.open++; news.now = *p->open; }
  if(p->problem) printf("  photo %d: %s\n", p->photo, p->problem);
  if(stop_after && p->done == stop_after) { stop_after = 0; tt_stop_pasting(e); }
}

static int32_t ids[2000];

static bool as_before(char **before, const int count, const char *what)
{
  int other = 0;
  for(int k = 0; k < count; k++)
  {
    char *now = tt_copy_look(e, ids[k]);
    if(strcmp(now, before[k])) { if(!other++) printf("  %d: “%s” instead of “%s”\n", ids[k], now, before[k]); }
    free(now);
  }
  CHECK(!other, "%s: %d of %d are different", what, other, count);
  return !other;
}

/* a lens that was chosen goes to photos whose files don't tell theirs, and only to them */
static void pasted_lens(char **paths, const int count)
{
  const char *lens = "Nikon|Nikkor AI-S 50mm f/1.2";
  tt_adjust a = photo.start;
  a.values[TT_LENS] = 1;
  strcpy(a.lens, lens);
  set(&a);
  char *look = tt_copy_look(e, photo.id);
  const int step = tt_paste_look(e, ids, count, look, 1u << TT_PANEL_FRAME);
  tt_wait(e);
  int with = 0;
  for(int k = 0; k < count; k++)
  {
    if(!open_photo(paths[k])) continue;
    const bool known = photo.lens >= TT_LENS_KNOWN;
    with += !known;
    CHECK(!strcmp(photo.adjust.lens, known ? "" : lens), "%d (%s) has the lens “%s”", k, known ? "known" : "not known", photo.adjust.lens);
    CHECK(!known || photo.adjust.values[TT_LENS] == photo.start.values[TT_LENS] || !photo.raw, "%d is corrected as before", k);
  }
  printf("  a chosen lens went to %d of %d\n", with, count);
  // another frame from a photo whose lens is known leaves it there
  tt_paste_look(e, ids, count, "straighten=2", 1u << TT_PANEL_FRAME);
  tt_wait(e);
  for(int k = 0; k < count; k++)
    if(open_photo(paths[k]) && photo.lens < TT_LENS_KNOWN)
      CHECK(!strcmp(photo.adjust.lens, lens) && photo.adjust.values[TT_STRAIGHTEN] == 2, "%d keeps its lens: “%s”", k, photo.adjust.lens);
  tt_forget_looks(e, step);
  free(look);
}

static void paste(char **paths, const int count)
{
  const uint32_t all = (1u << TT_PANELS) - 1, usual = all & ~(1u << TT_PANEL_FRAME | 1u << TT_PANEL_WHITE_BALANCE);
  char *before[2000];
  for(int k = 0; k < count; k++)
  {
    if(!open_photo(paths[k])) { failures++; return; }
    ids[k] = photo.id;
    tt_adjust a = photo.start;
    a.values[TT_EXPOSURE] = k % 3 ? 0 : 0.1 * k;       // some have been changed already
    a.values[TT_CROP_SIZE] = k % 4 ? 1 : 0.8;
    a.values[TT_HDR] = k % 5 == 4;
    set(&a);
    before[k] = tt_copy_look(e, ids[k]);
  }
  // the first one's look
  open_photo(paths[0]);
  tt_adjust a = photo.adjust;
  a.values[TT_CONTRAST] += 0.3;
  a.values[TT_CLARITY] = 25;
  a.values[TT_VIBRANCE] = 40;
  a.values[TT_GRAIN] = 30;
  a.values[TT_STRAIGHTEN] = 3;
  a.values[TT_WHITE_CHOSEN] = 1;
  a.values[TT_TEMPERATURE] = 6100;
  a.points[0] = (tt_point){ TT_POINT_ON, 40, 60, 60, 20, -30, 10, 50 };
  set(&a);
  free(before[0]);
  before[0] = tt_copy_look(e, ids[0]);
  char *look = strdup(before[0]);
  printf("  the look: %s\n", look);
  const uint32_t has = tt_look_panels(look);
  CHECK(has == (1u << TT_PANEL_FRAME | 1u << TT_PANEL_WHITE_BALANCE | 1u << TT_PANEL_LIGHT | 1u << TT_PANEL_PRESENCE
                | 1u << TT_PANEL_COLOR | 1u << TT_PANEL_POINT_COLOR | 1u << TT_PANEL_FINISH), "its panels are %x", has);

  open_photo(paths[count - 1]); // one of the others is open
  const double began = now_ms();
  int step = tt_paste_look(e, ids, count, look, usual);
  tt_wait(e);
  printf("  %d photos in %.1f s\n", count, (now_ms() - began) / 1000);
  CHECK(news.step == step && news.over && news.done == count && !news.failed, "%d of %d, %d failed", news.done, count, news.failed);
  CHECK(news.open == 1 && news.now.values[TT_CLARITY] == 25, "the open one was told %d times", news.open);
  char *after[2000];
  for(int k = 0; k < count; k++) after[k] = tt_copy_look(e, ids[k]);
  for(int k = 1; k < count; k++)
  {
    if(!open_photo(paths[k])) continue;
    const float *v = photo.adjust.values, *s = photo.start.values;
    CHECK(v[TT_CLARITY] == 25 && v[TT_VIBRANCE] == 40 && v[TT_GRAIN] == 30 && photo.adjust.points[0].hue == 40, "%d has the look", k);
    CHECK(v[TT_STRAIGHTEN] == 0 && fabs(v[TT_CROP_SIZE] - (k % 4 ? 1 : 0.8)) < 1e-6 && v[TT_WHITE_CHOSEN] == s[TT_WHITE_CHOSEN],
          "%d keeps its frame and white balance", k);
    CHECK(v[TT_HDR] == (k % 5 == 4), "%d keeps its view", k);
    CHECK(fabsf(v[TT_EXPOSURE] - a.values[TT_EXPOSURE]) < 1e-6, "%d has the exposure too", k);
  }
  const double back = now_ms();
  tt_restore_looks(e, step, false);
  tt_wait(e);
  printf("  back in %.0f ms\n", now_ms() - back);
  as_before(before, count, "undone");
  tt_restore_looks(e, step, true);
  tt_wait(e);
  as_before(after, count, "done again");
  // and it is what the photo really has, not only the text
  if(open_photo(paths[1])) CHECK(photo.adjust.values[TT_CLARITY] == 25, "the photo has it");
  tt_restore_looks(e, step, false);
  tt_wait(e);
  as_before(before, count, "undone once more");
  if(count > 3)
  {
    stop_after = 2;
    step = tt_paste_look(e, ids, count, look, all);
    tt_wait(e);
    CHECK(news.over && news.done == 2, "stopped after %d", news.done);
    tt_restore_looks(e, step, false);
    tt_wait(e);
    as_before(before, count, "a stopped one undone");
  }
  // the numbers of the first version for these four are read as what looks the same now
  const char *first = "highlights=-60 shadows=40 whites=50 blacks=-50";
  CHECK(tt_look_panels(first) == 1u << TT_PANEL_LIGHT, "the first version's names belong to Light");
  step = tt_paste_look(e, ids, count, first, 1u << TT_PANEL_LIGHT);
  tt_wait(e);
  if(open_photo(paths[0]))
  {
    const float *v = photo.adjust.values;
    CHECK(v[TT_HIGHLIGHTS] == -41 && v[TT_SHADOWS] == 29 && v[TT_WHITES] == 19 && v[TT_BLACKS] == -9, "%s became %+.0f %+.0f %+.0f %+.0f",
          first, v[TT_HIGHLIGHTS], v[TT_SHADOWS], v[TT_WHITES], v[TT_BLACKS]);
  }
  tt_restore_looks(e, step, false);
  tt_wait(e);
  as_before(before, count, "the first version's undone");
  // reset
  step = tt_paste_look(e, ids, count, "", all);
  tt_wait(e);
  for(int k = 0; k < count; k++)
  {
    char *now = tt_copy_look(e, ids[k]);
    CHECK(!*now || !strcmp(now, "hdr=1"), "%d reset is “%s”", k, now);
    free(now);
  }
  CHECK(edited == 0 || count == 1, "a reset one is not edited");
  tt_restore_looks(e, step, false);
  tt_wait(e);
  as_before(before, count, "reset undone");
  tt_forget_looks(e, step);
  pasted_lens(paths, count);
  for(int k = 0; k < count; k++) { free(before[k]); free(after[k]); }
  free(look);
}

/* --------------------------------------------- long, thin crops in small windows */

static void too_long(int signal)
{
  (void)signal;
  static const char text[] = "  WRONG  it does not come to an end\n";
  write(STDOUT_FILENO, text, sizeof(text) - 1);
  _exit(1);
}

static void thin(const char *path)
{
  if(!open_photo(path)) { failures++; return; }
  signal(SIGALRM, too_long);
  static const float shapes[][2] = { { 1000, 1 }, { 1, 1000 }, { 100, 3 }, { 30, 1 }, { 0.1, 1000 } };
  static const int views[][2] = { { 1600, 1000 }, { 320, 200 }, { 100, 60 }, { 40, 40 } };
  tt_adjust a = photo.start;
  a.values[TT_EXPOSURE] = 0.5f;
  a.values[TT_CONTRAST] = a.values[TT_TEXTURE] = a.values[TT_CLARITY] = a.values[TT_DEHAZE] = a.values[TT_NOISE] = 40;
  a.values[TT_SHARPNESS] = a.values[TT_GRAIN] = a.values[TT_VIGNETTE] = a.values[TT_HIGHLIGHTS] = a.values[TT_SHADOWS] = 40;
  tt_focus_control(e, TT_EXPOSURE);
  for(int k = 0; k < 10; k++)
  {
    tt_adjust b = a;
    tt_shape_crop(&photo.sheet, &b, k < 5 ? TT_SHAPE_FIXED : TT_SHAPE_FREE, shapes[k % 5][0], shapes[k % 5][1]);
    if(k >= 5) // the other way there: a free one, as small as its handle goes
    {
      const tt_adjust from = b;
      tt_drag_crop(&photo.sheet, &from, k % 2 ? TT_TOP : TT_LEFT, k % 2 ? 0 : 20000, k % 2 ? 20000 : 0, &b);
    }
    tt_outline o;
    tt_outline_of(&photo.sheet, &b, &o);
    const double times = fmax((double)o.width / o.height, (double)o.height / o.width);
    CHECK(times < TT_LONGEST_SHAPE + 1 && o.width >= 32 && o.height >= 32, "%d: " BOX_IS " is %.1f times as long as wide", k, BOX(o), times);
    for(size_t v = 0; v < sizeof(views) / sizeof(*views); v++)
    {
      alarm(30);
      tt_set_view(e, &(tt_view){ views[v][0], views[v][1], 0, 0.5, 0.5 });
      set(&b);
      tt_drag_began(e);
      for(int s = 0; s < 6; s++)
      {
        b.values[TT_EXPOSURE] = 0.1f * s;
        set(&b);
      }
      tt_drag_ended(e);
      tt_wait(e);
      CHECK(last->width > 0 && last->height > 0, "%d: no picture in %d x %d", k, views[v][0], views[v][1]);
    }
    alarm(0);
  }
}

int main(int count, char **words)
{
  if(count < 5) { printf("frame_test ENGINE_DIR DATA_DIR WORK_DIR [-v] suite..., see the source\n"); return 2; }
  setlinebuf(stdout);
  int k = 4;
  if(!strcmp(words[k], "-v")) { verbose = true; k++; }
  srand48(getenv("SEED") ? atoi(getenv("SEED")) : 1);
  const char *suite = words[k++];
  snprintf(work, sizeof(work), "%s", words[3]);
  if(!strcmp(suite, "numbers")) numbers();
  else
  {
    char config[1100], cache[1100], library[1100];
    snprintf(config, sizeof(config), "%s/config", words[2]);
    snprintf(cache, sizeof(cache), "%s/cache", words[2]);
    snprintf(library, sizeof(library), "%s/library.db", words[2]);
    const tt_config where = { .engine_dir = words[1], .config_dir = config, .cache_dir = cache, .library = library };
    const tt_callbacks callbacks = { .started = on_started, .opened = on_opened, .frame = on_frame, .adjusted = on_adjusted,
                                     .white = on_white, .upright = on_upright, .pasting = on_pasting };
    e = tt_start(&where, &callbacks, NULL);
    if(!e) { printf("no engine\n"); return 2; }
    tt_set_view(e, &(tt_view){ 1200, 900, 0, 0.5, 0.5 });
    tt_wait(e);
    int number = 0;
    if(!strcmp(suite, "paste")) paste(words + k, count - k);
    else for(; k < count; k++)
    {
      if(!strcmp(suite, "sizes")) { printf("%s\n", strrchr(words[k], '/') + 1); sizes(words[k]); }
      else if(!strcmp(suite, "drag")) { printf("%s\n", strrchr(words[k], '/') + 1); drag(words[k]); }
      else if(!strcmp(suite, "lens")) lens(words[k]);
      else if(!strcmp(suite, "choose")) choose(words[k]);
      else if(!strcmp(suite, "thin")) thin(words[k]);
      else if(!strcmp(suite, "upright")) upright(words[k], ++number);
      else { printf("what is %s?\n", suite); return 2; }
    }
    tt_stop(e);
  }
  printf("%s: %d of %d wrong\n", suite, failures, checks);
  return failures != 0;
}

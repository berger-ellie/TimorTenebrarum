/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * Crop, straighten, perspective and turning, as numbers only.
 *
 * What the user has set is a wish: the middle of the crop as a place in the photo before
 * it is straightened, its size compared to the largest one of its shape, and the shape.
 * What is kept in the end is always worked out from that: the largest rectangle of this
 * shape, up to the wished size, that has no empty corner in it, and of those the one
 * closest to the wished place. So nothing the user does can bring an empty corner into
 * the photo, and a photo that is straightened back gets its old crop back.
 *
 * darktable straightens first, in the file's own orientation, then turns, then crops.
 * "Whole" is the picture after the first two, with its empty corners.
 */

#include "crop.h"

#include <math.h>
#include <string.h>

// darktable's bits for turning: first the two mirrors, then width and height change places
enum { FLIP_Y = 1, FLIP_X = 2, SWAP = 4 };

#define SMALLEST_CROP 32.0 // pixels of the photo
#define MOST_ROWS 32
// how far a crop may reach over the photo's rim, which is a little further in than the
// file's. The next whole pixel is never further away than this
#define OVER 0.75
// how much closer than its middle a part of the photo may get to the eye. Perspective in
// both directions and a strong tilt would else reach behind it
#define CLOSEST 0.25

/* ------------------------------------------------------------- the photo */

typedef struct _place_t { double x, y; } _place_t;

/* From the file's picture to the whole one, and what is around it. */
typedef struct _way_t
{
  int turned;              // darktable's bits, the camera's and the user's together
  double file_width, file_height, width, height; // of the photo before straightening, as in the file, and turned
  double box_width, box_height; // the whole
  gboolean straight;       // it is the photo as it is
  double there[9], back[9]; // between the file's picture and the whole before it is turned
  _place_t corners[4];     // of the photo in the whole, in order around it
} _way_t;

static void _times(const double a[9], const double b[9], double out[9])
{
  double c[9];
  for(int i = 0; i < 3; i++)
    for(int j = 0; j < 3; j++) c[3 * i + j] = a[3 * i] * b[j] + a[3 * i + 1] * b[3 + j] + a[3 * i + 2] * b[6 + j];
  memcpy(out, c, sizeof(c));
}

static void _inverse(const double m[9], double out[9])
{
  const double c[9] = { m[4] * m[8] - m[5] * m[7], m[2] * m[7] - m[1] * m[8], m[1] * m[5] - m[2] * m[4],
                        m[5] * m[6] - m[3] * m[8], m[0] * m[8] - m[2] * m[6], m[2] * m[3] - m[0] * m[5],
                        m[3] * m[7] - m[4] * m[6], m[1] * m[6] - m[0] * m[7], m[0] * m[4] - m[1] * m[3] };
  const double det = m[0] * c[0] + m[1] * c[3] + m[2] * c[6];
  for(int k = 0; k < 9; k++) out[k] = c[k] / det;
}

static _place_t _through(const double m[9], const _place_t p)
{
  const double z = m[6] * p.x + m[7] * p.y + m[8];
  return (_place_t){ (m[0] * p.x + m[1] * p.y + m[2]) / z, (m[3] * p.x + m[4] * p.y + m[5]) / z };
}

static _place_t _turn_place(const int turned, const _place_t p, const double width, const double height)
{
  const _place_t q = { turned & FLIP_X ? width - p.x : p.x, turned & FLIP_Y ? height - p.y : p.y };
  return turned & SWAP ? (_place_t){ q.y, q.x } : q;
}

/* width and height are the turned ones */
static _place_t _turn_back(const int turned, const _place_t p, const double width, const double height)
{
  const _place_t q = turned & SWAP ? (_place_t){ p.y, p.x } : p;
  const double w = turned & SWAP ? height : width, h = turned & SWAP ? width : height;
  return (_place_t){ turned & FLIP_X ? w - q.x : q.x, turned & FLIP_Y ? h - q.y : q.y };
}

int crop_turned(const int first, const int then)
{
  // the mirrors come before the swap, so the second one's have to get past the first swap
  int bits = then;
  if(first & SWAP) bits = (then & SWAP) | (then & FLIP_Y ? FLIP_X : 0) | (then & FLIP_X ? FLIP_Y : 0);
  return first ^ bits;
}

/* the same as _homography() in darktable's ashift.c, for its "generic" lens. It is for the
 * middles of pixels, where the first one is at 0 */
static void _homography(const double w, const double h, const double rotation, const double vertical,
                        const double horizontal, double m[9])
{
  const double c = cos(rotation * M_PI / 180.0), s = sin(rotation * M_PI / 180.0), v = exp(vertical), u = exp(horizontal);
  const double turn[9] = { c, s, 0.5 * (w - c * w - s * h), -s, c, 0.5 * (h + s * w - c * h), 0, 0, 1 };
  const double tops[9] = { 2.0 * v / (v + 1.0), 0.5 * (v - 1.0) * w / h, -0.5 * (v - 1.0) * w / (v + 1.0),
                           0, v, 0, 0, (v - 1.0) / h, 1 };
  const double sides[9] = { u, 0, 0, 0.5 * (u - 1.0) * h / w, 2.0 * u / (u + 1.0), -0.5 * (u - 1.0) * h / (u + 1.0),
                            (u - 1.0) / w, 0, 1 };
  _times(tops, turn, m);
  _times(sides, m, m);
}

void crop_straighten(const tt_sheet *sheet, const tt_adjust *a, double *rotation, double *vertical, double *horizontal)
{
  const int turned = crop_turned(sheet->turned, a->values[TT_TURN]);
  const gboolean mirrored = ((turned & FLIP_X) != 0) ^ ((turned & FLIP_Y) != 0) ^ ((turned & SWAP) != 0);
  // darktable's angles go the other way round
  *rotation = mirrored ? a->values[TT_STRAIGHTEN] : -a->values[TT_STRAIGHTEN];
  // what is at the photo's top, and at its left, may be anywhere in the file
  const double v = a->values[TT_VERTICAL] / 100.0, h = a->values[TT_HORIZONTAL] / 100.0;
  *horizontal = turned & SWAP ? v : h;
  *vertical = turned & SWAP ? h : v;
  if(turned & FLIP_X) *horizontal = -*horizontal;
  if(turned & FLIP_Y) *vertical = -*vertical;
  if(*vertical == 0.0 && *horizontal == 0.0) return;
  // as much of it as can be shown
  const double width = sheet->width, height = sheet->height;
  double low = 0.0, high = 1.0;
  for(double part = 1.0; high - low > 1e-4; part = 0.5 * (low + high))
  {
    double m[9], closest = INFINITY;
    _homography(width, height, *rotation, part * *vertical, part * *horizontal, m);
    const double middle = m[6] * 0.5 * width + m[7] * 0.5 * height + m[8];
    for(int k = 0; k < 4; k++) closest = fmin(closest, (m[6] * (k & 1 ? width : 0.0) + m[7] * (k & 2 ? height : 0.0) + m[8]) / middle);
    if(middle > 0.0 && closest >= CLOSEST) low = part; else high = part;
    if(part == 1.0 && low == 1.0) return;
  }
  *vertical *= low;
  *horizontal *= low;
}

static void _find_way(const tt_sheet *sheet, const tt_adjust *a, _way_t *way)
{
  double rotation, vertical, horizontal;
  crop_straighten(sheet, a, &rotation, &vertical, &horizontal);
  const double w = sheet->width, h = sheet->height;
  *way = (_way_t){ .turned = crop_turned(sheet->turned, a->values[TT_TURN]), .file_width = w, .file_height = h,
                   .there = { 1, 0, 0, 0, 1, 0, 0, 0, 1 }, .back = { 1, 0, 0, 0, 1, 0, 0, 0, 1 } };
  const gboolean swap = (way->turned & SWAP) != 0;
  way->width = swap ? h : w;
  way->height = swap ? w : h;
  way->straight = fabs(rotation) < 1e-4 && fabs(vertical) < 1e-4 && fabs(horizontal) < 1e-4;
  double box_width = w, box_height = h;
  if(!way->straight)
  {
    _homography(w, h, rotation, vertical, horizontal, way->there);
    double left = INFINITY, top = INFINITY, right = -INFINITY, bottom = -INFINITY;
    for(int k = 0; k < 4; k++)
    {
      const _place_t p = _through(way->there, (_place_t){ k & 1 ? w - 1.0 : 0.0, k & 2 ? h - 1.0 : 0.0 });
      left = fmin(left, p.x);
      right = fmax(right, p.x);
      top = fmin(top, p.y);
      bottom = fmax(bottom, p.y);
    }
    // to and from the edges of pixels, where the middle of the first one is at 1/2
    const double move[9] = { 1, 0, 0.5 - left, 0, 1, 0.5 - top, 0, 0, 1 }, edges[9] = { 1, 0, -0.5, 0, 1, -0.5, 0, 0, 1 };
    _times(way->there, edges, way->there);
    _times(move, way->there, way->there);
    _inverse(way->there, way->back);
    box_width = floor(right - left + 1.0);
    box_height = floor(bottom - top + 1.0);
  }
  way->box_width = swap ? box_height : box_width;
  way->box_height = swap ? box_width : box_height;
  for(int k = 0; k < 4; k++)
  {
    // what lies right at the photo's rim is mixed from less than it should be
    const double rim = way->straight ? 0.0 : 3.0;
    const _place_t p = { k == 1 || k == 2 ? w - rim : rim, k >= 2 ? h - rim : rim };
    way->corners[k] = _turn_place(way->turned, _through(way->there, p), box_width, box_height);
  }
}

/* between a place in the turned photo and in the whole, both in pixels */
static _place_t _to_whole(const _way_t *way, const _place_t p)
{
  const _place_t file = _turn_back(way->turned, p, way->width, way->height);
  const gboolean swap = (way->turned & SWAP) != 0;
  return _turn_place(way->turned, _through(way->there, file), swap ? way->box_height : way->box_width,
                     swap ? way->box_width : way->box_height);
}

static _place_t _from_whole(const _way_t *way, const _place_t p)
{
  const _place_t box = _turn_back(way->turned, p, way->box_width, way->box_height);
  return _turn_place(way->turned, _through(way->back, box), way->file_width, way->file_height);
}

void crop_to_whole(const tt_sheet *sheet, const tt_adjust *values, double (*places)[2], const int count)
{
  _way_t way;
  _find_way(sheet, values, &way);
  const gboolean swap = (way.turned & SWAP) != 0;
  for(int k = 0; k < count; k++)
  {
    const _place_t p = _turn_place(way.turned, _through(way.there, (_place_t){ places[k][0], places[k][1] }),
                                   swap ? way.box_height : way.box_width, swap ? way.box_width : way.box_height);
    places[k][0] = p.x;
    places[k][1] = p.y;
  }
}

/* how much larger things get around this place of the photo */
static double _scale_at(const _way_t *way, const _place_t p)
{
  if(way->straight) return 1.0;
  const _place_t a = _to_whole(way, (_place_t){ p.x - 1.0, p.y }), b = _to_whole(way, (_place_t){ p.x + 1.0, p.y }),
                 c = _to_whole(way, (_place_t){ p.x, p.y - 1.0 }), d = _to_whole(way, (_place_t){ p.x, p.y + 1.0 });
  return 0.5 * sqrt(fabs((b.x - a.x) * (d.y - c.y) - (b.y - a.y) * (d.x - c.x)));
}

/* ---------------------------------------------------------- what is inside */

/* All p where x * p.x + y * p.y <= most. */
typedef struct _row_t { double x, y, most; } _row_t;

/* the photo's four sides in the whole */
static void _sides(const _way_t *way, _row_t rows[4])
{
  _place_t middle = { 0.0, 0.0 };
  for(int k = 0; k < 4; k++)
  {
    middle.x += way->corners[k].x / 4.0;
    middle.y += way->corners[k].y / 4.0;
  }
  for(int k = 0; k < 4; k++)
  {
    const _place_t p = way->corners[k], q = way->corners[(k + 1) % 4];
    const double length = hypot(q.x - p.x, q.y - p.y);
    _row_t r = { (q.y - p.y) / length, (p.x - q.x) / length, 0.0 };
    r.most = r.x * p.x + r.y * p.y;
    if(r.x * middle.x + r.y * middle.y > r.most) r = (_row_t){ -r.x, -r.y, -r.most };
    rows[k] = r;
  }
}

static gboolean _fits(const _row_t *rows, const int count, const _place_t p)
{
  for(int k = 0; k < count; k++)
    if(rows[k].x * p.x + rows[k].y * p.y > rows[k].most + 1e-6) return FALSE;
  return TRUE;
}

/* The place closest to p that all rows allow; FALSE if there is none. */
static gboolean _closest(const _row_t *rows, const int count, _place_t *p)
{
  if(_fits(rows, count, *p)) return TRUE;
  _place_t best = *p;
  double distance = INFINITY;
#define TRY(at)                                                                     \
  do                                                                                \
  {                                                                                 \
    const _place_t t = at;                                                          \
    const double d = hypot(t.x - p->x, t.y - p->y);                                 \
    if(d < distance && _fits(rows, count, t)) { distance = d; best = t; }           \
  } while(0)
  for(int i = 0; i < count; i++)
  {
    const _row_t *a = &rows[i];
    const double length = a->x * a->x + a->y * a->y;
    if(length < 1e-12) continue;
    const double out = (a->x * p->x + a->y * p->y - a->most) / length;
    TRY(((_place_t){ p->x - out * a->x, p->y - out * a->y }));
    for(int j = i + 1; j < count; j++)
    {
      const _row_t *b = &rows[j];
      const double det = a->x * b->y - a->y * b->x;
      if(fabs(det) > 1e-9) TRY(((_place_t){ (a->most * b->y - b->most * a->y) / det, (a->x * b->most - b->x * a->most) / det }));
    }
  }
#undef TRY
  *p = best;
  return isfinite(distance);
}

/* the middles that a rectangle of this size can have */
static void _middles(const _row_t sides[4], const double width, const double height, const double over, _row_t rows[4])
{
  for(int k = 0; k < 4; k++)
  {
    rows[k] = sides[k];
    rows[k].most += over - 0.5 * (fabs(sides[k].x) * width + fabs(sides[k].y) * height);
  }
}

/* how much of a rectangle's size fits, up to 1 */
static double _most_that_fits(const _row_t sides[4], const double width, const double height, const _place_t near)
{
  _row_t rows[4];
  _place_t p = near;
  _middles(sides, width, height, 0.0, rows);
  if(_closest(rows, 4, &p)) return 1.0;
  // the largest one touches three of the sides, or it could still grow
  double most = 0.0;
  for(int skip = 0; skip < 4; skip++)
  {
    double m[9], back[9], right[3];
    int i = 0;
    for(int k = 0; k < 4; k++)
    {
      if(k == skip) continue;
      m[3 * i] = sides[k].x;
      m[3 * i + 1] = sides[k].y;
      m[3 * i + 2] = 0.5 * (fabs(sides[k].x) * width + fabs(sides[k].y) * height);
      right[i++] = sides[k].most;
    }
    _inverse(m, back);
    const double t = back[6] * right[0] + back[7] * right[1] + back[8] * right[2];
    if(!isfinite(t) || t <= most || t > 1.0) continue;
    p = (_place_t){ back[0] * right[0] + back[1] * right[1] + back[2] * right[2],
                    back[3] * right[0] + back[4] * right[1] + back[5] * right[2] };
    _middles(sides, t * width, t * height, 0.0, rows);
    if(_fits(rows, 4, p)) most = t;
  }
  if(most > 0.0) return most;
  // two sides are parallel, and only those two count: halve the way
  double low = 0.0, high = 1.0;
  for(int k = 0; k < 40; k++)
  {
    const double t = 0.5 * (low + high);
    p = near;
    _middles(sides, t * width, t * height, 0.0, rows);
    if(_closest(rows, 4, &p)) low = t; else high = t;
  }
  return low;
}

/* -------------------------------------------------------------- the crop */

static double _not_too_long(const double aspect)
{
  return CLAMP(aspect, 1.0 / TT_LONGEST_SHAPE, (double)TT_LONGEST_SHAPE);
}

static double _aspect(const _way_t *way, const tt_adjust *a)
{
  switch((int)a->values[TT_CROP_SHAPE])
  {
    case TT_SHAPE_FREE: return _not_too_long(a->values[TT_CROP_ASPECT]);
    case TT_SHAPE_FIXED: return _not_too_long((double)a->values[TT_SHAPE_WIDTH] / a->values[TT_SHAPE_HEIGHT]);
    case TT_SHAPE_ORIGINAL_SWAPPED: return way->height / way->width;
    default: return way->width / way->height;
  }
}

/* the largest with this shape in the photo before it is straightened */
static double _widest(const _way_t *way, const double aspect)
{
  return fmin(way->width, way->height * aspect);
}

/* 16:9 is exact if the width is a multiple of 16 */
static gboolean _exact(const tt_adjust *a, int *width, int *height)
{
  const double w = a->values[TT_SHAPE_WIDTH], h = a->values[TT_SHAPE_HEIGHT];
  if((int)a->values[TT_CROP_SHAPE] != TT_SHAPE_FIXED || w != round(w) || h != round(h) || w > 100.0 || h > 100.0
     || fmax(w / h, h / w) > TT_LONGEST_SHAPE) return FALSE;
  int x = w, y = h;
  while(y) { const int rest = x % y; x = y; y = rest; }
  *width = w / x;
  *height = h / x;
  return TRUE;
}

typedef struct _box_t { double left, top, width, height; } _box_t;

/* Put the box, of whole pixels, on the whole pixel that is closest to this middle of all
 * where it fits; FALSE if there is none. */
static gboolean _settle(const _way_t *way, const _row_t sides[4], _box_t *box, const _place_t wish)
{
  _row_t rows[4], strict[4];
  _middles(sides, box->width, box->height, OVER, rows);
  _middles(sides, box->width, box->height, 0.0, strict);
  // where it was wished, if that is possible, or else the place closest to it, which has
  // a whole pixel next to it that is not too far over the rim
  _place_t p = { round(wish.x - box->width / 2.0) + box->width / 2.0, round(wish.y - box->height / 2.0) + box->height / 2.0 };
  if(!_fits(rows, 4, p))
  {
    p = wish;
    if(!_closest(strict, 4, &p) && !_closest(rows, 4, &p)) return FALSE;
  }
  const double left = round(p.x - box->width / 2.0), top = round(p.y - box->height / 2.0);
  double closest = INFINITY;
  for(int y = -1; y <= 1; y++)
    for(int x = -1; x <= 1; x++)
    {
      const _box_t at = { left + x, top + y, box->width, box->height };
      const _place_t middle = { at.left + at.width / 2.0, at.top + at.height / 2.0 };
      // where two are as close, the first of them
      const double distance = hypot(middle.x - wish.x, middle.y - wish.y) + 1e-3 * (abs(x) + abs(y));
      if(at.left < 0.0 || at.top < 0.0 || at.left + at.width > way->box_width || at.top + at.height > way->box_height
         || distance >= closest || !_fits(rows, 4, middle)) continue;
      closest = distance;
      *box = at;
    }
  return isfinite(closest);
}

/* Whole pixels. more is for what gets lost in the numbers as they are stored. */
static void _whole_pixels(const tt_adjust *a, const double more, _box_t *box)
{
  int w, h;
  if(_exact(a, &w, &h))
  {
    const double times = fmax(1.0, floor(fmin((box->width + more) / w, (box->height + more) / h)));
    box->width = times * w;
    box->height = times * h;
  }
  else
  {
    box->width = fmax(1.0, floor(box->width + more));
    box->height = fmax(1.0, floor(box->height + more));
  }
}

static _box_t _kept(const _way_t *way, const tt_adjust *a)
{
  const double aspect = _aspect(way, a);
  const _place_t at = { a->values[TT_CROP_X] * way->width, a->values[TT_CROP_Y] * way->height };
  double width = a->values[TT_CROP_SIZE] * _widest(way, aspect) * _scale_at(way, at), height = width / aspect;
  const double larger = SMALLEST_CROP / fmin(width, height);
  if(larger > 1.0) { width *= larger; height *= larger; }
  _row_t sides[4];
  _sides(way, sides);
  const _place_t middle = _to_whole(way, at);
  _box_t box = { 0.0, 0.0, width, height };
  _whole_pixels(a, 0.05, &box);
  if(_settle(way, sides, &box, middle)) return box;
  const double part = _most_that_fits(sides, width, height, middle);
  box = (_box_t){ 0.0, 0.0, part * width, part * height };
  _whole_pixels(a, 1e-6, &box);
  if(_settle(way, sides, &box, middle)) return box;
  // a photo of a few pixels: anything that is in the whole
  box.width = fmin(box.width, way->box_width);
  box.height = fmin(box.height, way->box_height);
  box.left = fmin(fmax(round(middle.x - box.width / 2.0), 0.0), way->box_width - box.width);
  box.top = fmin(fmax(round(middle.y - box.height / 2.0), 0.0), way->box_height - box.height);
  return box;
}

/* the other way round: the wish that has this result */
static void _keep(const _way_t *way, tt_adjust *a, const _box_t *box)
{
  if((int)a->values[TT_CROP_SHAPE] == TT_SHAPE_FREE) a->values[TT_CROP_ASPECT] = box->width / box->height;
  const _place_t middle = { box->left + box->width / 2.0, box->top + box->height / 2.0 };
  const _place_t at = _from_whole(way, middle);
  a->values[TT_CROP_X] = at.x / way->width;
  a->values[TT_CROP_Y] = at.y / way->height;
  const double aspect = _aspect(way, a), widest = _widest(way, aspect) * _scale_at(way, at);
  a->values[TT_CROP_SIZE] = fmax(box->width / widest, box->height * aspect / widest);
  // the same photo has the same numbers
  if(way->straight && box->width >= way->width && box->height >= way->height)
    a->values[TT_CROP_X] = a->values[TT_CROP_Y] = 0.5f, a->values[TT_CROP_SIZE] = 1.0f;
}

void tt_outline_of(const tt_sheet *sheet, const tt_adjust *a, tt_outline *outline)
{
  _way_t way;
  _find_way(sheet, a, &way);
  _box_t box = _kept(&way, a);
  // where a crop begins is rounded down and so is its size, so darktable leaves out the last
  // pixel of the photo, unless the crop begins at the first one
  if(box.left > 0.0 && box.width > 1.0 && box.left + box.width >= way.box_width) box.width -= 1.0;
  if(box.top > 0.0 && box.height > 1.0 && box.top + box.height >= way.box_height) box.height -= 1.0;
  *outline = (tt_outline){ .whole_width = way.box_width, .whole_height = way.box_height,
                           .left = box.left, .top = box.top, .width = box.width, .height = box.height };
  for(int k = 0; k < 4; k++)
  {
    outline->corners[k][0] = way.corners[k].x;
    outline->corners[k][1] = way.corners[k].y;
  }
}

void tt_drag_crop(const tt_sheet *sheet, const tt_adjust *from, const int32_t handle, const float x, const float y, tt_adjust *to)
{
  _way_t way;
  *to = *from;
  if(x == 0.0f && y == 0.0f) return;
  _find_way(sheet, from, &way);
  _box_t box = _kept(&way, from);
  _row_t sides[4], rows[MOST_ROWS];
  _sides(&way, sides);
  if(!handle)
  {
    // it was somewhere already, so there is a place for it
    _settle(&way, sides, &box, (_place_t){ box.left + box.width / 2.0 + x, box.top + box.height / 2.0 + y });
  }
  else
  {
    const double aspect = _aspect(&way, from);
    const gboolean locked = (int)from->values[TT_CROP_SHAPE] != TT_SHAPE_FREE;
    const int across = handle & TT_RIGHT ? 1 : handle & TT_LEFT ? -1 : 0, down = handle & TT_BOTTOM ? 1 : handle & TT_TOP ? -1 : 0;
    // the size that the mouse asks for, without what the whole pixels have cut off
    const double width_now = locked ? fmax(box.width, box.height * aspect) : box.width;
    _place_t size = { width_now + across * x, (locked ? width_now / aspect : box.height) + down * y };
    // the side or corner across from the handle stays where it is
    const double fixed_x = across < 0 ? box.left + box.width : box.left, fixed_y = down < 0 ? box.top + box.height : box.top;
    if(locked)
    {
      if(across && down) // the closest one with this shape
        size.x = (size.x * aspect + size.y) * aspect / (aspect * aspect + 1.0);
      else if(down)
        size.x = size.y * aspect;
      size.y = size.x / aspect;
    }
    // each of the four corners must be inside: that limits width and height
    int count = 0;
    for(int k = 0; k < 4; k++)
      for(int c = 0; c < 4; c++)
      {
        const double cx = c & 1, cy = c >> 1; // 0 is at the fixed side
        double at_x = fixed_x, at_y = fixed_y, by_width = across < 0 ? -cx : cx, by_height = down < 0 ? -cy : cy;
        // a side's handle with a fixed shape: the other direction grows both ways
        if(locked && !across) { at_x = box.left + box.width / 2.0; by_width = cx - 0.5; }
        if(locked && !down) { at_y = box.top + box.height / 2.0; by_height = cy - 0.5; }
        _row_t row = { sides[k].x * by_width, sides[k].y * by_height, sides[k].most - sides[k].x * at_x - sides[k].y * at_y + OVER };
        // with a fixed shape only the width can be chosen
        if(locked) row = (_row_t){ row.x + row.y / aspect, 0.0, row.most };
        rows[count++] = row;
      }
    const double least = fmin(SMALLEST_CROP, fmin(box.width, box.height));
    if(locked)
    {
      rows[count++] = (_row_t){ -1.0, 0.0, -least * fmax(1.0, aspect) };
      _place_t width = { size.x, 0.0 };
      _closest(rows, count, &width);
      size = (_place_t){ width.x, width.x / aspect };
    }
    else
    {
      // the direction that the handle does not move stays as it is
      const double least_x = across ? least : box.width, least_y = down ? least : box.height;
      rows[count++] = (_row_t){ -1.0, 0.0, -least_x };
      rows[count++] = (_row_t){ 0.0, -1.0, -least_y };
      rows[count++] = (_row_t){ 1.0, -TT_LONGEST_SHAPE, 0.0 };
      rows[count++] = (_row_t){ -TT_LONGEST_SHAPE, 1.0, 0.0 };
      if(!across) rows[count++] = (_row_t){ 1.0, 0.0, box.width };
      if(!down) rows[count++] = (_row_t){ 0.0, 1.0, box.height };
      _closest(rows, count, &size);
    }
    int w, h, step = 1;
    if(_exact(from, &w, &h))
    {
      const double times = fmax(1.0, floor(size.x / w + 1e-6));
      size = (_place_t){ times * w, times * h };
      step = w;
    }
    // where it stays in the middle, that can be half a pixel off, and too far then
    const _box_t before = box;
    for(int smaller = 0; smaller < 4; smaller++)
    {
      const double width = fmax(1.0, floor(size.x + 1e-6) - smaller * step),
                   height = fmax(1.0, locked && smaller ? floor(width / aspect + 1e-6) : floor(size.y + 1e-6));
      box = (_box_t){ .left = across < 0 ? fixed_x - width : across > 0 || !locked ? fixed_x : floor(before.left + (before.width - width) / 2.0),
                      .top = down < 0 ? fixed_y - height : down > 0 || !locked ? fixed_y : floor(before.top + (before.height - height) / 2.0),
                      .width = width, .height = height };
      _middles(sides, width, height, OVER, rows);
      if(_fits(rows, 4, (_place_t){ box.left + width / 2.0, box.top + height / 2.0 })) break;
      if(locked && !across) box.left++;
      if(locked && !down) box.top++;
      if(_fits(rows, 4, (_place_t){ box.left + width / 2.0, box.top + height / 2.0 })) break;
    }
  }
  if((int)from->values[TT_CROP_SHAPE] != TT_SHAPE_FREE)
  {
    // ending at the far edge, it would not have this shape: see tt_outline_of()
    if(box.left > 0.0 && box.left + box.width >= way.box_width) box.left -= 1.0;
    if(box.top > 0.0 && box.top + box.height >= way.box_height) box.top -= 1.0;
  }
  _keep(&way, to, &box);
}

void tt_shape_crop(const tt_sheet *sheet, tt_adjust *a, const tt_crop_shape shape, const float width, const float height)
{
  _way_t way;
  _find_way(sheet, a, &way);
  if(shape == TT_SHAPE_FREE)
  {
    // it stays as it is, until a handle is dragged
    const _box_t box = _kept(&way, a);
    a->values[TT_CROP_SHAPE] = shape;
    _keep(&way, a, &box);
    return;
  }
  a->values[TT_CROP_SHAPE] = shape;
  if(shape != TT_SHAPE_FIXED) return;
  a->values[TT_SHAPE_WIDTH] = width;
  a->values[TT_SHAPE_HEIGHT] = height;
}

void tt_swap_crop(tt_adjust *a)
{
  float *v = a->values;
  switch((int)v[TT_CROP_SHAPE])
  {
    case TT_SHAPE_ORIGINAL: v[TT_CROP_SHAPE] = TT_SHAPE_ORIGINAL_SWAPPED; break;
    case TT_SHAPE_ORIGINAL_SWAPPED: v[TT_CROP_SHAPE] = TT_SHAPE_ORIGINAL; break;
    case TT_SHAPE_FREE: v[TT_CROP_ASPECT] = 1.0f / v[TT_CROP_ASPECT]; break;
    default:
    {
      const float width = v[TT_SHAPE_WIDTH];
      v[TT_SHAPE_WIDTH] = v[TT_SHAPE_HEIGHT];
      v[TT_SHAPE_HEIGHT] = width;
    }
  }
}

void tt_turn(tt_adjust *a, const tt_turning how)
{
  static const int bits[] = { [TT_TURN_LEFT] = FLIP_X | SWAP, [TT_TURN_RIGHT] = FLIP_Y | SWAP,
                              [TT_FLIP_ACROSS] = FLIP_X, [TT_FLIP_DOWN] = FLIP_Y };
  float *v = a->values;
  const float x = v[TT_CROP_X], y = v[TT_CROP_Y], up = v[TT_VERTICAL], side = v[TT_HORIZONTAL];
  v[TT_TURN] = crop_turned(v[TT_TURN], bits[how]);
  switch(how)
  {
    case TT_TURN_LEFT:
      v[TT_CROP_X] = y;
      v[TT_CROP_Y] = 1.0f - x;
      v[TT_HORIZONTAL] = up;
      v[TT_VERTICAL] = -side;
      break;
    case TT_TURN_RIGHT:
      v[TT_CROP_X] = 1.0f - y;
      v[TT_CROP_Y] = x;
      v[TT_HORIZONTAL] = -up;
      v[TT_VERTICAL] = side;
      break;
    case TT_FLIP_ACROSS:
      v[TT_CROP_X] = 1.0f - x;
      v[TT_HORIZONTAL] = -side;
      break;
    case TT_FLIP_DOWN:
      v[TT_CROP_Y] = 1.0f - y;
      v[TT_VERTICAL] = -up;
      break;
  }
  if(how == TT_FLIP_ACROSS || how == TT_FLIP_DOWN) v[TT_STRAIGHTEN] = -v[TT_STRAIGHTEN];
  // the crop turns with the photo, and what is not named after a direction stays so
  else if((int)v[TT_CROP_SHAPE] == TT_SHAPE_FREE || (int)v[TT_CROP_SHAPE] == TT_SHAPE_FIXED) tt_swap_crop(a);
  // -0 is another number to whoever compares
  for(int c = TT_STRAIGHTEN; c <= TT_HORIZONTAL; c++) v[c] += 0.0f;
}

float tt_level(const tt_sheet *sheet, const tt_adjust *values, const float from[2], const float to[2])
{
  _way_t way;
  tt_adjust a = *values;
  _find_way(sheet, &a, &way);
  // where the two ends are in the photo
  const _place_t p = _from_whole(&way, (_place_t){ from[0], from[1] }), q = _from_whole(&way, (_place_t){ to[0], to[1] });
  const gboolean upright = fabsf(to[1] - from[1]) > fabsf(to[0] - from[0]);
  for(int k = 0; k < 12; k++)
  {
    _find_way(sheet, &a, &way);
    const _place_t s = _to_whole(&way, p), t = _to_whole(&way, q);
    double angle = atan2(t.y - s.y, t.x - s.x) * 180.0 / M_PI - (upright ? 90.0 : 0.0);
    angle -= 180.0 * round(angle / 180.0);
    a.values[TT_STRAIGHTEN] = fmin(fmax(a.values[TT_STRAIGHTEN] - angle, -45.0), 45.0);
    if(fabs(angle) < 1e-4) break;
  }
  return a.values[TT_STRAIGHTEN];
}

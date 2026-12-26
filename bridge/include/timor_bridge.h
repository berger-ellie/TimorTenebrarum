/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * The engine runs on a thread of its own. Every call below returns at once,
 * except tt_wait() and tt_stop(). Results come back through the callbacks,
 * which run on the engine's thread: hand them to your main thread there.
 *
 * The photo library has a second thread, so that marks and imports do not wait
 * for a picture. Its callbacks run there.
 *
 * Nothing is ever written into a photo folder, and .xmp files found there are
 * not read.
 *
 * Changes replace each other: if the slider moves again before the engine
 * has started on the last value, only the newest value is rendered.
 */

#ifndef TIMOR_BRIDGE_H
#define TIMOR_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct tt_engine tt_engine;

/* A finished picture. Pixels are half floats, RGBA, linear light with BT.2020
 * primaries: 1.0 is the screen's normal white, anything above it is HDR.
 * The fourth value is about clipping: 2 where the finished picture is too bright to
 * have any detail left, 0 where it is too dark for that, and 1 everywhere else.
 * The memory starts on a page and is a whole number of pages long, so Metal
 * can use it without a copy. Never changes; release it when done. */
typedef struct tt_frame {
  int32_t photo;           // its id in the library
  const void *pixels;
  size_t length;           // bytes, whole pages
  size_t bytes_per_row;
  int32_t width, height;
  int32_t shown_width, shown_height; // the size to show it at, larger if reduced
  bool reduced;            // rendered smaller to keep up with a drag
  bool original;           // without the user's changes, see tt_show_original()
  bool overview;           // the whole photo, small, while the view shows a part of it
  bool uncropped;          // see tt_show_whole()
  int32_t full_width, full_height; // the finished photo's own pixels
  // where it lies in the whole photo as shown_width and shown_height measure it
  float left, top, whole_width, whole_height;
  float headroom;          // the brightest value the picture may contain
  uint64_t change;         // the newest change it includes, as tt_set() returned it
  double render_ms;        // time spent rendering and converting it
  double modules_ms;       // the part of it that darktable's modules took
  double began;            // when that began, in seconds since the Mac was started
} tt_frame;

/* ---- scopes of the whole photo as it looks now, made by darktable's functions.
 * Brightness goes from 0 to 1, where 1 is the brightest that a picture can be:
 * the screen's normal white, or in HDR 16 times that. */
enum tt_scope_kinds { TT_HISTOGRAM = 1, TT_WAVEFORM = 2, TT_VECTORSCOPE = 4 };
#define TT_RING 288

typedef struct tt_scopes {
  int32_t photo;
  uint64_t change;         // as in tt_frame
  bool original;
  int32_t kinds;           // only these are there
  bool hdr;
  float white;             // where normal white lies on the way from 0 to 1
  float top;               // how many times brighter than that 1 is

  const uint32_t *histogram; // 256 steps with 4 numbers: red, green, blue, unused
  uint32_t histogram_highest;

  // one picture for each color, 1 byte a pixel. The lowest row is black and comes
  // first; 1 lies at waveform_top of the height. It serves the parade, too
  const uint8_t *waveform[3];
  int32_t waveform_width, waveform_height, waveform_bytes_per_row;
  float waveform_top;

  // square pictures, 1 byte a pixel and the colors to draw them in (blue, green,
  // red, unused). The first row is the lowest
  const uint8_t *vectorscope, *vectorscope_colors;
  int32_t vectorscope_size;
  float vectorscope_reach; // the chroma at the rim, u*v*
  float ring[TT_RING][2];  // the strongest colors of sRGB, from red over yellow; -1 to 1
  float circles[3];        // the radius for a chroma of 100, 200 and 300, or 0
} tt_scopes;

/* ---- what can be adjusted in a photo. Every control is a number. Sliders go
 * from -100 to 100 and 0 changes nothing, except where a unit is given. */
typedef enum tt_control {
  // each panel's switch: 0 shows the photo as if nothing had been changed in it
  TT_LIGHT,
  TT_TONE,                 // one of tt_tone
  TT_CONTRAST,             // of that tone mapping
  TT_EXPOSURE,             // -4 to 4 stops
  TT_HIGHLIGHTS, TT_SHADOWS, TT_WHITES, TT_BLACKS,
  // on top of these: nine steps from dark to bright, one stop apart. 100 is 1.5 stops more.
  // The first is 4.8 stops darker than middle gray, see tt_step_stops()
  TT_STEP_1, TT_STEP_2, TT_STEP_3, TT_STEP_4, TT_STEP_5, TT_STEP_6, TT_STEP_7, TT_STEP_8, TT_STEP_9,

  TT_WHITE_BALANCE,
  TT_WHITE_CHOSEN,         // 0: as the camera has set it; 1: the two below
  TT_TEMPERATURE,          // kelvin, 2000 to 20000
  TT_TINT,                 // -150 (green) to 150 (magenta)

  TT_COLOR,
  TT_BLACK_AND_WHITE,      // 0 or 1
  // four color wheels: the angle in degrees, 0 to 360, how far from the middle,
  // 0 to 100, and the brightness
  TT_SHADOWS_HUE, TT_SHADOWS_STRENGTH, TT_SHADOWS_BRIGHTNESS,
  TT_MIDS_HUE, TT_MIDS_STRENGTH, TT_MIDS_BRIGHTNESS,
  TT_HIGHS_HUE, TT_HIGHS_STRENGTH, TT_HIGHS_BRIGHTNESS,
  TT_OVERALL_HUE, TT_OVERALL_STRENGTH, TT_OVERALL_BRIGHTNESS,
  TT_VIBRANCE, TT_SATURATION,
  TT_MIDDLE,               // where shadows and highs meet, -4 to 4 stops from middle gray
  TT_SHADOWS_REACH, TT_HIGHS_REACH, // how far they go beyond it

  // black and white has a tone mapping of its own; 0: the same as in color
  TT_GRAY_TONE, TT_GRAY_CONTRAST,
  TT_GRAY_RED, TT_GRAY_GREEN, TT_GRAY_BLUE, // how bright each becomes in gray

  TT_HDR,                  // 1: highlights may be brighter than white in the view

  TT_TONE_CURVES,          // the panels' switches, as above
  TT_PRESERVE_COLOR,       // the RGB curve only changes brightness, see below
  TT_COLOR_CURVES,
  TT_SOFTNESS,             // of the color curves, 0 to 100
  TT_POINT_COLOR,
  TT_GRAY_LAST,            // 1: the gray mix comes after the color curves and point color

  TT_PRESENCE,
  TT_TEXTURE, TT_CLARITY,  // contrast of small things, and of large ones
  TT_TEXTURE_HIGHS, TT_TEXTURE_MIDS, TT_TEXTURE_LOWS, // more or less of it in a part of the photo only:
  TT_CLARITY_HIGHS, TT_CLARITY_MIDS, TT_CLARITY_LOWS, // what is bright, dark, or in between
  TT_DEHAZE,

  TT_FINISH,               // the switch of Detail and finish
  TT_NOISE,                // how much of it goes away, 0 to 100
  TT_NOISE_BRIGHTNESS, TT_NOISE_COLOR, // and how much of that in each, 0 to 100
  TT_SHARPNESS,            // 0 to 100
  TT_SHARP_RADIUS,         // 0.5 to 5 pixels of the photo
  TT_SHARP_THRESHOLD,      // 0 to 100, leaves out what has less contrast than that
  TT_LUT_STRENGTH,         // 0 to 100
  TT_GRAIN, TT_GRAIN_SIZE, // both 0 to 100
  TT_VIGNETTE,             // 100 makes the edges dark, -100 bright
  TT_VIGNETTE_SIZE,        // how far it reaches from the corners to the middle, 0 to 100
  TT_VIGNETTE_SOFTNESS,    // 0 to 100
  // what the chosen film does. Without one these change nothing
  TT_FILM_EXPOSURE,        // -3 to 3 stops more light on the film
  TT_FILM_PUSH,            // developed for longer or shorter, -2 to 2 stops
  TT_FILM_GLOW, TT_FILM_GRAIN, // 0 to 200, where 100 is as this film has it
  TT_FILM_SIZE,            // the longer side of its pictures in mm: larger film has finer grain and less glow
  TT_FILM_MIST,            // a filter in front of the lens that lets bright things glow, 0 to 100
  TT_PRINT_BRIGHTNESS, TT_PRINT_CONTRAST, // of the paper, for films that are printed
  TT_PRINT_WARMTH, TT_PRINT_TINT, // blue to yellow, green to magenta

  TT_FRAME,                // the switch of Frame, see below
  TT_LENS,                 // 1: what is known about the lens is corrected
  TT_LENS_FOCAL,           // mm, for a lens that was chosen, or 0: what the file says
  TT_TURN,                 // which way up, see tt_turn()
  TT_STRAIGHTEN,           // -45 to 45 degrees, to the right
  TT_VERTICAL, TT_HORIZONTAL, // perspective: more than 0 makes the top wider, or the left side higher
  TT_CROP_SHAPE,           // one of tt_crop_shape
  TT_SHAPE_WIDTH, TT_SHAPE_HEIGHT, // of a fixed one
  TT_CROP_ASPECT,          // width by height of a free one
  TT_CROP_SIZE,            // 1 is the largest one of this shape
  TT_CROP_X, TT_CROP_Y,    // where its middle is in the photo, 0 to 1
  TT_CONTROLS
} tt_control;

/* What the RGB curve goes by. The brightest of a color's three parts keeps dark,
 * strong colors from glowing when they are made brighter. The other one is how
 * bright it looks, as the first version with curves had it: edits made with that keep it. */
enum tt_preserve { TT_EACH_COLOR, TT_PRESERVE_BY_LOOKS, TT_PRESERVE_BY_BRIGHTEST };

typedef enum tt_tone {
  TT_SMOOTH = 1, TT_FILMIC, TT_AGX,
  TT_AS_IN_FILE            // none: only for pictures that are finished already
} tt_tone;

/* ---- curves. All of them are smooth, and never go beyond their points.
 *
 * Tone curves go from brightness to brightness. Both are numbers as in an sRGB
 * file: 0 is black, 1 is the screen's normal white, and in HDR it goes on up to
 * TT_CURVE_TOP, which is 16 times as bright. Above the last point everything gets
 * brighter or darker by as much as that point does.
 * Chroma goes from how colorful something is to how colorful it becomes, 0 to 1.
 *
 * Color curves have 0 in the middle, which changes nothing, and go from -1 to 1:
 *   Hue: 90 degrees back or on; Sat: gray to twice as much; Lum: half as bright to
 *   twice, for Sat vs Lum 0.3 to 1.7 times.
 * Their x is a hue from 0 to 1, where the ends meet, or a brightness, or how
 * colorful something is, both from 0 to 1. */
typedef enum tt_curve {
  TT_CURVE_RGB, TT_CURVE_RED, TT_CURVE_GREEN, TT_CURVE_BLUE, TT_CURVE_CHROMA,
  TT_HUE_HUE, TT_HUE_SAT, TT_HUE_LUM, TT_LUM_SAT, TT_SAT_SAT, TT_SAT_LUM,
  TT_CURVES
} tt_curve;

#define TT_CURVE_POINTS 14
#define TT_CURVE_TOP 3.2946f

typedef struct tt_shape {
  int32_t count;           // 0: nothing is changed
  float x[TT_CURVE_POINTS], y[TT_CURVE_POINTS]; // from left to right
} tt_shape;

/* ---- point color: one color in the photo, and what becomes of it */
#define TT_POINTS 8
typedef enum tt_point_state { TT_NO_POINT, TT_POINT_ON, TT_POINT_OFF } tt_point_state;
typedef struct tt_point {
  int32_t state;
  float hue, chroma, lightness; // the color that was picked, as tt_find_color() tells
  float turn;              // -180 to 180 degrees
  float saturation, light; // -100 to 100
  float range;             // 0 to 100
} tt_point;

#define TT_NAME 256
#define TT_STOCK 64

typedef struct tt_adjust {
  float values[TT_CONTROLS];
  tt_shape curves[TT_CURVES];
  tt_point points[TT_POINTS];
  char lut[TT_NAME];       // as tt_add_lut() tells, or "" for none
  // the id of a tt_stock, or "" for none. A film takes the place of the tone mapping
  // and its contrast, whose values stay as they are for when it is taken out again
  char film[TT_STOCK];
  char paper[TT_STOCK];    // "" for the one the film is usually printed on
  char lens[TT_NAME];      // the id of a tt_lens that was chosen, or "" for what the file says
} tt_adjust;

/* ---- areas: adjustments for a part of the photo. An area is one or more masks, and
 * what is adjusted where they are. Its values are as the photo's, and only these count:
 *   Light without the tone mapping, where TT_CONTRAST is a contrast of its own; White
 *   balance; Presence; the tone curves; Color without black and white; the color
 *   curves; noise reduction and sharpening.
 * They start as tt_photo.start.
 *
 * Places and sizes are in the picture as the camera recorded it, before it is turned,
 * straightened or cropped, so a mask stays on what it was made for. The longer side of
 * that picture is 1; both start at 0 in its top left corner. places() tells where that is
 * in the photo as it is shown. */
#define TT_AREAS 16        // in one photo
#define TT_MASKS 8         // in one area

typedef enum tt_mask_kind {
  TT_BRUSH = 1, TT_LINEAR, TT_RADIAL, TT_SHAPE, TT_OBJECT, TT_COLOR_RANGE, TT_BRIGHTNESS_RANGE
} tt_mask_kind;

/* How a mask changes what those before it have selected. The first one always adds. */
typedef enum tt_mask_use { TT_ADD, TT_SUBTRACT, TT_INTERSECT } tt_mask_use;

typedef struct tt_mask {
  int32_t kind, use;
  bool inverted;
  /* TT_LINEAR            x, y where all is selected, x, y where nothing is any more
   * TT_RADIAL            x, y of the middle, its two radii, and by how many degrees the
   *                      first of them is turned to the right
   * TT_COLOR_RANGE       hue, chroma and lightness as tt_find_color() tells, 0 to 100 for
   *                      how far it reaches
   * TT_BRIGHTNESS_RANGE  from, to: 0 is black and 1 white, about as the photo looks */
  float values[8];
  /* TT_BRUSH: strokes, one after the other. Each is TT_STROKE numbers and then x, y of
   * every point: 1 if it takes away what was painted before it, else 0; its radius; its
   * softness and its strength, both 0 to 1; how many points.
   * TT_SHAPE: x, y of every corner.
   * TT_OBJECT: the clicks it was found with, as in tt_find_object(); only to go on from. */
  const float *numbers;
  int32_t count;           // of all numbers
  char object[TT_NAME];    // TT_OBJECT: the name that the engine has given it
} tt_mask;
#define TT_STROKE 5

typedef struct tt_area {
  int32_t id;              // 1 to TT_AREAS, no two the same. Lower ones work first
  bool on;
  char name[128];
  /* How soft its edge is, 0 to 100. The edge of a TT_RADIAL goes this far to its middle;
   * a TT_LINEAR has its own two places for that. */
  float feather;
  float opacity;           // 0 to 100
  bool inverted;
  int32_t mask_count;      // without any there is no area yet, even if it is inverted
  tt_mask masks[TT_MASKS];
  tt_adjust adjust;
} tt_area;

/* ---- retouching: spots that get the picture from somewhere else in the photo. They are done
 * one after the other, before all adjustments, so a later one sees what those before it did.
 * Places and sizes are as those of areas. */
#define TT_SPOTS 300       // in one photo

typedef enum tt_spot_kind {
  TT_HEAL = 1,             // only the texture, with the light and the color that is there
  TT_CLONE                 // as it is
} tt_spot_kind;

typedef struct tt_spot {
  int32_t kind;
  float size;              // from its middle to where it ends
  float feather;           // 0 to 100: how much of that is soft
  float opacity;           // 0 to 100
  float source[2];         // what comes to the first of the points
  int32_t count;           // 1: a round spot, or more: a line through them
  const float *points;     // x, y of each
} tt_spot;

typedef struct tt_retouch {
  bool on;
  int32_t count;
  const tt_spot *spots;
} tt_retouch;

/* Where the photo as it is shown comes from. at[row * TT_PLACES + column] is the place
 * that is that many steps from the left and from the top, where the last ones are the
 * photo's edges; in between it is even. */
#define TT_PLACES 33
typedef struct tt_places {
  int32_t photo;
  float width, height;     // of the picture as the camera recorded it; the longer one is 1
  float at[TT_PLACES * TT_PLACES][2];
} tt_places;

/* An area's mask over the whole photo as it is shown: 0 to 255 for each pixel. */
typedef struct tt_mask_picture {
  int32_t photo, area;
  uint64_t change;         // as in tt_frame
  bool small;              // for a list; else for tt_show_mask()
  const uint8_t *pixels;
  int32_t width, height;   // without space between the rows
} tt_mask_picture;

/* What a click says about an object, the third of its numbers. Two corners make a box that
 * the whole of it is in. */
typedef enum tt_click { TT_CLICK_OUT, TT_CLICK_IN, TT_CLICK_CORNER } tt_click;

/* The answer to tt_find_object(). */
typedef struct tt_object {
  int32_t photo;
  const char *name;        // for tt_mask; NULL if there is nothing
  const float *clicks;     // what the question was
  int32_t count;
  const char *problem;     // if the model could not be used
} tt_object;

/* A part of the adjustments: a tt_control, or one of these. */
#define TT_PART_CURVE(curve) (TT_CONTROLS + (int32_t)(curve))
#define TT_PART_POINT(number) (TT_PART_CURVE(TT_CURVES) + (int32_t)(number)) // what it does
#define TT_PART_RANGE(number) (TT_PART_POINT(TT_POINTS) + (int32_t)(number)) // and to which colors
#define TT_PART_LUT TT_PART_RANGE(TT_POINTS) // which one
#define TT_PART_FILM (TT_PART_LUT + 1)
#define TT_PART_PAPER (TT_PART_LUT + 2)
#define TT_PART_LENS (TT_PART_LUT + 3)
#define TT_PARTS (TT_PART_LUT + 4)

/* ---- Frame. The three numbers of the crop and its shape are a wish: what is kept is
 * the largest crop of that shape, up to the wished size, without any empty corners
 * after straightening and perspective, as close to the wished place as possible. So the
 * crop comes back when the photo is straightened back. Use the functions below to change
 * them. Any thread. */
typedef enum tt_crop_shape {
  TT_SHAPE_ORIGINAL, TT_SHAPE_ORIGINAL_SWAPPED, // as the photo, or that turned
  TT_SHAPE_FREE, TT_SHAPE_FIXED
} tt_crop_shape;
// how many times as long as wide a crop can be: in a small picture darktable never comes to
// an end with less than one row of pixels
enum { TT_LONGEST_SHAPE = 30 };

/* The photo as it lies in its file; from tt_photo. */
typedef struct tt_sheet {
  int32_t width, height;
  int32_t turned;          // how the camera was held
} tt_sheet;

/* The whole photo after it was straightened, with its empty corners, and what is kept
 * of it, both in pixels of the photo. */
typedef struct tt_outline {
  int32_t whole_width, whole_height;
  int32_t left, top, width, height;
  float corners[4][2];     // of the photo itself in the whole, from one to the next
} tt_outline;

void tt_outline_of(const tt_sheet *sheet, const tt_adjust *adjust, tt_outline *outline);
/* Drag a side, a corner (two sides), or with 0 the crop itself, by this many pixels of
 * the photo. from is how it was when the drag began. */
enum tt_handles { TT_LEFT = 1, TT_RIGHT = 2, TT_TOP = 4, TT_BOTTOM = 8 };
void tt_drag_crop(const tt_sheet *sheet, const tt_adjust *from, int32_t handle, float x, float y, tt_adjust *to);
/* Another shape for it. width and height are for a fixed one, as 3 and 2. */
void tt_shape_crop(const tt_sheet *sheet, tt_adjust *adjust, tt_crop_shape shape, float width, float height);
/* Portrait instead of landscape, and back. */
void tt_swap_crop(tt_adjust *adjust);
/* Turn the photo with everything in Frame, so that the same part of it is kept. */
typedef enum tt_turning { TT_TURN_LEFT, TT_TURN_RIGHT, TT_FLIP_ACROSS, TT_FLIP_DOWN } tt_turning;
void tt_turn(tt_adjust *adjust, tt_turning how);
/* What TT_STRAIGHTEN has to be for a line between these two places to be level, or
 * upright if it is closer to that. In pixels of the whole, as it is now. */
float tt_level(const tt_sheet *sheet, const tt_adjust *adjust, const float from[2], const float to[2]);

/* What is known about the lens of a photo. */
typedef enum tt_lens_state {
  TT_LENS_NOT_TOLD,        // the file does not say which one it was
  TT_LENS_UNKNOWN,         // it does, but there is no data for it
  TT_LENS_KNOWN,           // it is in the database
  TT_LENS_IN_FILE          // the camera has written into the file what to correct
} tt_lens_state;

/* A lens to choose if the file does not say which one it was. */
typedef struct tt_lens {
  const char *id;          // for tt_adjust
  const char *maker, *model;
  float shortest, longest; // mm; the same if it does not zoom
  bool adapter;            // it is not made for this camera's mount
} tt_lens;

/* The panels that adjustments belong to. */
typedef enum tt_panel {
  TT_PANEL_FRAME, TT_PANEL_WHITE_BALANCE, TT_PANEL_LIGHT, TT_PANEL_PRESENCE, TT_PANEL_TONE_CURVES,
  TT_PANEL_COLOR, TT_PANEL_COLOR_CURVES, TT_PANEL_POINT_COLOR, TT_PANEL_FINISH,
  TT_PANELS
} tt_panel;

/* A film, or a paper that films are printed on. */
typedef struct tt_stock {
  char id[TT_STOCK];       // never changes
  char name[TT_STOCK];     // as people know it, like "Kodak Portra 400"
  bool paper;
  bool slide;              // a film that is not printed, but seen as it is
  bool gray;               // black and white
} tt_stock;

/* What the engine has to say about one curve of the open photo. */
typedef struct tt_curve_photo {
  int32_t photo;
  int32_t area;            // whose curve, or 0 for the photo's own
  tt_curve curve;
  float from, to;          // the histogram's first and last x
  const float *histogram;  // how much of the photo or the area is at each of TT_CURVE_STEPS places
  // the whole photo, small, as it is where the curve works: each pixel's x on the
  // curve, or -1 where it has none, as gray has no hue
  const float *places;
  int32_t width, height;
} tt_curve_photo;
#define TT_CURVE_STEPS 1024

typedef struct tt_photo {
  int32_t id;              // in the library
  int32_t width, height;   // pixels in the file
  const char *camera;
  bool raw;                // others have no as shot, and no tone mapping at first
  bool monochrome;         // made by a camera without color: no white balance
  tt_sheet sheet;
  tt_lens_state lens;
  const char *lens_name;   // "" if it is not told
  float focal_length, aperture; // 0 if they are not told
  tt_adjust adjust;        // as it is now
  tt_adjust start;         // what the photo looks like without any changes
  const tt_area *areas;    // only valid during the call
  int32_t area_count;
  tt_retouch retouch;      // this too
} tt_photo;

/* What the user thinks of a photo. label: 0 none, 1 red, 2 yellow, 3 green,
 * 4 blue, 5 purple. */
typedef struct tt_marks {
  int32_t id;
  int32_t stars;           // 0 to 5
  int32_t label;
  bool rejected;           // does not change the stars
  bool removed;            // from the library; the file is still there
  const char *tags;        // one on each line, in order; valid until the program ends
  const char *version;     // what the user calls this version of the photo, or ""; valid as long
  int32_t stack;           // the id of the photo on top of its stack, or 0; see tt_stack()
} tt_marks;

/* A photo in the library. Numbers the file does not tell are 0. */
typedef struct tt_item {
  tt_marks marks;          // with its id
  const char *path;
  bool raw;                // needs tt_preview(); others are ordinary pictures
  int32_t orientation;     // 1 to 8, as in EXIF; previews still have to be turned
  int32_t width, height;   // pixels in the file, before turning
  int64_t taken;           // the camera's clock, as seconds since 1970 if it were UTC
  float exposure, aperture, iso, focal_length; // s, f-number, ISO, mm
  const char *camera, *lens; // "" if not known
  const char *maker;       // the part of camera before the model
  const char *original;    // the first name of a photo that was renamed, else ""
  const char *title, *description; // from inside the file
  bool edited;             // more than what the engine does by itself
  bool exported;
  int64_t imported;        // UTC, seconds since 1970; the same for a whole import
  int32_t version;         // 0 for the first of its file, see tt_new_versions()
  const char *place;       // the nearest town, or where on the globe if there is none; "" if not known
  const char *region, *country; // the state in the USA, else ""; two letters as in ISO 3166, or ""
  /* A JPEG or HEIF that the camera wrote together with a raw file which is in the library too: both have the same
   * folder, name and time. They are one photo, the raw file, so this one is not to be shown. */
  bool paired;
} tt_item;

/* One step of an import. item is set if a photo was added, problem if the file
 * could not be read; both if it was added but a part of the file is missing.
 * Neither if the photo was in the library already. Several steps with the same
 * numbers are about several versions of one photo that was brought back, or about a JPEG
 * or HEIF that has become paired. done and total count files. added and skipped count photos: a
 * paired one is in neither. */
typedef struct tt_import_step {
  const char *folder;
  int32_t done, total, added, skipped, failed;
  const tt_item *item;
  const char *problem_path, *problem;
  bool finished;           // the last step of this import
} tt_import_step;

/* A picture made by the engine, 8 bits, RGBX, turned the right way. */
typedef struct tt_thumbnail {
  int32_t id;
  bool full;               // asked for with tt_render_full()
  const void *pixels;      // NULL if it could not be made
  int32_t width, height;
  bool adobe_rgb;          // sRGB if not set
} tt_thumbnail;

/* How far tt_paste_look() or tt_restore_looks() is, after each photo. */
typedef struct tt_pasting {
  int32_t step;            // the number that they returned or got
  int32_t photo;           // the last one, or 0
  bool changed;            // whether it looks different now
  const tt_adjust *open;   // its adjustments if it is the open one, else NULL
  const char *problem;     // why it could not be done, or NULL
  int32_t done, total;
  int32_t photos_changed, failed;
  bool finished;           // the last call for this step; also after tt_stop_pasting()
} tt_pasting;

/* error is NULL when it worked. Strings are only valid during the call. */
typedef struct tt_callbacks {
  void (*started)(void *context, const char *error);
  void (*opened)(void *context, const tt_photo *photo, const char *error);
  void (*frame)(void *context, tt_frame *frame);   // yours: tt_frame_release()
  void (*saved)(void *context, const char *path, const char *error);
  void (*importing)(void *context, const tt_import_step *step);
  void (*thumbnail)(void *context, const tt_thumbnail *thumbnail);
  void (*unsaved)(void *context, int32_t id); // marks could not be stored
  // the photo's adjustments are in the library now; edited as in tt_item
  void (*adjusted)(void *context, int32_t id, bool edited, const char *error);
  // the answer to tt_find_upright(); found is false if there are too few lines to go by
  void (*upright)(void *context, int32_t id, bool found, float straighten, float vertical, float horizontal);
  // the answer to tt_find_white(); found is false if there is nothing to go by
  void (*white)(void *context, int32_t id, bool found, float temperature, float tint);
  // see tt_watch_curves(); only valid during the call
  void (*curve)(void *context, const tt_curve_photo *curve);
  // the answer to tt_find_color()
  void (*color)(void *context, int32_t id, bool found, float hue, float chroma, float lightness);
  // where the shown photo comes from; when it is opened and whenever that changes
  void (*places)(void *context, const tt_places *places);
  // see tt_show_mask() and tt_watch_masks(); only valid during the call
  void (*mask)(void *context, const tt_mask_picture *mask);
  // the answer to tt_find_object(); only valid during the call, on another thread than the rest
  void (*object)(void *context, const tt_object *object);
  // see tt_paste_look()
  void (*pasting)(void *context, const tt_pasting *pasting);
  // everything in it is only valid during the call, on another thread than the rest
  void (*scopes)(void *context, const tt_scopes *scopes);
} tt_callbacks;

/* All folders are required. The bridge refuses to start without them, so it
 * can never fall back to the settings of an installed darktable. */
typedef struct tt_config {
  const char *engine_dir;  // where the patched darktable is installed
  const char *config_dir;
  const char *cache_dir;
  const char *library;     // a file, or ":memory:"
  bool cpu_only;           // the GPU (OpenCL) is used unless this is set
  double drag_budget_ms;   // slower steps make a drag smaller; 0 for the default
  const char *const *options; // more darktable options, ends with NULL; may be NULL
} tt_config;

/* What to show. zoom 0 fits the whole photo into the size, 1 is 100 %.
 * The centre goes from 0 to 1 and only matters when zoomed in. */
typedef struct tt_view {
  int32_t width, height;   // in screen pixels
  float zoom;
  float center_x, center_y;
} tt_view;

/* Start the engine. One engine per process, and only once. */
tt_engine *tt_start(const tt_config *config, const tt_callbacks *callbacks, void *context);

/* Stop it, wait for its thread and free everything except frames still held. */
void tt_stop(tt_engine *engine);

void tt_open(tt_engine *engine, const char *path);
void tt_open_photo(tt_engine *engine, int32_t id); // one that is in the library
void tt_close(tt_engine *engine);
void tt_set_view(tt_engine *engine, const tt_view *view);

/* How much brighter than normal white the screen can go. 1 renders for a
 * normal screen, above 1 lets highlights use the extra range in photos where
 * TT_HDR is on. Only the view changes: exports stay as the photo's own settings
 * say. */
void tt_set_headroom(tt_engine *engine, float headroom);

/* Adjust the open photo. All values count, not only the ones that changed. Stored
 * by itself as soon as no drag is going on. Returns the change's number, or 0 if
 * this photo is not open. */
uint64_t tt_set_adjust(tt_engine *engine, int32_t photo, const tt_adjust *adjust);
/* The control the user will probably move next, see tt_focus(). */
void tt_focus_control(tt_engine *engine, int32_t part);
/* The same for the areas: all of them, not only what changed. The engine keeps copies. */
uint64_t tt_set_areas(tt_engine *engine, int32_t photo, const tt_area *areas, int32_t count);
/* And for what is retouched. */
uint64_t tt_set_retouch(tt_engine *engine, int32_t photo, const tt_retouch *retouch);
/* Where a spot could take its picture from: a place nearby that goes well with what is around
 * the spot and has nothing on it. size and the points, x and y of each, are pixels of this
 * frame. avoid: places and sizes, three numbers each, of what is retouched already. move gets
 * how far that place is from the spot; returns false if there is none in the frame. */
bool tt_suggest_source(const tt_frame *frame, float size, const float *points, int32_t count,
                       const float *avoid, int32_t avoid_count, float move[2]);
/* What object there is where somebody clicked in the open photo: a model for that runs on this
 * computer. clicks: x, y as in masks and a tt_click for each; count is that of all numbers.
 * Without any it only looks at the photo already, which takes a moment, and says when it is
 * done. New clicks before an answer replace the old ones. */
void tt_find_object(tt_engine *engine, const float *clicks, int32_t count);
/* Whether the model is there, see object-data.sh. */
bool tt_can_find_objects(tt_engine *engine);
/* As tt_focus_control(), for a control of this area. */
void tt_focus_area(tt_engine *engine, int32_t area, int32_t part);
/* Tell mask() about this area's mask, now and whenever it has changed, also during a
 * drag; -1 for none. */
void tt_show_mask(tt_engine *engine, int32_t area);
/* The same for small pictures of all areas' masks, but not during a drag. */
void tt_watch_masks(tt_engine *engine, bool watch);
/* Show the photo without the user's changes, without changing anything. Its frame stays. */
void tt_show_original(tt_engine *engine, bool original);
/* Show the whole photo as it is before the crop, see tt_outline_of(). */
void tt_show_whole(tt_engine *engine, bool whole);

/* ---- the look of many photos. A look is what was changed in a photo, as text, without
 * what is only for the view. free() it. It is empty if nothing was changed. */
char *tt_copy_look(tt_engine *engine, int32_t photo);
uint32_t tt_look_panels(const char *look); // that have changes, 1 << TT_PANEL_LIGHT and so on
/* Set these panels in photos to what they are in the look; those that have no changes in
 * it to what each photo started with, so that an empty one resets. All of it is one step.
 * Goes on by itself between other work and tells pasting(). Returns the step's number. */
int32_t tt_paste_look(tt_engine *engine, const int32_t *ids, int32_t count, const char *look, uint32_t panels);
/* End it after the photo it is at. What is done stays, and the step has only that. */
void tt_stop_pasting(tt_engine *engine);
/* Undo such a step, or with after do it again. The photos must be as it has left them. */
void tt_restore_looks(tt_engine *engine, int32_t step, bool after);
void tt_forget_looks(tt_engine *engine, int32_t step); // it will not be undone any more

/* A white balance that makes something neutral: the place at x, y, which go from
 * 0 to 1 over the whole photo as shown, or, if x is negative, what is probably
 * gray in the photo. The answer comes to white(). */
void tt_find_white(tt_engine *engine, float x, float y);
/* Look for lines in the open photo that should be upright or level. */
void tt_find_upright(tt_engine *engine);

/* Tell curve() about these curves now and whenever the photo has changed, but not
 * during a drag. One bit for each: 1 << TT_HUE_LUM. */
void tt_watch_curves(tt_engine *engine, uint32_t curves);
/* Whose curves these are: an area's, or the photo's own again for 0. */
void tt_watch_area_curves(tt_engine *engine, int32_t area);
/* The color at a place, for tt_point. The answer comes to color(). */
void tt_find_color(tt_engine *engine, float x, float y);
/* Show everything gray that this point color does not reach; -1 for none. */
void tt_show_range(tt_engine *engine, int32_t point);

/* A curve as the engine applies it, count values from one x to another. Any thread. */
void tt_curve_values(tt_curve curve, const tt_shape *shape, float softness,
                     float from, float to, int32_t count, float *y);
/* Between brightness as in a curve and light, where white is 1 in both. */
float tt_curve_to_light(float value);
float tt_curve_from_light(float light);
/* The color of a hue from 0 to 1 on a curve's axis, as sRGB. Any thread. */
void tt_hue_color(float hue, float lightness, float chroma, float rgb[3]);
/* A picked color as sRGB, and its name, as "Orange". Any thread. */
void tt_point_color(const tt_point *point, float rgb[3]);
const char *tt_color_name(const float rgb[3]);

/* What the engine's wheels do in a direction, as sRGB from 0 to 1. Any thread. */
void tt_wheel_color(float hue, float strength, float rgb[3]);
/* How bright the middle of TT_STEP_1 and the others is, 0 being the first one: in stops from
 * middle gray. Any thread. */
float tt_step_stops(int32_t step);
/* The light of a temperature and tint, as CIE 1931 x and y, and back. Any thread. */
void tt_white_to_xy(float temperature, float tint, float *x, float *y);
void tt_xy_to_white(float x, float y, float *temperature, float *tint);
/* A look from a .cube or .png file. The engine keeps a copy in its own folder and gives
 * it a name for tt_adjust, which ends with the file's own name after a "/". Returns
 * NULL, or in plain words why the file can't be used. Any thread. */
/* All lenses that there is data for and that fit this photo's camera, or by an adapter one
 * with a sensor of its size. Everything is only valid during the call of each. */
void tt_lenses(tt_engine *engine, int32_t photo, void (*each)(void *context, const tt_lens *lens), void *context);

const char *tt_add_lut(tt_engine *engine, const char *path, char name[TT_NAME]);
bool tt_has_lut(tt_engine *engine, const char *name); // or has the copy been deleted?
bool tt_lut(tt_engine *engine, int number, char name[TT_NAME]); // all there are, from 0 on

/* The films and papers that there is data for, from 0 on; first the films, then the
 * papers. NULL after the last one, and always if the data is not there. They stay
 * valid until tt_stop(); there are none before started() is called. */
const tt_stock *tt_film(tt_engine *engine, int number);
/* What this film is printed on if nothing else is chosen; NULL for slides. */
const tt_stock *tt_film_paper(tt_engine *engine, const char *film);
/* "exposure" for TT_EXPOSURE and so on, and which values it can have. */
const char *tt_control_name(tt_control control, float *lowest, float *highest);

/* Module and parameter names are darktable's own, e.g. "exposure","exposure".
 * Setting a parameter also turns the module on. Returns the change's number,
 * or 0 if there is no such parameter or no photo. */
uint64_t tt_set(tt_engine *engine, const char *module, const char *parameter, double value);
uint64_t tt_set_enabled(tt_engine *engine, const char *module, bool enabled);
bool tt_get(tt_engine *engine, const char *module, const char *parameter, double *value);

/* Which scopes to make, 0 for none. While something changes they are made from the
 * pictures that are shown, as fast as they can be. Once it is quiet they are made
 * from the picture that darktable's own scopes get, and are the same as those. */
void tt_set_scopes(tt_engine *engine, int32_t kinds);

/* The module the next changes will come from. The engine keeps what that
 * module needs in memory, so that its first step is as fast as the rest. */
void tt_focus(tt_engine *engine, const char *module);

/* Between these the engine may render at half or a third of the size to keep
 * up. After tt_drag_ended() the full size follows by itself. */
void tt_drag_began(tt_engine *engine);
void tt_drag_ended(tt_engine *engine);

/* Export at full size. The file name's ending picks the format. */
void tt_export(tt_engine *engine, const char *path);
/* Write the photo's settings as a darktable XMP file. */
void tt_save_settings(tt_engine *engine, const char *path);

/* ---- the library. Call these after started() came without an error. */

/* All photos, in no special order. Give them back with tt_items_free(). */
tt_item *tt_library(tt_engine *engine, int32_t *count);
void tt_items_free(tt_item *items, int32_t count);

/* Add the photos in a folder and the folders in it, where they are. They start
 * without marks. Imports asked for during an import follow after it. */
void tt_import(tt_engine *engine, const char *folder);
/* End all imports after the current photo. What was added stays. */
void tt_import_stop(tt_engine *engine);

/* What a file that is not in the library tells about its photo, as the library would have
 * it: raw, taken, camera, maker and lens. All else is empty. NULL if it can't be read. Give
 * it back with tt_items_free(). Runs right here, on any thread. */
tt_item *tt_look(const char *path);
/* Add one photo, such as a copy that was just made. original is the name it had before, and
 * imported is as in tt_item, so that several can be one import. Returns the photo with all
 * its versions and paired files, or NULL if it is there already or has a problem, which stays valid. Only
 * inside tt_between(). */
tt_item *tt_add(tt_engine *engine, const char *path, const char *original, int64_t imported, int32_t *count,
                const char **problem);

/* Marks count at once and are stored right after. These three return the new
 * marks of the photos that changed, to be freed with free(), or NULL if none
 * did. Each tt_mark() that changed something is one step for tt_undo(). */
typedef enum tt_mark_kind { TT_STARS, TT_LABEL, TT_REJECTED } tt_mark_kind;
tt_marks *tt_mark(tt_engine *engine, const int32_t *ids, int32_t count, tt_mark_kind kind,
                  int32_t value, int32_t *changed);
/* Give photos a tag or take it from them. A name has no line break and does not
 * start with "darktable|", which are the engine's own. */
tt_marks *tt_tag(tt_engine *engine, const int32_t *ids, int32_t count, const char *tag, bool on,
                 int32_t *changed);
/* Take photos out of the library, never from the disk. They are only marked as
 * removed, and gone for good at the next start. Importing them before that
 * brings them back as they were, with all versions that were removed together. */
tt_marks *tt_remove(tt_engine *engine, const int32_t *ids, int32_t count, int32_t *changed);
tt_marks *tt_undo(tt_engine *engine, int32_t *changed);
tt_marks *tt_redo(tt_engine *engine, int32_t *changed);

/* Put photos on stacks, take them off, or change which one is on top. stacks has one for each
 * photo: the id of the one on top, which has its own, or 0 for no stack. All are one step for
 * tt_undo(). If the one on top is removed from the library, the others keep its id, and it
 * still means the same stack. */
tt_marks *tt_stack(tt_engine *engine, const int32_t *ids, const int32_t *stacks, int32_t count, int32_t *changed);

/* ---- versions: photos in the library with the same file. Each has its own adjustments,
 * areas, spots, marks and tags; only the file and its name belong to all of them. */

/* Make one more version of each of these photos. It begins as the photo is now, but without
 * a name, and nothing of it is exported yet. All of them are one step for tt_undo(), like
 * photos that were removed. made() gets them on the library's thread, only valid during the
 * call; those that could not be stored are missing. False after tt_stop(), and then made()
 * is not called. */
bool tt_new_versions(tt_engine *engine, const int32_t *ids, int32_t count,
                     void (*made)(void *context, const tt_item *items, int32_t count), void *context);
/* Call a version something, or "" for nothing. A step for tt_undo(); returns the marks as
 * tt_mark() does. */
tt_marks *tt_name_version(tt_engine *engine, int32_t id, const char *name, int32_t *changed);

/* The camera's own picture inside a raw file, usually a JPEG: the smallest one
 * whose longer side has at least this many pixels, or else the largest. Free
 * data with free(). Runs right here, on any thread, several at a time. */
bool tt_preview(const char *path, int32_t at_least, void **data, size_t *length,
                int32_t *width, int32_t *height);

/* For photos without a usable preview: have the engine make a picture with at
 * least this many pixels on the longer side. It comes to thumbnail(). */
void tt_render_thumbnail(tt_engine *engine, int32_t id, int32_t at_least);

/* The same at full size, one after the other. Takes a second or so for each, so
 * these replace the ones asked for before that have not begun. */
void tt_render_full(tt_engine *engine, const int32_t *ids, int32_t count);

/* If the end of a raw file is missing, as after a copy that was interrupted.
 * Looks at the file's own list of its parts, which takes no time. Some kinds of
 * raw files do not tell; then it is false. Runs right here, on any thread. */
bool tt_is_cut_off(const char *path);

/* The endings of all files that can be photos, without the dot; ends with NULL. */
const char *const *tt_photo_endings(void);
/* If a folder with this name is shown as one document, such as a Photos library. What is in
 * there belongs to another program, and an import leaves it out. */
bool tt_is_document(const char *name);

/* ---- renaming. The bridge itself never changes a file in a photo folder. */

/* Do this between the library's other work, on its thread, so that nothing reads
 * a photo while its file gets another name. Comes back at once. What was asked
 * for before tt_stop() is still done. False if the library is not open; then
 * work is not called. */
bool tt_between(tt_engine *engine, void (*work)(void *context), void *context);

typedef struct tt_name {
  int32_t id;
  const char *name;        // with its ending, without a folder
} tt_name;

/* The photos' files have these names now, in the same folders. That goes for all
 * versions of a photo, whichever of them is given. All of them are stored or none. Marks, tags and pictures stay with the photos. Photos that are
 * not in the library any more do not matter. Only inside tt_between(). */
bool tt_set_names(tt_engine *engine, const tt_name *names, int32_t count);

/* ---- export. The files are made in a second process, see mac/Timor/ExportHelper.swift:
 * the app calls tt_freeze() and tt_set_exported(), the other one tt_deliver(). */

typedef enum tt_file_type { TT_JPEG, TT_TIFF, TT_PNG, TT_AVIF, TT_HEIF, TT_JPEG_XL, TT_FILE_TYPES } tt_file_type;
/* Heights and widths are those of the finished picture with its border; the photo's shape
 * stays as it is. A percentage is of the photo, and an even border comes on top. */
typedef enum tt_file_size { TT_FULL_SIZE, TT_LONG_EDGE, TT_SHORT_EDGE, TT_FIT_WITHIN, TT_PERCENT } tt_file_size;
/* TT_HDR_COLOR is Rec. 2020 with the PQ curve, where highlights go up to 1,000 nits and white
 * is at 203. Only AVIF, HEIF and JPEG XL can hold it, with 10 bits or more. */
typedef enum tt_file_color { TT_SRGB, TT_DISPLAY_P3, TT_ADOBE_RGB, TT_PROPHOTO_RGB, TT_HDR_COLOR, TT_FILE_COLORS } tt_file_color;
/* The same on all sides, or whatever it takes to give the picture a shape. */
typedef enum tt_border { TT_NO_BORDER, TT_EVEN_BORDER, TT_SHAPED_BORDER } tt_border;
/* Never darktable's list of what was done to the photo. */
typedef enum tt_metadata { TT_METADATA_ALL, TT_METADATA_COPYRIGHT, TT_METADATA_NONE } tt_metadata;

/* A watermark: sRGB, 8 bits, RGBA, with the colors multiplied by alpha, at a place in the
 * photo. The bridge calls free() for the pixels. */
typedef struct tt_stamp {
  void *pixels;            // NULL for none
  int32_t width, height, x, y;
} tt_stamp;

typedef struct tt_recipe {
  tt_file_type type;
  int32_t bits;            // for each color: 8 or 16; AVIF and HEIF 8, 10 or 12. JPEG has 8
  int32_t quality;         // 1 to 100, where 100 loses nothing except in JPEG. Not for TIFF and PNG
  tt_file_size size;
  int32_t width, height;   // the edges of TT_FIT_WITHIN; for one edge only width
  float percent;
  bool enlarge;            // photos that are smaller than that, too
  tt_border border;
  float border_width;      // in percent of the photo's short edge; the least there is on any side
  float shape_width, shape_height; // of TT_SHAPED_BORDER, as 4 and 5
  bool turn;               // both and TT_FIT_WITHIN's edges change places for photos that are wide
                           // when the shape is tall, or the other way round
  float border_color[3];   // sRGB, 0 to 1
  // makes the watermark for a photo of this size, on the engine's thread; NULL for none
  void (*watermark)(void *context, int32_t width, int32_t height, tt_stamp *stamp);
  void *watermark_context;
  tt_file_color color;
  tt_metadata metadata;
  bool location;           // where the photo was taken, with TT_METADATA_ALL
  const char *copyright;   // in place of the photo's own; NULL or "" keeps that
} tt_recipe;

/* Where the photo is in the finished picture, in pixels. */
typedef struct tt_layout {
  int32_t width, height;   // of the whole
  int32_t border;          // the least on any side
  double scale;            // what the photo's edges are multiplied with
} tt_layout;

/* How large the picture of a photo with this size becomes. Any thread. */
tt_layout tt_lay_out(const tt_recipe *recipe, int32_t width, int32_t height);

typedef struct tt_delivered {
  const char *path;
  const char *problem;     // NULL if the file is there
  int32_t width, height;   // its size
} tt_delivered;

/* Whether darktable was built with what this kind of file needs. After started(). */
bool tt_can_write(tt_engine *engine, tt_file_type type);

/* Keep the photos' edits, tags and marks as they are now, also those of the last moment:
 * ID.xmp for each photo in this folder, ID.edit with what only the bridge knows, and
 * ID.xmp.areas if there are areas, which belongs to the first one. done
 * is called on another thread, with how many could not be written, because the photo's file
 * is not there or the disk is full. False if the engine is not running; then done is not
 * called. */
bool tt_freeze(tt_engine *engine, const int32_t *ids, int32_t count, const char *folder,
               void (*done)(void *context, int32_t failed), void *context);
/* The library notes that the photo has been exported now. */
void tt_set_exported(tt_engine *engine, int32_t id);

/* Make a file from a photo and what tt_freeze() has written, or without edits if settings is
 * NULL. Replaces a file that is there. Everything is copied before this returns; done is
 * called on the engine's thread, one file after the other. For an engine with its library in
 * memory: the photo is taken out of the library afterwards. */
bool tt_deliver(tt_engine *engine, const char *photo, const char *settings, const tt_recipe *recipe,
                const char *path, void (*done)(void *context, const tt_delivered *result), void *context);

/* Wait until everything asked for so far is done. Not for the main thread. */
void tt_wait(tt_engine *engine);

tt_frame *tt_frame_retain(tt_frame *frame);
void tt_frame_release(tt_frame *frame);
/* The highest value of any colour, and the share of pixels above 1.0. */
void tt_frame_brightness(const tt_frame *frame, float *highest, double *share_above_white);
/* how much of it is too bright and too dark, from 0 to 1 */
void tt_frame_clipped(const tt_frame *frame, double *bright, double *dark);

#ifdef __cplusplus
}
#endif

#endif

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
 * The memory starts on a page and is a whole number of pages long, so Metal
 * can use it without a copy. Never changes; release it when done. */
typedef struct tt_frame {
  const void *pixels;
  size_t length;           // bytes, whole pages
  size_t bytes_per_row;
  int32_t width, height;
  int32_t shown_width, shown_height; // the size to show it at, larger if reduced
  bool reduced;            // rendered smaller to keep up with a drag
  float headroom;          // the brightest value the picture may contain
  uint64_t change;         // the newest change it includes, as tt_set() returned it
  double render_ms;        // time spent rendering and converting it
} tt_frame;

typedef struct tt_photo {
  int32_t width, height;   // pixels in the file
  const char *camera;
} tt_photo;

/* What the user thinks of a photo. label: 0 none, 1 red, 2 yellow, 3 green,
 * 4 blue, 5 purple. */
typedef struct tt_marks {
  int32_t id;
  int32_t stars;           // 0 to 5
  int32_t label;
  bool rejected;           // does not change the stars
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
} tt_item;

/* One step of an import. Exactly one of item and problem is set after a photo
 * was added or could not be read; neither if it was in the library already. */
typedef struct tt_import_step {
  const char *folder;
  int32_t done, total, added, skipped, failed;
  const tt_item *item;
  const char *problem_path, *problem;
  bool finished;           // the last step of this import
} tt_import_step;

/* A small picture made by the engine, 8 bits, RGBX, turned the right way. */
typedef struct tt_thumbnail {
  int32_t id;
  const void *pixels;      // NULL if it could not be made
  int32_t width, height;
  bool adobe_rgb;          // sRGB if not set
} tt_thumbnail;

/* error is NULL when it worked. Strings are only valid during the call. */
typedef struct tt_callbacks {
  void (*started)(void *context, const char *error);
  void (*opened)(void *context, const tt_photo *photo, const char *error);
  void (*frame)(void *context, tt_frame *frame);   // yours: tt_frame_release()
  void (*saved)(void *context, const char *path, const char *error);
  void (*importing)(void *context, const tt_import_step *step);
  void (*thumbnail)(void *context, const tt_thumbnail *thumbnail);
  void (*unsaved)(void *context, int32_t id); // marks could not be stored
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
void tt_set_view(tt_engine *engine, const tt_view *view);

/* How much brighter than normal white the screen can go. 1 renders for a
 * normal screen, above 1 lets highlights use the extra range. Only the view
 * changes: exports stay as the photo's own settings say. */
void tt_set_headroom(tt_engine *engine, float headroom);

/* Module and parameter names are darktable's own, e.g. "exposure","exposure".
 * Setting a parameter also turns the module on. Returns the change's number,
 * or 0 if there is no such parameter or no photo. */
uint64_t tt_set(tt_engine *engine, const char *module, const char *parameter, double value);
uint64_t tt_set_enabled(tt_engine *engine, const char *module, bool enabled);
bool tt_get(tt_engine *engine, const char *module, const char *parameter, double *value);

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

/* Marks count at once and are stored right after. These three return the new
 * marks of the photos that changed, to be freed with free(), or NULL if none
 * did. Each tt_mark() that changed something is one step for tt_undo(). */
typedef enum tt_mark_kind { TT_STARS, TT_LABEL, TT_REJECTED } tt_mark_kind;
tt_marks *tt_mark(tt_engine *engine, const int32_t *ids, int32_t count, tt_mark_kind kind,
                  int32_t value, int32_t *changed);
tt_marks *tt_undo(tt_engine *engine, int32_t *changed);
tt_marks *tt_redo(tt_engine *engine, int32_t *changed);

/* The camera's own picture inside a raw file, usually a JPEG: the smallest one
 * whose longer side has at least this many pixels, or else the largest. Free
 * data with free(). Runs right here, on any thread, several at a time. */
bool tt_preview(const char *path, int32_t at_least, void **data, size_t *length,
                int32_t *width, int32_t *height);

/* For photos without a usable preview: have the engine make a picture with at
 * least this many pixels on the longer side. It comes to thumbnail(). */
void tt_render_thumbnail(tt_engine *engine, int32_t id, int32_t at_least);

/* Wait until everything asked for so far is done. Not for the main thread. */
void tt_wait(tt_engine *engine);

tt_frame *tt_frame_retain(tt_frame *frame);
void tt_frame_release(tt_frame *frame);
/* The highest value of any colour, and the share of pixels above 1.0. */
void tt_frame_brightness(const tt_frame *frame, float *highest, double *share_above_white);

#ifdef __cplusplus
}
#endif

#endif

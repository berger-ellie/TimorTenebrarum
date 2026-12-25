/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* Between the bridge's own files; see timor_bridge.h for the interface. */

#ifndef TIMOR_LIBRARY_H
#define TIMOR_LIBRARY_H

#include "timor_bridge.h"

#include "common/image.h"

typedef struct library_t library_t;

library_t *library_of(tt_engine *engine);

/* The callbacks have to stay where they are. */
library_t *library_new(const tt_callbacks *callbacks, void *context);
void library_free(library_t *library);

/* After darktable has started, and before it is cleaned up. The first returns
 * what went wrong, or NULL. The second stores all marks and ends an import. */
const char *library_begin(library_t *library);
void library_end(library_t *library);
void library_wait(library_t *library);

/* The raw data of this photo stays in memory, because it is open for editing. */
void library_set_open(library_t *library, dt_imgid_t id);
/* Somebody adjusts a photo right now: pictures of others wait a moment, because
 * they need the same graphics processor. */
void library_rest(library_t *library);

/* Around several changes to the database that belong together. Both threads use
 * the same connection, so that one would end the other's transaction. */
void library_lock_database(void);
void library_unlock_database(void);

/* Around a picture that begins with all of the photo's pixels, as the graphics memory for all of its
 * steps at once would not fit: 1 before it, -1 after it. */
void bridge_large_picture(int more);

/* Around Single's picture of all the photo's pixels, which then gets the graphics processor first. */
void bridge_whole_photo(gboolean begins);

/* The photo's id. If it is not in the library yet it is added, without marks.
 * Photos with the same time belong to one import; 0 stands for now. */
dt_imgid_t library_add(library_t *library, const char *path, GTimeSpan time, gboolean *added,
                       const char **problem);

/* These are new versions of photos that were in the library before: one step for undo.
 * made() gets what the library has for them. Only inside tt_between(). */
void library_made(library_t *library, const int32_t *ids, int32_t count,
                  void (*made)(void *context, const tt_item *items, int32_t count), void *context);

/* If the last try to load the photo's picture data worked. */
gboolean library_loaded(dt_imgid_t id);

/* While darktable loads a photo it works on a copy of the photo's entry. At the
 * end it writes the whole copy back, and marks made meanwhile would be lost.
 * So call this after anything that loads a photo. */
void library_store_again(library_t *library, dt_imgid_t id);

#endif

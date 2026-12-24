/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* Between the bridge's own files; see timor_bridge.h for the interface. */

#ifndef TIMOR_DELIVER_H
#define TIMOR_DELIVER_H

#include "timor_bridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Do this on the engine's thread as soon as nobody waits for a picture. What was asked
 * for before tt_stop() is still done; false after that, and then work is not called. */
bool engine_between(tt_engine *engine, void (*work)(void *context), void *context);
/* The open photo's settings into the library. Only on the engine's thread. */
void engine_write_history(tt_engine *engine);

/* The color profiles that darktable does not have, where it looks for more when it starts. */
void deliver_profiles(const char *config_dir);

/* The part of a file's EXIF block that the recipe wants, for a picture of this size, to be
 * freed with free(), or NULL if nothing is left. */
uint8_t *metadata_filter(const uint8_t *exif, int length, const tt_recipe *recipe, int width, int height, int *left);
/* Takes out of a finished file what darktable has put there and the recipe does not want.
 * Returns what went wrong, or NULL. */
const char *metadata_finish(const char *path, const tt_recipe *recipe);

#ifdef __cplusplus
}
#endif

#endif

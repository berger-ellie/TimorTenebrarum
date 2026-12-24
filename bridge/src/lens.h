/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* What is known about lenses, and correcting them without being asked to. */

#ifndef TIMOR_LENS_H
#define TIMOR_LENS_H

#include "timor_bridge.h"

#include "develop/imageop.h"

/* Once darktable has started: from now on every raw file that comes to it for the first
 * time has its lens corrected, if there is anything known about it. */
void lens_begin(void);
void lens_end(void);

/* About the photo that darktable's module for lenses was made for. */
tt_lens_state lens_find(dt_iop_module_t *module, char name[TT_NAME]);

/* Correct this photo as if it was made with this lens (the id of a tt_lens) at this focal
 * length, or 0 for the one in the file. FALSE if nothing can be corrected; params may be
 * NULL to only find that out. */
gboolean lens_put(dt_iop_module_t *module, void *params, const char *chosen, float focal);

/* see tt_lenses() */
void lens_each(const dt_image_t *image, void (*each)(void *context, const tt_lens *lens), void *context);

#endif

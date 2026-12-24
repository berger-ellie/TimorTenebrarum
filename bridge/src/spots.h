/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* Healing and cloning: from the spots the user sees to darktable's retouch module, which
 * has shapes of its own for them. */

#ifndef TIMOR_SPOTS_H
#define TIMOR_SPOTS_H

#include "timor_bridge.h"

#include "develop/imageop.h"

/* A copy that owns everything, without what makes no sense. */
tt_retouch spots_copy(const tt_retouch *from);
void spots_clear(tt_retouch *retouch);
gboolean spots_same(const tt_retouch *a, const tt_retouch *b);

/* As lines of text, each after a new line, and from one of these: whether it was one. */
void spots_as_text(const tt_retouch *retouch, GString *text);
gboolean spots_from_line(const char *line, tt_retouch *retouch);

/* darktable's shapes for them, which get this number and those after it: first is the group
 * of all. width and height are the photo's, where the longer one is 1. */
GList *spots_forms(const tt_retouch *retouch, dt_mask_id_t first, float width, float height);
/* What the module is told about them; returns whether it has anything to do. */
gboolean spots_settings(const tt_retouch *retouch, dt_mask_id_t first, dt_iop_module_t *m, void *params);

#endif

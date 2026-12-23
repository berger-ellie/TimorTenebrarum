/*
    Timor bridge: histogram, waveform and vectorscope.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

#pragma once

#include "common/iop_profile.h"
#include "timor_bridge.h"

typedef struct scopes_t scopes_t;

/* The scopes have a thread of their own, so that they do not hold up a render. If
 * pictures come faster than they are done, only the newest counts. */
scopes_t *scopes_begin(void (*done)(void *context, const tt_scopes *scopes), void *context);
void scopes_end(scopes_t *s);

/* Which to make, of tt_scope_kinds; the last picture is done again if that changes. */
void scopes_choose(scopes_t *s, int kinds);

/* A picture of a whole photo. */
void scopes_show(scopes_t *s, const tt_frame *frame);

/* The same as darktable has it, 4 floats a pixel. */
void scopes_show_pixels(scopes_t *s, const float *pixels, int width, int height,
                        dt_colorspaces_color_profile_type_t profile, const tt_frame *about);

/* Forget the photo. */
void scopes_clear(scopes_t *s);

/* Until there is nothing more to do. */
void scopes_wait(scopes_t *s);

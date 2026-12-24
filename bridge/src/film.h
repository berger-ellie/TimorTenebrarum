/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* The films and print papers that the film simulation has data for. */

#ifndef TIMOR_FILM_H
#define TIMOR_FILM_H

#include "timor_bridge.h"

#include <glib.h>

/* Before anything asks GLib for the user's data folder: let darktable look for the
 * film data in this folder instead, under darktable/spektrafilm. */
void film_folder(const char *folder);

/* Once darktable has started. Without the data there are no films. */
void film_begin(void);
void film_end(void);

/* From 0 on, first the films and then the papers; NULL after the last one. */
const tt_stock *film_at(int number);
const tt_stock *film_find(const char *id, gboolean paper);
/* What a film is printed on if nothing else is chosen, or NULL. */
const tt_stock *film_paper(const tt_stock *film);

/* What the module stores to know a film or paper, and the data they are from. */
uint32_t film_number(const tt_stock *stock);
void film_data(uint32_t *pack, uint32_t *table);
/* The usual one of the times it can be developed for, or 0 if there is only one. */
float film_minutes(const tt_stock *stock);

/* How far around a part of a photo the module has to see to show it as in the whole photo, in
 * pixels. The film is that many millimeters wide, and the whole photo that many pixels. */
int film_around(float film, gboolean mist, float side);

#endif

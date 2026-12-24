/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* Names for where photos were taken. */

#ifndef TIMOR_PLACES_H
#define TIMOR_PLACES_H

/* All of them stay valid until the program ends. */
typedef struct place_t
{
  const char *name;    // of a town, or something like "61° N, 3° E" if there is none
  const char *region;  // the state in the USA, else ""
  const char *country; // two letters, or ""
} place_t;

/* Where places.txt is, see place-data.sh. It is read when somebody asks for the first place. */
void places_folder(const char *folder);

/* The town that this is in or near, in degrees. On any thread. */
place_t places_near(double latitude, double longitude);

#endif

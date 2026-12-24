/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* Between the bridge's own files; see timor_bridge.h for the interface. */

#ifndef TIMOR_FACTS_H
#define TIMOR_FACTS_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* When and with what a photo was taken, as darktable reads it when the photo is added. */
typedef struct camera_facts_t
{
  int64_t taken; // as in tt_item
  char maker[64], model[64]; // as the camera writes them
  char lens[128];
} camera_facts_t;

/* What the file does not tell is "". False if it can't be read. */
bool camera_facts(const char *path, camera_facts_t *facts);

#ifdef __cplusplus
}
#endif

#endif

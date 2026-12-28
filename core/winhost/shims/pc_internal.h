/* Private helpers shared by the shim sources. Not part of the public ABI. */
#ifndef PC_INTERNAL_H
#define PC_INTERNAL_H

#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif

#include <windows.h>

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "pc_status.h"

/* Zeroed allocation on the process heap, released with pc_free(). */
void *pc_internal_alloc(size_t size);

static inline void pc_internal_set_error(uint32_t *os_error, uint32_t value)
{
    if (os_error != NULL) {
        *os_error = value;
    }
}

/* Strict UTF-8 conversion: malformed input is PC_ERR_INVALID_ARG. */
pc_status pc_internal_utf8_to_wide(const char *utf8, wchar_t **out_wide);

/*
 * Converts to an absolute path. With `extended`, adds the \\?\ prefix so that paths longer
 * than MAX_PATH work with file APIs. CreateProcess and Media Foundation need the plain form.
 */
pc_status pc_internal_full_path(const char *utf8, bool extended, wchar_t **out_path,
                                uint32_t *os_error);

#endif

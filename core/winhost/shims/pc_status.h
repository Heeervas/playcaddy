/*
 * Status codes shared by every PlayCaddy Windows shim.
 *
 * ABI conventions for all shims:
 *  - Functions that can fail return pc_status. Zero is success, negative is an error.
 *  - A trailing `uint32_t *os_error` (nullable) receives the raw Win32 error or HRESULT, or 0.
 *  - Strings are NUL-terminated UTF-8. Structs are passed by pointer, never by value.
 *  - Zero-initialised option structs select the safe defaults.
 *  - Output parameters are reset before any work, so they are valid to read after a failure.
 */
#ifndef PC_STATUS_H
#define PC_STATUS_H

#include <stdint.h>

typedef int32_t pc_status;

enum {
    PC_OK = 0,
    PC_END_OF_STREAM = 1, /* Not an error: the pipe or video has no more data. */

    PC_ERR_INVALID_ARG = -1,
    PC_ERR_OUT_OF_MEMORY = -2,
    PC_ERR_OS = -3, /* Unclassified; see os_error. */
    PC_ERR_TIMEOUT = -4,
    PC_ERR_NETWORK = -5,
    PC_ERR_TLS = -6,
    PC_ERR_TOO_LARGE = -7,
    PC_ERR_NOT_FOUND = -8,
    PC_ERR_ALREADY_EXISTS = -9,
    PC_ERR_CROSS_VOLUME = -10,
    PC_ERR_UNSUPPORTED = -11,
    PC_ERR_CODEC_MISSING = -12,
    PC_ERR_DEVICE_LOST = -13,
    PC_ERR_BUSY = -14,
    PC_ERR_CLOSED = -15,
    PC_ERR_DENIED = -16 /* Refused by a shim security policy, not by Windows. */
};

#endif

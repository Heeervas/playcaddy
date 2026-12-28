/*
 * The shims pass structs that hold pointers. This file flattens them to plain buffers and numbers
 * for Blood, so host.blood needs no unsafe code. Strings arrive with their final NUL; a worker is
 * its pointer as a number, and 0 is never one. Results go to `out`; the return value is a pc_status.
 */
#include "../../shims/windows/platform/win_platform.c"

#define MAX_ARGUMENTS 256

static pc_worker *worker_of(uint64_t id)
{
    return (pc_worker *)(uintptr_t)id;
}

/* `arguments` is every argument with its NUL, one after another. out: worker, pid, ui limits, error. */
int32_t pc_host_spawn(const uint8_t *exe, const uint8_t *arguments, size_t arguments_size,
                      const uint8_t *directory, uint64_t memory_limit, uint32_t require_ui_limits,
                      uint64_t *out)
{
    const char *list[MAX_ARGUMENTS];
    size_t count = 0;
    for (size_t at = 0; at < arguments_size; at += strlen((const char *)arguments + at) + 1) {
        if (count == MAX_ARGUMENTS) {
            return PC_ERR_INVALID_ARG;
        }
        list[count++] = (const char *)arguments + at;
    }
    pc_worker_options options = {0};
    options.exe_path = (const char *)exe;
    options.arguments = list;
    options.argument_count = count;
    options.working_directory = directory[0] != '\0' ? (const char *)directory : NULL;
    options.memory_limit_bytes = memory_limit;
    options.require_ui_limits = require_ui_limits != 0;

    pc_worker *worker = NULL;
    pc_worker_info info;
    uint32_t os_error = 0;
    pc_status status = pc_worker_spawn(&options, &worker, &info, &os_error);
    if (status == PC_OK) {
        /* A worker that stops reading must never block the thread that has to stop it. */
        DWORD mode = PIPE_READMODE_BYTE | PIPE_NOWAIT;
        if (!SetNamedPipeHandleState(info.stdin_write, &mode, NULL, NULL)) {
            status = fail_with(&os_error, GetLastError());
            pc_worker_close(worker);
            worker = NULL;
        }
    }
    out[0] = (uint64_t)(uintptr_t)worker;
    out[1] = info.process_id;
    out[2] = info.ui_limits_applied;
    out[3] = os_error;
    return status;
}

/* out: running, exit code, error. */
int32_t pc_host_poll(uint64_t worker, uint32_t wait_ms, uint64_t *out)
{
    bool running = false;
    uint32_t code = 0;
    uint32_t os_error = 0;
    pc_status status = pc_worker_poll(worker_of(worker), wait_ms, &running, &code, &os_error);
    out[0] = running;
    out[1] = code;
    out[2] = os_error;
    return status;
}

/* out: bytes read, error. */
int32_t pc_host_read(uint64_t worker, uint32_t stream, uint8_t *buffer, size_t capacity, uint64_t *out)
{
    uint32_t received = 0;
    uint32_t os_error = 0;
    pc_status status = pc_worker_read(worker_of(worker), (pc_worker_stream)stream, buffer,
                                      (uint32_t)capacity, &received, &os_error);
    out[0] = received;
    out[1] = os_error;
    return status;
}

/* Hands over as much as the pipe takes now, perhaps nothing. out: bytes taken, error. */
int32_t pc_host_offer(uint64_t worker, const uint8_t *data, size_t size, uint64_t *out)
{
    uint32_t os_error = 0;
    DWORD written = 0;
    pc_status status = PC_OK;
    HANDLE pipe = worker_of(worker)->stdin_write;
    out[0] = 0;
    if (pipe == NULL) {
        out[1] = 0;
        return PC_ERR_CLOSED;
    }
    /* In small pieces: a pipe without room for a whole block may take nothing of it. */
    while (out[0] < size) {
        size_t left = size - (size_t)out[0];
        if (!WriteFile(pipe, data + out[0], left < 4096 ? (DWORD)left : 4096, &written, NULL)) {
            status = fail_with(&os_error, GetLastError());
            break;
        }
        if (written == 0) {
            break;
        }
        out[0] += written;
    }
    out[1] = os_error;
    return status;
}

void pc_host_close_stdin(uint64_t worker)
{
    pc_worker_close_stdin(worker_of(worker));
}

/* out: error. */
int32_t pc_host_kill(uint64_t worker, uint32_t exit_code, uint64_t *out)
{
    uint32_t os_error = 0;
    pc_status status = pc_worker_kill(worker_of(worker), exit_code, &os_error);
    out[0] = os_error;
    return status;
}

void pc_host_close(uint64_t worker)
{
    pc_worker_close(worker_of(worker));
}

"""Pin a broker-identified game process. No window, hooks or debug privileges."""

import ctypes as c
import ntpath
import os
from ctypes import wintypes as w

QUERY = 0x1000  # PROCESS_QUERY_LIMITED_INFORMATION
CONTROL = QUERY | 0x0800 | 0x100000  # SUSPEND_RESUME | SYNCHRONIZE


def allowed_image(path, expected, windows_dir):
    path = ntpath.normcase(path)
    return (path == ntpath.normcase(expected) and path.endswith('.exe')
            and ntpath.basename(path) != 'playcaddy.exe'
            and not path.startswith(ntpath.normcase(windows_dir) + '\\'))


def checked(ok):
    if not ok:
        raise OSError('Process check failed')


def image(kernel, handle):
    buf = c.create_unicode_buffer(32768)
    length = w.DWORD(len(buf))
    checked(kernel.QueryFullProcessImageNameW(handle, 0, buf, c.byref(length)))
    return buf.value


def user_sid(kernel, handle):
    security = c.WinDLL('advapi32')
    token = w.HANDLE()
    checked(security.OpenProcessToken(handle, 8, c.byref(token)))  # TOKEN_QUERY
    try:
        data = c.create_string_buffer(256)  # TOKEN_USER plus one SID (max 68 bytes)
        size = w.DWORD()
        checked(security.GetTokenInformation(token, 1, data, len(data), c.byref(size)))
        sid = c.c_void_p.from_buffer(data)
        return c.string_at(sid, security.GetLengthSid(sid))
    finally:
        kernel.CloseHandle(token)


def verify(kernel, game, registration):
    parent = w.HANDLE(kernel.OpenProcess(QUERY, False, os.getppid()))
    checked(parent)
    try:
        checked(ntpath.basename(image(kernel, parent)).lower() == 'playcaddy.exe')
        checked(user_sid(kernel, game) == user_sid(kernel, parent))
    finally:
        kernel.CloseHandle(parent)
    critical = w.BOOL()
    checked(kernel.IsProcessCritical(game, c.byref(critical)))
    checked(not critical.value)
    windows_dir = c.create_unicode_buffer(32768)
    checked(0 < kernel.GetWindowsDirectoryW(windows_dir, len(windows_dir)) < len(windows_dir))
    checked(allowed_image(image(kernel, game), registration['image_path'], windows_dir.value))
    times = (c.c_uint64 * 4)()
    checked(kernel.GetProcessTimes(game, *(c.byref(times, i * 8) for i in range(4))))
    checked(str(times[0]) == registration['created_100ns'])


class GameProcess:
    def __init__(self, registration):
        if os.name != 'nt':
            raise OSError('Windows required')
        self.kernel = c.WinDLL('kernel32')
        self.kernel.OpenProcess.restype = w.HANDLE
        self.nt = c.WinDLL('ntdll')
        self.handle = w.HANDLE(self.kernel.OpenProcess(CONTROL, False, w.DWORD(registration['pid'])))
        checked(self.handle)
        try:
            verify(self.kernel, self.handle, registration)
            checked(self.alive())
        except BaseException:
            self.close()
            raise

    def alive(self):
        state = self.kernel.WaitForSingleObject(self.handle, 0)
        checked(state in (0, 258))
        return state == 258  # WAIT_TIMEOUT

    def suspend(self):
        checked(self.alive() and self.nt.NtSuspendProcess(self.handle) == 0)

    def resume(self):
        if self.alive():
            checked(self.nt.NtResumeProcess(self.handle) == 0)

    def close(self):
        checked(self.kernel.CloseHandle(self.handle))

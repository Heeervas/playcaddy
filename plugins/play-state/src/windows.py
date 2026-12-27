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
            and not path.startswith(ntpath.normcase(windows_dir).rstrip('\\') + '\\'))


def bind(function, result, *args):
    function.argtypes = args
    function.restype = result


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
    bind(security.OpenProcessToken, w.BOOL, w.HANDLE, w.DWORD, w.PHANDLE)
    bind(security.GetTokenInformation, w.BOOL, w.HANDLE, c.c_int, w.LPVOID, w.DWORD, w.LPDWORD)
    bind(security.GetLengthSid, w.DWORD, w.LPVOID)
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
    parent = w.HANDLE(kernel.OpenProcess(QUERY, False, w.DWORD(os.getppid())))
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
    created = w.FILETIME()
    checked(kernel.GetProcessTimes(game, c.byref(created), c.byref(w.FILETIME()),
                                   c.byref(w.FILETIME()), c.byref(w.FILETIME())))
    ticks = (created.dwHighDateTime << 32) | created.dwLowDateTime
    checked(str(ticks) == registration['created_100ns'])


class GameProcess:
    def __init__(self, registration):
        if os.name != 'nt':
            raise OSError('Windows required')
        self.kernel = c.WinDLL('kernel32')
        bind(self.kernel.OpenProcess, w.HANDLE, w.DWORD, w.BOOL, w.DWORD)
        bind(self.kernel.CloseHandle, w.BOOL, w.HANDLE)
        bind(self.kernel.QueryFullProcessImageNameW, w.BOOL, w.HANDLE, w.DWORD, w.LPWSTR, w.LPDWORD)
        bind(self.kernel.IsProcessCritical, w.BOOL, w.HANDLE, w.PBOOL)
        bind(self.kernel.GetWindowsDirectoryW, w.UINT, w.LPWSTR, w.UINT)
        bind(self.kernel.GetProcessTimes, w.BOOL, w.HANDLE, *([w.LPFILETIME] * 4))
        bind(self.kernel.WaitForSingleObject, w.DWORD, w.HANDLE, w.DWORD)
        self.nt = c.WinDLL('ntdll')
        bind(self.nt.NtSuspendProcess, w.LONG, w.HANDLE)
        bind(self.nt.NtResumeProcess, w.LONG, w.HANDLE)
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

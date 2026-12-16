"""Restrict the kernel's named pipe before it accepts authenticated requests."""

import ctypes as ct
from ctypes import wintypes as wt
import sys


def restrict_pipe(name, server_pid):
    kernel = ct.WinDLL("kernel32", use_last_error=True)
    security = ct.WinDLL("advapi32", use_last_error=True)
    pointer = ct.c_void_p
    dword = wt.DWORD

    def function(dll, name, result, *args):
        fn = getattr(dll, name)
        fn.argtypes = args
        fn.restype = result
        return fn

    def check(ok):
        if not ok:
            raise ct.WinError(ct.get_last_error())

    open_pipe = function(kernel, "CreateFileW", wt.HANDLE, wt.LPCWSTR, dword,
                         dword, pointer, dword, dword, wt.HANDLE)
    close = function(kernel, "CloseHandle", wt.BOOL, wt.HANDLE)
    free = function(kernel, "LocalFree", pointer, pointer)
    get_pid = function(kernel, "GetNamedPipeServerProcessId", wt.BOOL, wt.HANDLE, pointer)
    get_token = function(security, "GetTokenInformation", wt.BOOL, wt.HANDLE,
                         dword, pointer, dword, pointer)
    sid_string = function(security, "ConvertSidToStringSidW", wt.BOOL, pointer, pointer)
    descriptor = function(security, "ConvertStringSecurityDescriptorToSecurityDescriptorW",
                          wt.BOOL, wt.LPCWSTR, dword, pointer, pointer)
    set_security = function(security, "SetKernelObjectSecurity", wt.BOOL, wt.HANDLE, dword, pointer)
    # WRITE_DAC + SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION. Never impersonate.
    handle = open_pipe(name, 0x40000, 0, None, 3, 0x110000, None)
    check(handle != wt.HANDLE(-1).value)
    sid = wt.LPWSTR()
    sd = pointer()
    try:
        pid = dword()
        check(get_pid(handle, ct.byref(pid)))
        if pid.value != server_pid:
            raise RuntimeError("Unexpected desktop pipe owner")
        # GetCurrentProcessToken pseudo-handle, TokenUser. The first field is PSID.
        needed = dword()
        get_token(-4, 1, None, 0, ct.byref(needed))
        check(needed.value)
        user = ct.create_string_buffer(needed.value)
        check(get_token(-4, 1, user, needed, ct.byref(needed)))
        check(sid_string(pointer.from_buffer(user), ct.byref(sid)))
        # 同一个账号经网络登录也不应有权打开桌面管道。
        acl = f"D:P(D;;GA;;;NU)(A;;GA;;;{sid.value})"
        check(descriptor(acl, 1, ct.byref(sd), None))
        check(set_security(handle, 4, sd))  # DACL_SECURITY_INFORMATION
    finally:
        if sd:
            free(sd)
        if sid:
            free(sid)
        close(handle)


if __name__ == "__main__":
    restrict_pipe(sys.stdin.readline().strip(), int(sys.argv[1]))

"""只读 Windows 进程令牌完整性等级，输出不含账户或路径。"""
import json
import os
import sys


def classify(rid):
    if rid < 0x2000:
        return 'low'
    if rid < 0x3000:
        return 'medium'
    if rid < 0x4000:
        return 'high'
    return 'system'


def integrity(pid):
    if os.name != 'nt' or not 0 < pid < 2**32:
        return 'unknown'
    import ctypes as c
    from ctypes import wintypes as w
    kernel = c.WinDLL('kernel32')
    security = c.WinDLL('advapi32')
    kernel.OpenProcess.argtypes = [w.DWORD, w.BOOL, w.DWORD]
    kernel.OpenProcess.restype = w.HANDLE
    kernel.CloseHandle.argtypes = [w.HANDLE]
    security.OpenProcessToken.argtypes = [w.HANDLE, w.DWORD, c.POINTER(w.HANDLE)]
    security.GetTokenInformation.argtypes = [w.HANDLE, c.c_int, w.LPVOID, w.DWORD, c.POINTER(w.DWORD)]
    security.IsValidSid.argtypes = [w.LPVOID]
    security.GetSidSubAuthorityCount.argtypes = [w.LPVOID]
    security.GetSidSubAuthorityCount.restype = c.POINTER(c.c_ubyte)
    security.GetSidSubAuthority.argtypes = [w.LPVOID, w.DWORD]
    security.GetSidSubAuthority.restype = c.POINTER(w.DWORD)
    process = kernel.OpenProcess(0x1000, False, pid)  # PROCESS_QUERY_LIMITED_INFORMATION
    if not process:
        return 'unknown'
    token = w.HANDLE()
    try:
        if not security.OpenProcessToken(process, 0x0008, c.byref(token)):  # TOKEN_QUERY
            return 'unknown'
        size = w.DWORD()
        security.GetTokenInformation(token, 25, None, 0, c.byref(size))  # TokenIntegrityLevel
        if not c.sizeof(c.c_void_p) <= size.value <= 4096:
            return 'unknown'
        label = c.create_string_buffer(size.value)
        if not security.GetTokenInformation(token, 25, label, len(label), c.byref(size)):
            return 'unknown'
        sid = c.c_void_p.from_buffer(label).value
        if not sid or not security.IsValidSid(sid):
            return 'unknown'
        count = security.GetSidSubAuthorityCount(sid)[0]
        return classify(security.GetSidSubAuthority(sid, count - 1)[0]) if count else 'unknown'
    finally:
        if token.value:
            kernel.CloseHandle(token)
        kernel.CloseHandle(process)


def bridge_integrity(wechat_pid=0):
    """只比较当前 Python 与已核验的微信进程，不能用启动器权限推断桥接权限。"""
    levels = ('low', 'medium', 'high', 'system')

    def read(pid):
        if type(pid) is not int or not 0 < pid < 2**32:
            return 'unknown'
        try:
            return integrity(pid)
        except (OSError, ValueError, AttributeError):
            return 'unknown'

    bridge = read(os.getpid())
    wechat = read(wechat_pid)
    return {
        'bridge_integrity': bridge,
        'wechat_integrity': wechat,
        'permission_mismatch': (bridge in levels and wechat in levels
                                and levels.index(bridge) < levels.index(wechat)),
    }


if __name__ == '__main__':
    child = int(sys.argv[1]) if len(sys.argv) == 2 and sys.argv[1].isdigit() else 0
    print(json.dumps({'launcher': integrity(os.getppid()), 'kernel': integrity(child)}))

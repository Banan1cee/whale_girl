"""只读检查登录窗口和会话控件。--probe 兼容旧命令，--all 补充环境信息。"""
import argparse
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "bridge"))
from ffmpeg_runtime import find_ffmpeg
from process_integrity import bridge_integrity
from uia_boot import account_window_candidates, confirmed_main_windows, tree_state


def _candidates(expected_pid):
    import psutil
    import win32gui
    import win32process

    handles = []

    def collect(hwnd, _):
        handles.append(hwnd)
        return True

    win32gui.EnumWindows(collect, None)
    pending = set()
    windows = account_window_candidates(win32gui, win32process, handles, pending)
    matches = []
    for hwnd, pid in windows:
        if expected_pid is not None and pid != expected_pid:
            continue
        # 读不到归属时保留失败，不能跳过后把另一个客户端当成唯一窗口。
        if not pid:
            raise RuntimeError('unknown pid')
        if psutil.Process(pid).name().casefold() in ('weixin.exe', 'wechat.exe'):
            matches.append((hwnd, pid))
    # 未指定进程且疑似多开时不能打开任一账号的控件树。
    if pending.intersection(matches) and len({pid for _, pid in matches}) == 1:
        if not bridge_integrity(matches[0][1])['permission_mismatch']:
            return confirmed_main_windows(win32gui, matches, pending)
    return matches


def _details(pid):
    print("安装路径含非 ASCII 字符", "是" if not ROOT.isascii() else "否")
    print("ffmpeg", "可用" if find_ffmpeg(ROOT) else "未找到")
    # 仅显式 --all 时显示版本信息。版本表命中不能证明聊天控件当前可读。
    try:
        import psutil
        import win32api
        from wechatauto.accessibility import QACCESSIBLE_ACTIVE_RVA_BY_VERSION
        info = win32api.GetFileVersionInfo(psutil.Process(pid).exe(), "\\")
        hi, lo = info['FileVersionMS'], info['FileVersionLS']
        version = "%d.%d.%d.%d" % (hi >> 16, hi & 65535, lo >> 16, lo & 65535)
        print("微信程序版本", version, "已收录" if version in QACCESSIBLE_ACTIVE_RVA_BY_VERSION else "版本表未收录")
    except Exception:
        print("微信程序版本未知")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--wechat-pid', type=int)
    parser.add_argument('--all', action='store_true')
    parser.add_argument('--probe', action='store_true', help='兼容旧命令，同样只读')
    options = parser.parse_args()
    expected = options.wechat_pid
    if expected is not None and not 0 < expected < 2**32:
        print("微信进程编号无效，请重新确认账号。")
        return 2
    try:
        # Windows 更新后类型库时间戳会变。只在本进程生成包装，避免改写安装包。
        import comtypes.client
        comtypes.client.gen_dir = None
        windows = _candidates(expected)
        if not windows:
            print("未找到对应的微信主窗口。请打开微信聊天列表，确认登录的账号后重试。")
            return 2
        if len(windows) != 1:
            print("检测到多个可能的微信主窗口。请在「微信桥接」确认账号和窗口后重试。")
            return 2
        hwnd, pid = windows[0]
        if options.all:
            _details(pid)
        levels = bridge_integrity(pid)
        if levels['permission_mismatch']:
            print("自检进程权限低于微信。请用相同的普通权限重新打开微信和鲸鲸。")
            return 3
        state = tree_state(hwnd, timeout=2, expected_pid=pid, strict=True, account_window=True)
        # 微信重开或切换账号时，忽略已经过期的诊断结果。
        if _candidates(expected) != windows:
            print("检查期间微信窗口发生变化，请确认账号后重试。")
            return 2
    except ImportError:
        print("缺少 Windows 自动化依赖，请修复鲸鲸内置运行库。")
        return 1
    except Exception:
        print("无法核实微信窗口或读取控件，请确认微信已登录且权限一致后重试。")
        return 1

    if state == 'ok':
        target = "已选微信进程" if expected else "唯一微信窗口（未核对账号）"
        print(target + "的会话列表或聊天页可读。自检未发送消息，不能确认送达。")
        return 0
    if levels['bridge_integrity'] == 'low':
        print("自检进程以低完整性运行，可能读不到微信控件。请在正常的 Windows 桌面会话中重新启动鲸鲸。")
    elif state == 'login':
        print("微信停在登录界面，请完成登录后重试。")
    elif state in ('shell', 'window_only'):
        import win32gui
        try:
            where = ("已最小化" if win32gui.IsIconic(hwnd) else
                     "已隐藏到托盘" if not win32gui.IsWindowVisible(hwnd) else "已打开")
        except Exception:
            where = "状态已变化"
        detail = "只读到两个面板，未发现会话列表或聊天页" if state == 'window_only' else "暂时读不到聊天控件"
        print(f"微信主窗口{where}，{detail}。请展开微信，点开一个会话后重试。")
    else:
        print("暂时读不到微信控件。请检查微信是否响应，以及诊断页中的进程权限。")
    return 1


if __name__ == "__main__":
    sys.exit(main())

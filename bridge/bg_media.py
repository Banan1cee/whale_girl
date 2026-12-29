"""Windows 微信后台媒体操作。只对已绑定的窗口发消息。"""
from contextlib import contextmanager
import re
import time

try:
    import bg_sender as bg
except ImportError:
    from . import bg_sender as bg


def tray_icon(nodes):
    hits = [n for n in nodes if n.AutomationId == 'NotifyItemIcon'
            and n.Name.strip() in ('微信', 'WeChat', 'Weixin') and not n.IsOffscreen]
    if len(hits) > 1:
        raise ValueError('托盘存在多个微信图标')
    return hits[0] if hits else None


def taskbar_button(nodes):
    aliases = ('微信', 'WeChat', 'Weixin')
    hits = []
    for node in nodes:
        if (getattr(node, 'ClassName', '') != 'Taskbar.TaskListButtonAutomationPeer'
                or not str(getattr(node, 'AutomationId', '')).startswith('Appid:')
                or getattr(node, 'IsOffscreen', True)):
            continue
        name = str(getattr(node, 'Name', '') or '').strip()
        if any(name == alias or name.startswith(alias + ' -') or name.startswith(alias + ' —')
               for alias in aliases):
            hits.append(node)
    if len(hits) > 1:
        raise ValueError('任务栏存在多个微信窗口组')
    if hits:
        match = re.search(r'[-—]\s*(\d+)\s*(?:个)?窗口', str(hits[0].Name))
        if match and int(match.group(1)) != 1:
            raise ValueError('微信任务栏组包含多个窗口')
    return hits[0] if hits else None


def minimize_after_tray_wake(gui, hwnd, attempts=150, pause=0.01, stable_samples=10):
    """Release a tray-woken window from foreground without reactivating peers."""
    stable = 0
    for _ in range(attempts):
        visible = bool(gui.IsWindowVisible(hwnd))
        iconic = bool(gui.IsIconic(hwnd))
        if visible and not iconic:
            gui.ShowWindow(hwnd, 6)  # SW_MINIMIZE
            stable = 0
        elif visible and iconic and gui.GetForegroundWindow() != hwnd:
            stable += 1
            if stable >= stable_samples:
                return True
        else:
            stable = 0
        time.sleep(pause)
    return False


def restore_tray(hwnd):
    import win32gui as gui
    from win32process import GetWindowThreadProcessId as owner
    task = gui.FindWindow('Shell_TrayWnd', None)
    if gui.IsWindowVisible(hwnd):
        return False
    before = gui.GetForegroundWindow()
    if not task or not before or before == hwnd:
        return False
    pid = owner(hwnd)[1]
    shell = {task}
    expanded = False
    overflow = None

    def nodes(h):
        return bg._descendants(bg._uia().ControlFromHandle(h))

    def minimize_and_release():
        # The tray UIA Invoke may activate WeChat. Minimize immediately and let
        # Windows restore the previous foreground window; SetForegroundWindow
        # here is both policy-restricted and can re-activate WeChat indirectly.
        minimize_after_tray_wake(gui, hwnd)

    try:
        bar = nodes(task)
        # Prefer the named notification icon when Windows exposes it. Some
        # tray layouts expose only the app's taskbar group, whose title remains
        # tied to one WeChat window by the checks below.
        icon = tray_icon(bar) or taskbar_button(bar)
        if not icon:
            expand, = [n for n in bar if n.AutomationId == 'SystemTrayIcon'
                       and '隐藏的图标' in n.Name and not n.IsOffscreen]
            expand.GetInvokePattern().Invoke()
            expanded = True
            for _ in range(15):
                time.sleep(.04)
                overflow = gui.FindWindow('TopLevelWindowForOverflowXamlIsland', None)
                if overflow and gui.IsWindowVisible(overflow) and owner(overflow)[1] == owner(task)[1]:
                    shell.add(overflow)
                    icon = tray_icon(nodes(overflow))
                    if icon:
                        break
        if not icon or gui.GetForegroundWindow() not in shell | {before} or gui.IsWindowVisible(hwnd):
            return False
        # 托盘图标不提供账号 ID，多主窗时无法把唯一图标归到绑定账号。
        others = []
        def collect(h, _):
            if (h != hwnd and gui.GetClassName(h) == gui.GetClassName(hwnd)
                    and gui.GetWindowText(h) in ('微信', 'WeChat', 'Weixin')):
                others.append(h)
        gui.EnumWindows(collect, None)
        if others or owner(hwnd)[1] != pid:
            return False
        icon.GetInvokePattern().Invoke()
        for _ in range(100):
            time.sleep(.015)
            if owner(hwnd)[1] != pid:
                return False
            if gui.IsWindowVisible(hwnd):
                minimize_and_release()
                break
        return bool(gui.IsWindowVisible(hwnd) and gui.IsIconic(hwnd)
                    and gui.GetForegroundWindow() != hwnd and owner(hwnd)[1] == pid)
    except Exception:
        return False
    finally:
        if expanded and gui.GetForegroundWindow() in shell:
            try:
                if overflow and gui.IsWindowVisible(overflow):
                    expand.GetInvokePattern().Invoke()
            except Exception:
                pass
        # If tray invocation partially succeeded and then raised, still release
        # WeChat from the foreground. Never force-focus another process here.
        try:
            minimize_and_release()
        except Exception:
            pass


def center(node):
    r = node.BoundingRectangle
    if r.right <= r.left or r.bottom <= r.top:
        raise ValueError('empty control')
    return ((r.left+r.right)//2, (r.top+r.bottom)//2)


def button(info, label):
    # 同一版微信里同时有“发送表情(Alt+E)”与“发语音 ( 按住右 Alt )”。
    pattern = re.compile(re.escape(label) + r'(?:\s*(?:\([^()]+\)|（[^（）]+）))?')
    control, = [n for n in info['nodes'] if n.ClassName == 'mmui::XButton'
                and pattern.fullmatch((n.Name or '').strip()) and not n.IsOffscreen]
    return center(control)


def record_buttons(nodes):
    panel, = [n.BoundingRectangle for n in nodes if n.ClassName == 'mmui::ChatVoiceRecordView']

    def inside(n):
        r = n.BoundingRectangle
        return (panel.left <= r.left < r.right <= panel.right
                and panel.top <= r.top < r.bottom <= panel.bottom)

    cancel, = [n for n in nodes if n.ClassName == 'mmui::XButton' and n.Name == '取消' and inside(n)]
    # 外层 MouseEventView 包住整条音轨，只有最右边和取消同宽的小按钮可以发送。
    width = cancel.BoundingRectangle.right - cancel.BoundingRectangle.left
    send, = [n for n in nodes if n.ClassName == 'mmui::XMouseEventView' and inside(n)
             and abs(n.BoundingRectangle.right-n.BoundingRectangle.left-width) <= 2
             and panel.right-n.BoundingRectangle.right < width//2]
    return center(cancel), center(send)


def exact_chat(info):
    return bg.composer_title(getattr(info.get('edit'), 'Name', ''))


def record_state(sender, chat, cleanup=False):
    info = bg.read_ui(sender.hwnd)
    if exact_chat(info) != chat or not bg._is_blank(info['value']):
        raise ValueError('录音目标发生变化')
    if not cleanup:
        check_window(sender)
    return record_buttons(info['nodes'])


def record(sender, chat, start, play, cancelled):
    committed = False
    try:
        sender.click_screen(*start)
        time.sleep(.5)
        buttons = record_state(sender, chat)

        def check():
            if cancelled() or record_state(sender, chat) != buttons:
                raise RuntimeError('录音取消或控件变化')

        check()
        play(check)
        time.sleep(.35)
        check()
        committed = True
        sender.click_screen(*buttons[1])
    finally:
        if not committed:
            try:
                cancel, _ = record_state(sender, chat, cleanup=True)
                sender.click_screen(*cancel)
            except Exception:
                pass


def check_window(sender):
    u = bg.user32
    if (sender.watch.changed or not u.IsWindowVisible(sender.hwnd) or u.IsIconic(sender.hwnd)
            or u.GetForegroundWindow() == sender.hwnd):
        raise ValueError('后台窗口状态发生变化')
    if getattr(sender, 'pid', None):
        from win32process import GetWindowThreadProcessId as owner
        fg = u.GetForegroundWindow()
        if (not fg or owner(sender.hwnd)[1] != sender.pid or owner(fg)[1] == sender.pid):
            raise ValueError('微信窗口归属或前台发生变化')


@contextmanager
def session(hwnd, unhide=True, *, pid=None, allow_tray=True):
    with bg._WriteGuard(), bg._restore_minimized(hwnd) as watch:
        u = bg.user32
        sender = bg.WeChatSender(hwnd)
        sender.pid = pid
        sender.edit_focused = False
        sender.original_fg = u.GetForegroundWindow()
        if pid:
            from win32process import GetWindowThreadProcessId as owner
            if owner(hwnd)[1] != pid or not sender.original_fg or owner(sender.original_fg)[1] == pid:
                raise ValueError('微信窗口归属或前台发生变化')
        if sender.original_fg == hwnd:
            raise ValueError('需要后台窗口')
        if not u.IsWindowVisible(hwnd) and not (unhide and allow_tray and restore_tray(hwnd)):
            raise ValueError('无法从托盘恢复')
        if pid is None and u.IsIconic(hwnd):
            # 录音工作进程还要继续使用窗口。
            watch.minimize_on_exit = False
        sender.watch = watch
        watch.start()
        if unhide and u.IsIconic(hwnd):
            u.ShowWindow(hwnd, bg.SW_SHOWNOACTIVATE)
            time.sleep(bg.TIMING['unhide'])
        check_window(sender)
        try:
            yield sender
        finally:
            if pid and sender.edit_focused and not watch.changed and u.IsWindow(hwnd) and owner(hwnd)[1] == pid:
                sender.end_input()


def navigate(sender, aliases):
    from uia_navigation import busy
    if busy(sender.hwnd):
        raise ValueError('已有导航操作')
    check_window(sender)
    info = bg.read_ui(sender.hwnd)
    if info['edit'] and not bg._is_blank(info['value']):
        raise ValueError('已有草稿')
    if not bg.open_chat(sender, aliases):
        raise ValueError('会话切换失败')
    info = bg.read_ui(sender.hwnd)
    check_window(sender)
    if not exact_chat(info) or exact_chat(info) not in aliases or not bg._is_blank(info['value']):
        raise ValueError('目标或草稿校验失败')
    return info


def bound_composer(hwnd, pid, aliases):
    info = bg.read_ui(hwnd)
    root = info.get('ctrl')
    if (not pid or not root or int(root.NativeWindowHandle) != hwnd or int(root.ProcessId) != pid
            or not info['edit'] or exact_chat(info) not in aliases):
        raise ValueError('后台输入框归属或会话发生变化')
    return info


def _owned_menu(sender):
    import win32gui as gui
    from win32process import GetWindowThreadProcessId as owner
    hits = []

    def collect(h, _):
        if (gui.IsWindowVisible(h) and gui.GetWindow(h, 4) == sender.hwnd
                and gui.GetClassName(h).endswith('QWindowToolSaveBits') and owner(h)[1] == sender.pid):
            root = bg._uia().ControlFromHandle(h)
            if (root.ClassName == 'mmui::XMenu' and root.NativeWindowHandle == h
                    and root.ProcessId == sender.pid):
                hits.append((h, root))
        return True

    gui.EnumWindows(collect, None)
    if len(hits) > 1:
        raise ValueError('后台菜单不唯一')
    return hits[0] if hits else (None, None)


def choose_image(sender, path, verify, *, on_paste):
    """文件对话框会激活微信。只操作本次在已核验输入框上打开的粘贴菜单。"""
    import win32gui as gui
    if __package__:
        from .bg_clipboard import temporary_file
    else:
        from bg_clipboard import temporary_file

    info = verify()
    chat = exact_chat(info)
    check_window(sender)
    if not chat or _owned_menu(sender)[0]:
        raise ValueError('输入区已有菜单或无法确认目标')
    sender.begin_input()
    sender.edit_focused = True
    with temporary_file(path) as check:
        check_window(sender)
        sender.click_screen(*center(info['edit']), right=True)
        for _ in range(20):
            menu, root = _owned_menu(sender)
            if menu:
                break
            time.sleep(.04)
        else:
            raise TimeoutError('未找到输入区菜单')
        driver = bg.WeChatSender(menu)
        try:
            check_window(sender)
            # HWND_BOTTOM，保留原大小、坐标、前台和主窗口层级，只下移本次弹出的菜单。
            gui.SetWindowPos(menu, 1, 0, 0, 0, 0, 1 | 2 | 16 | 512)
            time.sleep(max(.1, float(bg.TIMING['clickGap'])))
            if exact_chat(verify()) != chat:
                raise ValueError('粘贴目标发生变化')
            current, root = _owned_menu(sender)
            if current != menu or gui.GetWindowLong(menu, -20) & 8:  # WS_EX_TOPMOST
                raise ValueError('输入区菜单发生变化或仍在置顶')
            paste, = [n for n in bg._descendants(root) if n.ClassName == 'mmui::XMenuView'
                      and n.ControlTypeName == 'MenuItemControl' and n.Name == '粘贴'
                      and n.IsEnabled and not n.IsOffscreen]
            xy = center(paste)
            check()
            check_window(sender)
            on_paste()
            driver.click_screen(*xy)
            # 必须在还原剪贴板之前看到本次粘贴结果，避免迟到的点击读取原文件。
            for _ in range(20):
                check_window(sender)
                current = bound_composer(sender.hwnd, sender.pid, [chat])
                check()
                if str(current['value']).strip() == '\ufffc':
                    if not _owned_menu(sender)[0]:
                        return
                elif not bg._is_blank(current['value']):
                    raise ValueError('粘贴后输入框内容不符')
                time.sleep(.05)
            raise TimeoutError('未确认粘贴结果')
        finally:
            if _owned_menu(sender)[0] == menu:
                check_window(sender)
                driver._post(0x100, 27, 1)
                driver._post(0x101, 27, 0xc0000001)


def send_ready(info):
    return bool(info.get('send_xy') and info.get('send_button') and info['send_button'].IsEnabled)


def submit_image(sender, chat):
    check_window(sender)
    info = bound_composer(sender.hwnd, sender.pid, [chat])
    if str(info['value']).strip() != '\ufffc' or not send_ready(info):
        raise ValueError('附件或目标已变化')
    check_window(sender)
    sender.click_screen(*info['send_xy'])
    # PostMessage 返回时微信尚未消费抬起事件，不能立即最小化。
    time.sleep(.4)

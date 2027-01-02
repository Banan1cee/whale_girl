"""前台评论回复。只操作当前动态的相邻评论区和本次打开的编辑窗口。"""
import time

from moments_background import Unavailable, box, one, set_draft
from moments_ocr import MomentsOCR, MomentsOCRError


def _snapshot(feed, signature):
    # 滚动会回收控件。按原正文重新定位，不遍历整个 SNSWindow，也不跨下一条动态选评论。
    cells = feed.GetChildren()
    if not signature or len(cells) > 256:
        raise Unavailable()
    index = one(i for i, cell in enumerate(cells)
                if cell.ClassName in ('mmui::TimelineContentCell', 'mmui::TimelineGridImageCell')
                and cell.Name == signature)
    post = box(cells[index])
    if post[0] >= post[2] or post[1] >= post[3]:
        raise Unavailable()
    area = None
    if index + 1 < len(cells):
        sibling = cells[index + 1]
        if sibling.ClassName != 'mmui::TimelineCommentCell':
            raise Unavailable()
        area = box(sibling)
    return post, area


def find_comment(feed, signature, scroll):
    for attempt in range(5):
        left, top, right, bottom = box(feed)
        post, area = _snapshot(feed, signature)
        if area:
            x, y, r, b = area
            if not (left <= x < r <= right and post[1] < y < b and b-y <= bottom-top):
                raise Unavailable()
            if top <= y and b <= bottom:
                return area
        elif post[3] < top + (bottom-top) // 2:
            raise Unavailable()
        if attempt < 4:
            scroll(1 if area and area[1] < top else -1, ((left+right)//2, (top+bottom)//2))
    raise Unavailable()


def _compact(value):
    return ''.join((value or '').split()).replace('：', ':')


def recognize_point(image, name, text):
    from PIL import ImageOps
    author, expected = _compact(name), _compact(text)
    if not author or ':' in author:
        raise Unavailable()
    deadline = time.monotonic() + 55
    # 过矮的单行数字容易整行漏识别。放大后必须映射回原图，不能拿增强图坐标点击。
    for scale in (1, 2, 3):
        pad = 0 if scale == 1 else 24
        width, height = image.size
        if scale > 1 and (height > 120 or max(width, height) * scale + 2*pad > 4096):
            break
        sample = image
        if pad:
            sample = ImageOps.expand(image.resize((width*scale, height*scale)), pad, fill=image.getpixel((0, 0)))
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        rows = MomentsOCR.recognize(sample, timeout=remaining)
        hits = []
        for line, x, y, w, h in rows:
            who, _, body = _compact(line).partition(':')
            if who == author and body and (not expected or body == expected):
                # 点正文中部，避开可点击的昵称。只接受原图范围内的唯一结果。
                offset = int(w * (1 - len(body) / (2 * (len(who)+1+len(body)))))
                hits.append(((x + offset - pad)//scale, (y + h//2 - pad)//scale))
        if hits:
            x, y = one(hits)
            if not (0 <= x < width and 0 <= y < height):
                raise Unavailable()
            return x, y
    raise Unavailable()


def _dialogs(gui):
    import win32gui as win
    import win32process
    owned = set()

    def visit(window, _):
        if (win.IsWindowVisible(window) and win.GetWindow(window, 4) == gui.main_hwnd
                and win32process.GetWindowThreadProcessId(window)[1] == gui.pid):
            owned.add(window)
        return True

    win.EnumWindows(visit, None)
    return owned


def _on_target(gui, point, dialog=None):
    import win32gui as win
    import win32process
    hwnd = gui.main_hwnd
    target = dialog or hwnd
    front = win.GetForegroundWindow()
    if not hwnd or not front or front not in (hwnd, target) or win.IsIconic(hwnd):
        return False
    if win32process.GetWindowThreadProcessId(hwnd)[1] != gui.pid:
        return False
    if dialog and _dialogs(gui) != {dialog}:
        return False
    under = win.WindowFromPoint(point)
    return bool(under and (under == target or win.IsChild(target, under)))


def send_reply(moment, item, reply_to, content, target_text):
    """返回 True 仅代表已点发送，最终成功仍须按 comment_id 回查。"""
    from PIL import ImageGrab
    import pyautogui

    gui = moment._wx._gui
    allowed = moment._whale_permission_allowed
    if not content or not reply_to or allowed() is not True:
        return 'reply_not_sent:permission_denied'
    sent = False
    reason = 'cell_not_found'

    def scroll(delta, point):
        if allowed() is not True or not _on_target(gui, point):
            raise Unavailable()
        # Windows 的滚轮事件按真实鼠标位置投递，仅传 scroll(x, y) 不保证光标已移动。
        pyautogui.moveTo(*point, _pause=False)
        if allowed() is not True or tuple(pyautogui.position()) != point or not _on_target(gui, point):
            raise Unavailable()
        pyautogui.scroll(delta)
        time.sleep(.35)

    try:
        signature = item.control.Name
        feed = item.control.GetParentControl()
        area = find_comment(feed, signature, scroll)
        left, top, right, bottom = area
        reason = 'window_unavailable'
        if _dialogs(gui) or not _on_target(gui, ((left+right)//2, (top+bottom)//2)):
            raise Unavailable()
        image = ImageGrab.grab(bbox=area, all_screens=True)
        reason = 'comment_not_matched'
        x, y = recognize_point(image, reply_to, target_text)
        point = (left+x, top+y)
        reason = 'target_mismatch'
        if (allowed() is not True or _snapshot(feed, signature)[1] != area or _dialogs(gui)
                or ImageGrab.grab(bbox=area, all_screens=True).tobytes() != image.tobytes()
                or not _on_target(gui, point)):
            raise Unavailable()
        reason = 'click_failed'
        pyautogui.click(*point)
        time.sleep(.45)

        import uiautomation as uia
        import win32gui as win
        reason = 'window_unavailable'
        dialog = one(_dialogs(gui))
        if win.GetClassName(dialog) != 'Qt51514QWindowToolSaveBits':
            raise Unavailable()
        children = uia.ControlFromHandle(dialog).GetChildren()
        edit = one(c for c in children if c.ControlTypeName == 'EditControl')
        button = one(c for c in children if c.ControlTypeName == 'ButtonControl' and c.Name == '发送')
        if edit.ProcessId != gui.pid or button.ProcessId != gui.pid:
            raise Unavailable()
        x, y, r, b = box(edit)
        if x >= r or y >= b or allowed() is not True or not _on_target(gui, ((x+r)//2, (y+b)//2), dialog):
            raise Unavailable()
        reason = 'type_failed'
        set_draft(edit, content)
        # 只点这一个窗口中经回读确认的按钮。异常后禁止再按回车、盲点或清理其他草稿。
        x, y, r, b = box(button)
        point = ((x+r)//2, (y+b)//2)
        if (allowed() is not True or _snapshot(feed, signature)[1] != area
                or x >= r or y >= b or not button.IsEnabled or button.IsOffscreen
                or button.Name != '发送' or edit.GetValuePattern().Value != content
                or box(button) != (x, y, r, b) or not _on_target(gui, point, dialog)):
            raise Unavailable()
        sent = True
        pyautogui.click(*point)
        return True
    except MomentsOCRError:
        return 'reply_not_sent:ocr_failed'
    except Exception:
        return 'reply_unknown:send_unconfirmed' if sent else 'reply_not_sent:' + reason

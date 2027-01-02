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
    area = sibling = None
    if index + 1 < len(cells):
        sibling = cells[index + 1]
        if sibling.ClassName != 'mmui::TimelineCommentCell':
            raise Unavailable()
        area = box(sibling)
    return post, area, sibling


def find_comment(feed, signature, scroll):
    for attempt in range(5):
        left, top, right, bottom = box(feed)
        post, area, _ = _snapshot(feed, signature)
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


class EmptyText(Unavailable):
    pass


class ChangedTarget(Unavailable):
    pass


def _range_point(control, name, text):
    # 部分微信只暴露「评论区」空壳。只查询本控件的 TextPattern，不递归遍历窗口。
    if not text or not hasattr(control, 'GetPattern'):
        return None
    try:
        from uiautomation import PatternId
        pattern = control.GetPattern(PatternId.TextPattern)
        if not pattern:
            return None
        doc = pattern.DocumentRange
        value = doc.GetText(4097)
    except Exception:
        return None
    if len(value) > 4096:
        raise Unavailable()
    expected = _compact(name) + ':' + _compact(text)
    matches = [line for line in value.splitlines() if _compact(line) == expected]
    if not matches:
        # 已有可读的评论文本却和目标冲突时，不能让一次误识别推翻控件给出的正文。
        if any(':' in _compact(line) for line in value.splitlines()):
            raise Unavailable()
        return None
    line = one(matches)
    if value.count(line) != 1:
        raise Unavailable()
    # 同名或正文中含昵称时，必须先限定整行，再在行内从右找正文。
    content = line[line.replace('：', ':').index(':')+1:].strip()
    match = doc.FindText(line, False, False)
    if not content or not match:
        raise Unavailable()
    body = match.FindText(content, True, False)
    if not body:
        raise Unavailable()
    rect = one(body.GetBoundingRectangles())
    x, y, r, b = box(control)
    if not (x <= rect.left < rect.right <= r and y <= rect.top < rect.bottom <= b):
        raise Unavailable()
    return (rect.left + rect.right)//2, (rect.top + rect.bottom)//2


def _samples(image):
    from PIL import ImageOps, ImageChops, Image
    yield image, 1, 0, 0
    width, height = image.size
    if height > 160:
        return
    if width*2 + 48 <= 4096:
        yield ImageOps.expand(image.resize((width*2, height*2)), 24, fill=image.getpixel((0, 0))), 2, -24, -24
    # 只放大整条很宽的截图会保留大片空白。按占比最高的底色裁掉空边，深浅主题均转成白底深字。
    gray = image.convert('L')
    histogram = gray.histogram()
    bg = max(range(256), key=histogram.__getitem__)
    ink = ImageChops.difference(gray, Image.new('L', image.size, bg))
    region = ink.point(lambda p: 255 if p > 25 else 0).getbbox()
    if region:
        x, y, r, b = region
        crop = ImageOps.invert(ImageOps.autocontrast(ink.crop(region)))
        for scale in (2, 3):
            if (r-x)*scale + 48 > 4096:
                break
            resized = crop.resize(((r-x)*scale, (b-y)*scale))
            yield ImageOps.expand(resized, 24, fill=255), scale, x*scale-24, y*scale-24


def _ink_center(image, word):
    # Windows OCR 有时会把行框整体下移。取末词框内有对比度的像素，避免点到冒号或下一行。
    from PIL import Image, ImageChops
    _, x, y, w, h = word
    gray = image.convert('L')
    tile = gray.crop((x, y, x+w, y+h))
    ink = ImageChops.difference(tile, Image.new('L', tile.size, gray.getpixel((0, 0))))
    region = ink.point(lambda p: 255 if p > 20 else 0).getbbox()
    if region:
        left, top, right, bottom = region
        return x+(left+right)//2, y+(top+bottom)//2
    return None


def _matched_points(rows, author, expected, image):
    for line, x, y, w, h, *last in rows:
        normalized = _compact(line)
        who, sep, body = normalized.partition(':')
        if not sep and expected and normalized == author + expected:
            who, body = author, expected
        if who != author:
            continue
        if body and (not expected or body == expected):
            if last and last[0][0] <= len(body):
                yield _ink_center(image, last[0])
            else:
                offset = int(w * (1 - len(body) / (2 * len(normalized))))
                yield x + offset, y + h//2
        elif not body and expected:
            # WinRT 有时把作者和数字拆成两块。只认紧邻、同一行且中间没有其他字的正文。
            adjacent = [row for row in rows
                        if 0 <= row[1]-x-w <= 1.5*max(h, row[4])
                        and min(row[2]+row[4], y+h)-max(row[2], y) >= .7*min(h, row[4])]
            if len(adjacent) == 1 and _compact(adjacent[0][0]) == expected:
                _, left, top, width, height, *_ = adjacent[0]
                yield left + width//2, top + height//2


def recognize_point(image, name, text):
    author, expected = _compact(name), _compact(text)
    if not author or ':' in author:
        raise Unavailable()
    deadline = time.monotonic() + 55
    seen = False
    for sample, scale, dx, dy in _samples(image):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        rows = MomentsOCR.recognize(sample, timeout=remaining, last_word=True)
        seen = seen or bool(rows)
        hits = list(_matched_points(rows, author, expected, sample))
        if hits:
            hit = one(hits)
            if hit is None:
                continue
            x, y = hit
            point = (x + dx)//scale, (y + dy)//scale
            if not (0 <= point[0] < image.width and 0 <= point[1] < image.height):
                raise Unavailable()
            return point
    if not seen:
        raise EmptyText()
    raise Unavailable()


def locate_point(control, pid, name, text, grab, verify):
    """在同一个已绑定评论区内取点。文字范围和截图都以屏幕物理像素为准。"""
    if not _compact(name) or ':' in _compact(name):
        raise Unavailable()
    area = box(control)
    x, y, r, b = area

    def current_image():
        verify()
        if (getattr(control, 'ProcessId', pid) != pid or box(control) != area
                or getattr(control, 'IsOffscreen', False)):
            raise ChangedTarget()
        image = grab()
        if image.size != (r-x, b-y):
            raise ChangedTarget()
        return image

    # 列表刚完成滚动时，控件树可能先于画面更新。纯色帧只重抓一次。
    for delay in (.12, .3):
        time.sleep(delay)
        image = current_image()
        lo, hi = image.convert('L').getextrema()
        if hi-lo > 12:
            break
    else:
        raise EmptyText()
    point = _range_point(control, name, text)
    if point is None:
        dx, dy = recognize_point(image, name, text)
        point = x+dx, y+dy
    if current_image().tobytes() != image.tobytes():
        raise ChangedTarget()
    return point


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

        def verify():
            if (allowed() is not True or _snapshot(feed, signature)[1] != area or _dialogs(gui)
                    or not _on_target(gui, ((left+right)//2, (top+bottom)//2))):
                raise ChangedTarget()

        _, current, control = _snapshot(feed, signature)
        if current != area:
            raise ChangedTarget()
        reason = 'comment_not_matched'
        point = locate_point(control, gui.pid, reply_to, target_text,
                             lambda: ImageGrab.grab(bbox=area, all_screens=True), verify)
        reason = 'target_mismatch'
        if not _on_target(gui, point):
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
    except EmptyText:
        return 'reply_not_sent:ocr_empty'
    except ChangedTarget:
        return 'reply_not_sent:target_mismatch'
    except MomentsOCRError:
        return 'reply_not_sent:ocr_failed'
    except Exception:
        return 'reply_unknown:send_unconfirmed' if sent else 'reply_not_sent:' + reason

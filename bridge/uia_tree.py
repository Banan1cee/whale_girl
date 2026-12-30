"""桥接与后台发送共用的只读控件遍历。这里不初始化 COM 或微信引擎。"""
from collections import deque
import time


# 4.2.2.13 实机的会话行、输入框和发送按钮分别在第 15、18、20 层。
# 允许不同布局额外嵌套，仍由节点总数与截止时间约束遍历。
CHAT_DEPTH = 30


def _siblings(parent, deadline):
    first = getattr(parent, 'GetFirstChildControl', None)
    if first is None:
        # 旧控件可能只提供集合接口。现行 UIAutomation 的 GetChildren 内部无界枚举。
        yield from parent.GetChildren()
        return
    child = first()
    while child is not None and time.monotonic() < deadline:
        yield child
        if time.monotonic() >= deadline:
            return
        child = child.GetNextSiblingControl()


def descendants(root, *, deadline, max_nodes=1200, max_depth=CHAT_DEPTH):
    """按层迭代，避免不同 COM 包装对象指向同一节点时无限读取下一兄弟。"""
    queue = deque([(root, 0)])
    seen = set()
    while queue and max_nodes > 0 and time.monotonic() < deadline:
        parent, level = queue.popleft()
        if level >= max_depth:
            continue
        try:
            siblings = set()
            for child in _siblings(parent, deadline):
                if time.monotonic() >= deadline:
                    return
                max_nodes -= 1
                try:
                    key = tuple(child.GetRuntimeId())
                except Exception:
                    key = ()
                key = key or id(child)
                if key in siblings:
                    break
                siblings.add(key)
                if key not in seen:
                    seen.add(key)
                    yield level + 1, child
                    queue.append((child, level + 1))
                if max_nodes <= 0:
                    return
        except Exception:
            # 窗口更新时单个控件可能失效，不能沿旧引用继续读同级节点。
            continue


def control_id_matches(control, identifier):
    """只认路径末段，避免将 chat_input_field 下的滚动视口当成编辑框。"""
    try:
        return (control.AutomationId or '').strip().casefold().rsplit('.', 1)[-1] == identifier
    except Exception:
        return False


def is_chat_input(control):
    try:
        return (control.ControlTypeName == 'EditControl'
                and control_id_matches(control, 'chat_input_field'))
    except Exception:
        return False


def _panel_id(node):
    """UIA 每次查询可能生成不同包装对象，按 RuntimeId 核对共同的输入区域。"""
    for _ in range(10):
        node = node.GetParentControl()
        if node is None:
            break
        if node.ClassName == 'mmui::ChatInputView':
            return tuple(node.GetRuntimeId())
    return None


def composer(nodes, normalize, send_label):
    """切换聊天时新旧控件可能短暂共存，歧义期间不向任一输入框写入。"""
    edits, buttons, titles = [], [], []
    has_panel = False
    for node in nodes:
        try:
            cls = node.ClassName
            if cls == 'mmui::ChatInputView':
                has_panel = True
            elif node.ControlTypeName == 'EditControl':
                if is_chat_input(node) and not node.IsOffscreen:
                    edits.append(node)
            elif node.ControlTypeName == 'ButtonControl':
                if (node.Name or '').strip() == send_label and not node.IsOffscreen:
                    buttons.append(node)
            elif cls == 'mmui::XTextView' and control_id_matches(node, 'current_chat_name_label'):
                if not node.IsOffscreen:
                    titles.append(normalize(node.Name))
        except Exception:
            continue
    if len(edits) != 1:
        return None, None
    edit = edits[0]
    try:
        if titles and titles != [normalize(edit.Name)]:
            return None, None
        if has_panel:
            panel = _panel_id(edit)
            if not panel:
                return None, None
            buttons = [button for button in buttons if _panel_id(button) == panel]
        return edit, buttons[0] if len(buttons) == 1 else None
    except Exception:
        return None, None


def is_session_list(control):
    try:
        if control.ClassName == 'mmui::ChatSessionList':
            return True
    except Exception:
        pass
    return control_id_matches(control, 'session_list')


def session_list(nodes):
    """新版外壳没有 ID，真正有名称的是里层表格。旧版也有会话行直属外壳的布局。"""
    wrapper = None
    for node in nodes:
        if control_id_matches(node, 'session_list'):
            return node
        try:
            if wrapper is None and node.ClassName == 'mmui::ChatSessionList':
                wrapper = node
        except Exception:
            continue
    return wrapper


def session_rows(control, normalize, *, max_rows=40):
    """只认会话行，不把表格名称、分组标题或行内摘要当成候选联系人。"""
    rows = []
    row_depth = None
    deadline = time.monotonic() + 2.0
    for depth, node in descendants(control, deadline=deadline, max_depth=4):
        if row_depth is not None and depth > row_depth:
            break
        try:
            cls = getattr(node, 'ClassName', '') or ''
            role = getattr(node, 'ControlTypeName', '') or ''
            if cls != 'mmui::ChatSessionCell' and role != 'ListItemControl':
                if cls or role or control_id_matches(node, 'session_list'):
                    continue
            name = normalize(node.Name or '')
        except Exception:
            continue
        if name:
            row_depth = depth
            rows.append((name, node))
            if len(rows) >= max_rows:
                break
    # 过期的半份列表无法支持同名检查。
    return rows if time.monotonic() < deadline else []

"""桥接与后台发送共用的只读控件遍历。这里不初始化 COM 或微信引擎。"""
from collections import deque
import time

if __package__:
    from .uia_render import control_id, control_kind, is_list_table, render_hosts
else:
    from uia_render import control_id, control_kind, is_list_table, render_hosts


# 这两个版本共用整段文字输入和后台媒体保护，其他版本仍走原来的发送路径。
WHOLE_TEXT_VERSIONS = ((4, 2, 2, 13), (4, 2, 2, 16))

# 4.2.2.13 和 4.2.2.16 实机的会话行、输入框和发送按钮分别在第 15、18、20 层。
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


def _walk(root, *, deadline, max_nodes, max_depth, strict):
    """按层迭代，避免不同 COM 包装对象指向同一节点时无限读取下一兄弟。"""
    queue = deque([(root, 0)])
    seen = set()
    # 普通查找可以按需提前结束，但只允许从完整的双面板结果继续检查子窗。
    panes = None if strict else []
    budget = max_nodes
    while queue and (max_nodes > 0 or strict) and time.monotonic() < deadline:
        parent, level = queue.popleft()
        if level >= max_depth and not strict:
            panes = None
            continue
        try:
            siblings = set()
            for child in _siblings(parent, deadline):
                if time.monotonic() >= deadline:
                    if strict:
                        raise TimeoutError('UIA deadline')
                    return
                if level >= max_depth or max_nodes <= 0 or child is None:
                    raise RuntimeError('incomplete UIA traversal')
                max_nodes -= 1
                try:
                    runtime_id = getattr(child, 'GetRuntimeId', None)
                    key = tuple(runtime_id()) if runtime_id else ()
                except Exception:
                    if strict:
                        raise
                    panes = None
                    key = ()
                key = key or id(child)
                if strict and (child is root or key in seen):
                    raise RuntimeError('repeated UIA element')
                if key in siblings:
                    panes = None
                    break
                siblings.add(key)
                if key not in seen:
                    seen.add(key)
                    if panes is not None and len(panes) < 3:
                        panes.append(child)
                    yield level + 1, child
                    queue.append((child, level + 1))
                else:
                    panes = None
                if max_nodes <= 0 and not strict:
                    return
        except Exception as exc:
            # 窗口更新时单个控件可能失效，不能沿旧引用继续读同级节点。
            if strict:
                if isinstance(exc, TimeoutError):
                    raise
                raise RuntimeError('incomplete UIA subtree') from exc
            panes = None
            continue
    if strict and time.monotonic() >= deadline:
        raise TimeoutError('UIA deadline')
    if panes and len(panes) == 2:
        yield from render_children(root, panes, deadline=deadline, max_nodes=budget, max_depth=max_depth)


def render_children(root, panes, *, deadline, max_nodes=1200, max_depth=CHAT_DEPTH, strict=False):
    return render_hosts(root, panes, walk=_walk, deadline=deadline, max_nodes=max_nodes,
                        max_depth=max_depth, strict=strict)


def descendants(root, *, deadline, max_nodes=1200, max_depth=CHAT_DEPTH, strict=False):
    """查找标志时可提前停止。验证唯一控件时指定 strict=True，完整读完才交付。"""
    entries = _walk(root, deadline=deadline, max_nodes=max_nodes, max_depth=max_depth, strict=strict)
    if strict:
        rows = list(entries)
        if len(rows) == 2:
            rows.extend(render_children(root, [node for _, node in rows], deadline=deadline,
                                        max_nodes=max_nodes, max_depth=max_depth, strict=True))
        if time.monotonic() >= deadline:
            raise TimeoutError('UIA deadline')
        yield from rows
        return
    yield from entries


def render_chat_input(root):
    # 上游已检查普通 UIA 树，只有两个面板且子窗仍归当前账号时才接受渲染树。
    deadline = time.monotonic() + 1.0
    try:
        # 主树还有子控件或读取中断时，不能用另一个视图绕过上游的唯一性判断。
        panes = [node for _, node in _walk(root, deadline=deadline, max_nodes=2, max_depth=1, strict=True)]
        entries = render_children(root, panes, deadline=deadline, strict=True)
        edits = [node for _, node in entries if is_chat_input(node) and not node.IsOffscreen
                 and 'leave_message_view' not in node.AutomationId.split('.')]
        return edits[0] if len(edits) == 1 and time.monotonic() < deadline else None
    except Exception:
        return None


def control_id_matches(control, identifier):
    return control_id(control) == identifier


def native_session_list(root):
    """Qt 刚展开时逐层枚举可能止于渲染窗。直接向同一根查询会话列表，不读取行内容。"""
    try:
        from uiautomation.uiautomation import _AutomationClient, PropertyId
        ui = _AutomationClient.instance().IUIAutomation
        condition = ui.CreateOrCondition(
            ui.CreatePropertyCondition(PropertyId.ClassNameProperty, 'mmui::ChatSessionList'),
            ui.CreatePropertyCondition(PropertyId.AutomationIdProperty, 'session_list'))
        hit = root.Element.FindFirst(4, condition)  # TreeScope_Descendants
        if not hit or not root.ProcessId or hit.CurrentProcessId != root.ProcessId:
            return False
        if hit.CurrentClassName == 'mmui::ChatSessionList':
            return True
        if hit.CurrentAutomationId != 'session_list':
            return False
        # 同名按钮不能单凭原生查询命中就证明聊天页可用。
        from uiautomation import Control
        return is_list_table(Control.CreateControlFromElement(hit))
    except Exception:
        # 较旧的 UIAutomation 包和正在重建的控件可能无法执行原生查询。
        return False


def is_chat_input(control):
    return control_kind(control) == 'editor'


def _ancestor_id(node, class_name, depth=10):
    """UIA 每次查询可能生成不同包装对象，按 RuntimeId 核对共同的父区域。"""
    for _ in range(depth):
        node = node.GetParentControl()
        if node is None:
            break
        if node.ClassName == class_name:
            return tuple(node.GetRuntimeId())
    return None


CHAT_DETAIL_ROLES = {'current_chat_name_label': 'TextControl', 'chat_message_list': 'ListControl',
                     'chat_input_field': 'EditControl'}


def has_chat_detail(controls, pid, deadline):
    """侧栏折叠时只接受同一聊天页的标题、消息列表和输入区，不读聊天正文。"""
    found = {}
    try:
        for key, node in controls:
            if time.monotonic() >= deadline:
                return False
            if node.ControlTypeName != CHAT_DETAIL_ROLES[key] or node.IsOffscreen:
                continue
            if key in found or node.ProcessId != pid:
                return False
            if key == 'chat_input_field' and not _ancestor_id(node, 'mmui::ChatInputView'):
                return False
            detail = _ancestor_id(node, 'mmui::ChatDetailView', CHAT_DEPTH)
            if not detail:
                return False
            found[key] = detail
        return len(found) == len(CHAT_DETAIL_ROLES) and len(set(found.values())) == 1
    except Exception:
        return False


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
                if (node.Name or '').strip() in (send_label, 'Send', '發送') and not node.IsOffscreen:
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
            panel = _ancestor_id(edit, 'mmui::ChatInputView')
            if not panel:
                return None, None
            buttons = [button for button in buttons if _ancestor_id(button, 'mmui::ChatInputView') == panel]
        return edit, buttons[0] if len(buttons) == 1 else None
    except Exception:
        return None, None


def is_session_list(control):
    try:
        if control.ClassName == 'mmui::ChatSessionList':
            return True
    except Exception:
        pass
    return is_list_table(control)


def session_list(nodes):
    """新版外壳没有 ID，真正有名称的是里层表格。旧版也有会话行直属外壳的布局。"""
    wrapper = None
    for node in nodes:
        if is_list_table(node):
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

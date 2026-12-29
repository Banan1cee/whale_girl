"""桥接与后台发送共用的只读控件遍历。这里不初始化 COM 或微信引擎。"""
from collections import deque
import time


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


def descendants(root, *, deadline, max_nodes=1200, max_depth=12):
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
    """与随包驱动的 _aid_hit 一致，允许点分路径，不做子串匹配。"""
    try:
        return identifier in (control.AutomationId or '').strip().casefold().split('.')
    except Exception:
        return False


def is_session_list(control):
    try:
        if control.ClassName == "mmui::ChatSessionList":
            return True
    except Exception:
        pass
    return control_id_matches(control, 'session_list')


def session_rows(control, normalize, *, max_rows=40):
    """会话行可能隔着容器。只取第一层有名称的控件，不把行内摘要当成另一个会话。"""
    rows = []
    row_depth = None
    deadline = time.monotonic() + 2.0
    for depth, node in descendants(control, deadline=deadline, max_depth=4):
        if row_depth is not None and depth > row_depth:
            break
        try:
            name = normalize(node.Name or "")
        except Exception:
            continue
        if name:
            row_depth = depth
            rows.append((name, node))
            if len(rows) >= max_rows:
                break
    # 超时拿到的半份列表不能证明目标唯一。
    return rows if time.monotonic() < deadline else []

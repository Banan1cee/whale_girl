"""只读微信主窗内的原生渲染子窗。不枚举桌面，不读取正文，不操作输入。"""
import time


HOST = 'MMUIRenderSubWindowHW'


def control_id(node):
    """只认路径末段，避免将编辑框或会话列表的子视口当成其父控件。"""
    try:
        return (node.AutomationId or '').strip().casefold().rsplit('.', 1)[-1]
    except Exception:
        return ''


def control_kind(node):
    """提供给两个客户端的只读角色判据，不读取控件的名称、值或文本。"""
    try:
        if getattr(node, 'ClassName', '') in ('mmui::ChatSessionList', 'mmui::ChatSessionCell'):
            return 'sessions'
        if getattr(node, 'ControlTypeName', '') == 'EditControl':
            return 'editor' if control_id(node) == 'chat_input_field' else ''
    except Exception:
        pass
    return 'sessions' if is_list_table(node) else ''


def summarize(report):
    """汇总三次只读结果。只表示结构证据，永远不授予输入或发送权限。"""
    def result(state, sessions=False, editor=False):
        return {'state': state, 'sessionList': sessions, 'chatEditor': editor}

    if not isinstance(report, dict) or 'error' in report or report.get('truncated'):
        return result('incomplete')
    levels = report.get('levels')
    if not isinstance(levels, dict) or levels.get('permission_mismatch') is not False:
        return result('permission_mismatch' if isinstance(levels, dict)
                      and levels.get('permission_mismatch') is True else 'incomplete')
    counts, rounds = report.get('counts'), report.get('rounds')
    if (not isinstance(counts, dict) or counts.get('truncated') or 'error' in counts
            or not isinstance(rounds, list) or len(rounds) != 3):
        return result('incomplete')
    total = counts.get('total')
    if type(total) is not int or not 0 < total <= 1200:
        return result('incomplete')
    fields = ('panels', 'mmui', 'session_list', 'rows', 'input', 'outline_buttons')
    if any(type(counts.get(k)) is not int or not 0 <= counts[k] <= total for k in fields):
        return result('incomplete')
    if any(not isinstance(r, (tuple, list)) or len(r) != 2 or type(r[1]) is not int or r[1] < 0
           for r in rounds):
        return result('incomplete')
    states = [r[0] for r in rounds]
    if (states in (['window_only'] * 3, ['shell'] * 3) and total == counts['panels'] == 2
            and all(counts[k] == 0 for k in fields[1:])):
        return result('window_only')
    listed = bool(counts['session_list'] or counts['rows'])
    if states != (['ok'] * 3 if listed else ['shell'] * 3):
        return result('incomplete')
    if counts['input'] > 1:
        return result('ambiguous', listed)
    editor = counts['input'] == 1
    if listed:
        return result('both' if editor else 'list_only', True, editor)
    return result('editor_only', editor=True) if editor else result('no_chat_tree')


def is_list_table(node):
    """点分路径只看末段，同时要求正确的表格角色，避免命中同名按钮或滚动视口。"""
    try:
        if control_id(node) != 'session_list':
            return False
        role = getattr(node, 'ControlTypeName', '')
        # 旧版表格可能只提供类名。有角色时必须与列表语义相符。
        return (role in ('ListControl', 'TableControl', 'DataGridControl')
                or (not role and node.ClassName == 'mmui::XTableView'))
    except Exception:
        return False


def render_hosts(root, panes, *, walk, deadline, max_nodes=1200, max_depth=30, strict=False):
    """只允许在已读到的双面板结构内换根复查。任何归属变化都丢弃整次结果。"""
    if len(panes) != 2:
        return []
    try:
        cls = getattr(root, 'ClassName', '') or ''
        if not (cls.startswith('Qt') and cls.endswith('QWindowIcon') and root.FrameworkId == 'Win32'):
            return []
        kinds = [pane.ClassName for pane in panes]
        if (cls not in kinds or HOST not in kinds
                or any(p.ControlTypeName != 'PaneControl' for p in panes)):
            return []
        if max_nodes <= 2 or max_depth <= 2 or time.monotonic() >= deadline:
            raise RuntimeError('render host budget exhausted')
        parent, pid = int(root.NativeWindowHandle or 0), int(root.ProcessId or 0)
        host = int(panes[kinds.index(HOST)].NativeWindowHandle or 0)
        if min(pid, parent, host) <= 0 or parent == host:
            raise RuntimeError('invalid render host')

        import win32gui
        import win32process
        import uiautomation as auto

        def bound():
            return (time.monotonic() < deadline
                    and win32gui.IsWindow(parent) and win32gui.IsWindow(host)
                    and win32gui.GetClassName(parent) == cls
                    and win32gui.GetClassName(host) == HOST
                    and win32gui.IsWindowVisible(parent) and win32gui.IsWindowVisible(host)
                    and win32process.GetWindowThreadProcessId(parent)[1] == pid
                    and win32process.GetWindowThreadProcessId(host)[1] == pid
                    and win32gui.IsChild(parent, host))

        if not bound() or any(p.ProcessId != pid for p in panes):
            raise RuntimeError('render owner changed')
        child = auto.ControlFromHandle(host)
        if (not child or int(child.NativeWindowHandle or 0) != host
                or child.ProcessId != pid or child.ClassName != HOST or not bound()):
            raise RuntimeError('render root changed')
        result = []
        # 遇到挂起、截断或进程变化时不允许用半份结果证明目标唯一。
        for level, node in walk(child, deadline=deadline, max_nodes=max_nodes - 2,
                                max_depth=max_depth - 2, strict=True):
            if len(result) >= max_nodes - 2 or time.monotonic() >= deadline or node.ProcessId != pid:
                raise RuntimeError('incomplete render host')
            result.append((level + 2, node))
        if (not bound() or root.NativeWindowHandle != parent or root.ProcessId != pid
                or any(p.ProcessId != pid for p in panes)
                or panes[kinds.index(HOST)].NativeWindowHandle != host
                or child.NativeWindowHandle != host or child.ProcessId != pid
                or time.monotonic() >= deadline):
            raise RuntimeError('render owner changed')
        return result
    except Exception as exc:
        if strict:
            if isinstance(exc, TimeoutError):
                raise
            raise RuntimeError('incomplete UIA render host') from exc
        return []

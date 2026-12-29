# -*- coding: utf-8 -*-
"""只读输入框证据与严格正文比对，不改变会话身份或发送策略。"""
import re

_EMOJI_CODE = re.compile(r'\[[^\[\]\n]{1,12}\]')


def is_blank(value):
    return isinstance(value, str) and value.strip() == ''


def _pattern_value(control, method_name):
    try:
        method = getattr(control, method_name, None)
        if method is None:
            return None
        pattern = method()
        value = getattr(pattern, 'Value', None) if pattern is not None else None
        return value if isinstance(value, str) else None
    except Exception:
        return None


def read_control_value(control):
    """统一驱动与桥接的输入框取值；None 表示读不到，'' 才是已确认空框。

    微信部分版本的 ValuePattern 固定返回空串，真实文本只在 LegacyIAccessible
    的 Value 上；只读 ValuePattern 会把有正文误判为空。两侧统一在这里合并。
    """
    if control is None:
        return None
    value = _pattern_value(control, 'GetValuePattern')
    legacy = _pattern_value(control, 'GetLegacyIAccessiblePattern')
    if isinstance(value, str) and value != '':
        return value
    if isinstance(legacy, str) and legacy != '':
        return legacy
    if isinstance(value, str):
        return value
    if isinstance(legacy, str):
        return legacy
    for name in ('get_value', 'value'):
        try:
            item = getattr(control, name, None)
            item = item() if callable(item) else item
            if isinstance(item, str):
                return item
        except Exception:
            pass
    try:
        item = control.iface_value.Value
        if isinstance(item, str):
            return item
    except Exception:
        pass
    return None


def same_composer_text(value, text):
    """正文必须完整一致，只兼容换行形态与行内表情的 U+FFFC 占位表示。"""
    if not isinstance(value, str) or not isinstance(text, str):
        return False

    def normalize_line_endings(s):
        s = s.replace('\r\n', '\n').replace('\r', '\n')
        s = s.replace('\u2029', '\n').replace('\u2028', '\n')
        return s.rstrip('\n')

    actual = normalize_line_endings(value)
    expected = normalize_line_endings(text)
    if actual == expected:
        return True
    return '\ufffc' in actual and _EMOJI_CODE.sub('\ufffc', expected) == actual


def pending_reply(value, text):
    """提交后轮询等待清空时，只允许同一正文继续等待，不把相似草稿当作本行。"""
    return same_composer_text(value, text)


def input_value(uia):
    """None is unavailable evidence, never an empty composer."""
    try:
        control = uia._chat_input()
    except Exception:
        return None
    return read_control_value(control)

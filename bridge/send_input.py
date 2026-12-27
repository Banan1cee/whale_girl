# -*- coding: utf-8 -*-
"""只读输入框证据，不改变会话身份或发送策略。"""
import re


def pending_reply(value, text):
    """只用于判断能否继续等输入框清空，相同内容本身不能证明已提交。"""
    def lines(s):
        return s.replace('\r\n', '\n').replace('\r', '\n').replace('\u2029', '\n').replace('\u2028', '\n').rstrip('\n')

    if not isinstance(value, str):
        return False
    actual, expected = lines(value), lines(text)
    # 微信把 [微笑] 等行内表情显示为一个对象字符。其他文本差异仍要停止。
    return actual == expected or (
        '\ufffc' in actual and re.sub(r'\[[^\[\]\n]{1,10}\]', '\ufffc', expected) == actual)


def is_blank(value):
    return isinstance(value, str) and value.strip() == ''


def input_value(uia):
    """None is unavailable evidence, never an empty composer."""
    try:
        control = uia._chat_input()
        if control is None:
            return None
        try:
            # wechatauto 返回的是 uiautomation 控件，正文由 ValuePattern 提供。
            value = control.GetValuePattern().Value
            if isinstance(value, str):
                return value
        except Exception:
            pass
        for name in ('get_value', 'value'):
            try:
                value = getattr(control, name)
                value = value() if callable(value) else value
                if isinstance(value, str):
                    return value
            except Exception:
                pass
        try:
            value = control.iface_value.Value
            if isinstance(value, str):
                return value
        except Exception:
            pass
    except Exception:
        pass
    return None

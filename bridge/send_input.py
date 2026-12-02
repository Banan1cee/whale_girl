# -*- coding: utf-8 -*-
"""Shared input checks and the opt-in plain-text draft operation."""

import time


def is_blank(value):
    return isinstance(value, str) and value.strip() == ''


def draft_cleanup_enabled(config):
    wechat = config.get('wechat') if isinstance(config, dict) else None
    return isinstance(wechat, dict) and wechat.get('clearTextDraftBeforeSend') is True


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


def clear_text_draft(control, expected, still_current):
    """Use only the verified edit control, never global key presses."""
    if not isinstance(expected, str) or is_blank(expected) or '\ufffc' in expected:
        return False
    try:
        pattern = control.GetValuePattern()
        document = control.GetTextPattern().DocumentRange
        text = document.GetText()
        # Qt appends line endings; embedded objects must remain in the composer.
        if (pattern.IsReadOnly or not isinstance(text, str) or document.GetChildren()
                or text.replace('\r\n', '\n').rstrip('\n') != expected.replace('\r\n', '\n').rstrip('\n')):
            return False
        if not still_current() or pattern.Value != expected:
            return False
        pattern.SetValue('')
        # 读回有短暂滞后时允许一次清理生效，用户重新打字后直接停。
        for delay in (0.0, 0.075, 0.075, 0.075):
            if delay:
                time.sleep(delay)
            value = pattern.Value
            if is_blank(value):
                return still_current()
            if value != expected:
                return False
    except Exception:
        return False
    return False

# -*- coding: utf-8 -*-
"""读取微信输入框与比对完整文本。账号和会话归属由调用方检查。"""
import re
from copy import copy


# 未知的方括号文本可能是业务字段，不能仅凭一个对象占位符认定已完整粘贴。
_INLINE_FACES = frozenset("""
微笑 撇嘴 色 发呆 得意 流泪 害羞 闭嘴 睡 大哭 尴尬 发怒 调皮 呲牙 惊讶 难过 囧 抓狂 吐
偷笑 愉快 白眼 傲慢 困 惊恐 流汗 憨笑 悠闲 奋斗 咒骂 疑问 嘘 晕 衰 骷髅 敲打 再见
擦汗 抠鼻 鼓掌 坏笑 左哼哼 右哼哼 哈欠 鄙视 委屈 快哭了 阴险 亲亲 可怜 笑脸 生病
脸红 破涕为笑 恐惧 失望 无语 嘿哈 捂脸 奸笑 机智 皱眉 耶 吃瓜 加油 汗 天啊 Emm
社会社会 旺柴 好的 打脸 哇 翻白眼 在看我 叹气 让我看看 苦涩 裂开 哭笑
嘴唇 爱心 心碎 拥抱 强 弱 握手 胜利 抱拳 勾引 拳头 OK 合十 啤酒 咖啡 蛋糕 玫瑰
凋谢 菜刀 炸弹 便便 月亮 太阳 庆祝 礼物 红包 发 发抖 跳跳 转圈 爱情 飞吻 爆竹 烟花
""".split())


def is_blank(value):
    return isinstance(value, str) and value.strip() == ''


def matches_text(value, expected):
    """只接受完整正文。微信会把行内表情替换成对象，编辑框末尾可能另带一个段落符。"""
    if not isinstance(value, str) or not isinstance(expected, str) or not expected.strip():
        return False

    def lines(text):
        return text.replace('\r\n', '\n').replace('\r', '\n').replace('\u2029', '\n').replace('\u2028', '\n')

    actual, wanted = lines(value), lines(expected)
    if actual in (wanted, wanted + '\n'):
        return True
    if '\ufffc' not in actual:
        return False
    folded = re.sub(r'\[([^\[\]\n]{1,10})\]',
                    lambda m: '\ufffc' if m[1] in _INLINE_FACES else m[0], wanted)
    return actual in (folded, folded + '\n')


def input_value(uia):
    try:
        return control_value(uia._chat_input())
    except Exception:
        return None


def send_checked(uia, text, still_target, pause):
    """保留随包驱动的粘贴、节奏和提交，只在本次调用中收紧回车前的检查。"""
    send = getattr(uia.send_text, '__func__', None)
    if send is None or not hasattr(uia, '_paste_landed'):
        return uia.send_text(text)

    def verify(edit, wanted):
        for attempt in range(6):
            if attempt:
                pause(0.08)
            if not still_target():
                break
            value = control_value(edit)
            if matches_text(value, wanted) and still_target():
                return True, '', 1.0
        # 上游返回 False 时会清框并记录正文。中途可能有用户编辑，保留现场且禁止重发。
        raise ValueError('composer_unverified')

    driver = copy(uia)
    driver._paste_landed = verify
    return send(driver, text)


def control_value(control):
    """None 表示无法读取，不能作为输入框已清空的证据。"""
    if control is None:
        return None
    for name in ('GetValuePattern', 'GetLegacyIAccessiblePattern'):
        try:
            value = getattr(control, name)().Value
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
    return None

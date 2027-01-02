"""Shared, side-effect free desktop voice selection rules."""

import math
import re


def synth_timeout(config):
    try:
        value = float(config.get("SynthTimeoutSec", 85))
        return max(5.0, min(90.0, value)) if math.isfinite(value) else 85.0
    except (TypeError, ValueError):
        return 85.0


TEST_SYNTH_LIMIT = 30

REQUEST = re.compile(
    r"(?:发|来|说|讲|回复)(?:给我|个|一条|一句|句|段|一段|条|一下|点|一段话|个回复|次|一)?\s*语音|用语音(?:回|说|讲)|语音(?:回我|回复|说一句)"
)
NEGATIVE = re.compile(r"不要|别(?:再)?|不想|不用|不能|怎么|如何|他说|她说|有人说|关闭|取消|[\"“”‘’]")


def requested(text):
    text = str(text or "")
    return len(text) <= 500 and not NEGATIVE.search(text) and bool(REQUEST.search(text))


def choose(config, incoming, is_group, rng, log=None, diagnostic=None, turn=None):
    def decision(value, reason):
        # 配置不可读和主动关闭已在调用处记录，避免把两者再统一记成关闭。
        if diagnostic is not None and reason != 'disabled':
            diagnostic('voice', 'decision', 'ready' if value else 'skipped', 'VOICE_' + reason.upper())
        if log:
            try:
                log('[voice] stage=decision result=%s reason=%s' % ('selected' if value else 'skip', reason))
            except Exception:
                pass
        return value

    if config.get("Enabled") is not True:
        return decision(False, 'disabled')
    if config.get("Groups" if is_group else "Private", True) is not True:
        return decision(False, 'chat_type_disabled')
    if re.search(
        r"(?:不要|别|不用|不想|取消|关闭).{0,12}语音|语音.{0,8}(?:不要|取消|关闭)|(?:用|只要|只用).{0,3}(?:文字|文本)|(?:文字|文本)回复",
        str(incoming or ""),
    ):
        return decision(False, 'user_requested_text')
    # 本轮插件决定只在原开关、聊天范围及用户文字要求通过后生效。
    if isinstance(turn, dict) and turn.get('delivery') in ('voice', 'text'):
        return decision(turn['delivery'] == 'voice', 'plugin_turn')
    if requested(incoming):
        return decision(True, 'explicit_voice_request')
    try:
        chance = float(config.get("Probability", 0))
    except (TypeError, ValueError):
        return decision(False, 'invalid_probability')
    if not math.isfinite(chance) or not 0 < chance <= 100:
        return decision(False, 'probability_disabled_or_invalid')
    selected = rng() < chance / 100
    return decision(selected, 'probability_hit' if selected else 'probability_miss')

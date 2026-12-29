"""附件只在精确匹配的会话中交给发送器，日志不保留标题原文。"""
from contextvars import ContextVar
import re

from bridge_log import safe_id
from sticker_transport import alias_match, result


current_job = ContextVar('sticker_navigation_job', default='-')


def job_tag(job):
    text = str(job or '')
    return text if re.fullmatch(r'[0-9a-fA-F-]{36}', text) else safe_id(text)


def rejected(log, job_id, phase, reason, error, *, draft=False, exc=None):
    log('[sticker] job=%s stage=%s result=failed reason=%s type=%s' % (
        job_tag(job_id), phase, reason, type(exc).__name__ if exc else '-'))
    return result('failed', error, draft_may_remain=draft, phase=phase, reason=reason)


def open_verified(uia, aliases, job_id, log, sleep):
    keys = list(getattr(aliases, 'search_keys', sorted(aliases)))
    kinds = getattr(aliases, 'kinds', {})
    job = job_tag(job_id)
    log('[sticker] job=%s stage=resolve candidates=%d aliases=%s' % (
        job, len(keys), ','.join('%s/%s' % (kinds.get(k, 'unknown'), safe_id(k)) for k in keys) or '-'))
    if not keys:
        conflict = getattr(aliases, 'conflict', False)
        return rejected(log, job_id, 'resolve', 'ambiguous_title' if conflict else 'no_searchable_alias',
                        'no unique searchable chat name; set a unique remark and refresh contacts')
    try:
        current = uia.current_chat()
        if not alias_match(current, keys):
            log('[sticker] job=%s stage=open kind=%s candidate=%s current=%s' % (
                job, kinds.get(keys[0], 'unknown'), safe_id(keys[0]), safe_id(current)))
            token = current_job.set(job)
            try:
                opened = uia.open_chat(keys)
            finally:
                current_job.reset(token)
            if opened is False:
                return rejected(log, job_id, 'open', 'open_failed', 'could not open target chat')
            for _ in range(8):
                sleep(0.25)
                current = uia.current_chat()
                if alias_match(current, keys):
                    break
    except Exception as exc:
        return rejected(log, job_id, 'open', 'open_failed', 'could not open target chat', exc=exc)
    current = str(current or '').strip()
    matched = alias_match(current, keys)
    log('[sticker] job=%s stage=title kind=%s current=%s match=%s' % (
        job, kinds.get(current, 'unknown'), safe_id(current), matched))
    if not matched:
        return rejected(log, job_id, 'title', 'title_mismatch', 'current chat title does not match')
    return None

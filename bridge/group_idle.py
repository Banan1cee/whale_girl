"""Independent silence-driven group opener; all durable decisions live in Node."""
import time
from send_attempt import logical_operation, bind_runtime_identity


def snapshot(runtime, chat, now=None):
    now = time.time() if now is None else now
    rows = runtime.db.get_messages(chat, limit=30) or []
    if not rows or not runtime.me:
        return None
    latest = rows[0]
    human = [row for row in rows if row.get('sender_username')
             and row.get('sender_username') != runtime.me
             and int(row.get('local_type') or 0) < 10000
             and row.get('type') not in ('系统', '系统消息', '撤回')]
    if not human:
        return None
    return dict(chat=chat, latestId='%s:%s:%s' % (latest.get('shard') or '', latest.get('local_id'), latest.get('sort_seq')),
                lastMessageAt=int(float(latest.get('create_time') or 0)*1000),
                lastHumanAt=max(int(float(row.get('create_time') or 0)*1000) for row in human),
                observedAt=int(now*1000))


def same_activity(a, b):
    return bool(a and b and all(a.get(key) == b.get(key) for key in ('chat', 'latestId', 'lastMessageAt', 'lastHumanAt')))


def run_once(runtime, G):
    if not G.GROUP_IDLE_ENABLED or runtime.foreground_is_fullscreen():
        return
    groups = tuple(G.GROUP_IDLE_GROUPS)
    activities = []
    for chat in groups:
        try:
            activity = snapshot(runtime, chat)
            if activity:
                activities.append(activity)
        except Exception as exc:
            G.log_throttled('group-idle-read', '群聊活跃状态读取失败 type=%s' % type(exc).__name__, ttl=60)
    if not activities:
        return
    base = runtime.bot_url.rsplit('/webhook', 1)[0]
    headers = {'x-whale-bridge': '1', 'x-bot-token': runtime.token or ''}
    response = G.LOCAL_HTTP.post(base+'/api/wechat/group-idle/prepare', json={'activities':activities}, headers=headers, timeout=50)
    response.raise_for_status()
    data = response.json()
    if not data.get('due'):
        if data.get('reason') == 'state_unavailable':
            G.log_throttled('group-idle-state', '群聊主动状态文件不可读，已暂停开话题；请检查 data/group-idle-state.json', ttl=300)
        return
    chat = (data.get('target') or {}).get('wxid') or ''
    ticket = data.get('ticket')
    text = str(data.get('text') or '').strip()
    before = next((item for item in activities if item['chat'] == chat), None)
    if not ticket or not text or chat not in G.GROUP_IDLE_GROUPS or not G.GROUP_IDLE_ENABLED:
        return
    if runtime.foreground_is_fullscreen() or not same_activity(before, snapshot(runtime, chat)):
        return
    name = runtime.ui_chat_name(chat, runtime.display_name(chat))
    if not name:
        return
    current = snapshot(runtime, chat)
    if not same_activity(before,current):
        return
    response = G.LOCAL_HTTP.post(base+'/api/wechat/group-idle/claim', json={'ticket':ticket,'activity':current}, headers=headers, timeout=10)
    response.raise_for_status()
    if response.json().get('allowed') is not True:
        return
    # Recheck immediately before dispatch. Claim is already durably consumed;
    # changed activity or uncertain delivery never causes an automatic resend.
    if not G.GROUP_IDLE_ENABLED or chat not in G.GROUP_IDLE_GROUPS or runtime.foreground_is_fullscreen() or not same_activity(before,snapshot(runtime,chat)):
        return
    with logical_operation(len(text)) as attempt:
        previous = attempt.result
        bound = bind_runtime_identity(attempt,runtime,chat) and bool(attempt.account_identity)
        ok = runtime.send_text(text,name,chat)
        confirmed = (ok is True and bound and attempt.effect_started and attempt.result is not previous
                     and bind_runtime_identity(attempt,runtime,chat) and attempt.result.status == 'confirmed')
    G.log('群聊冷场开话题：发送%s' % ('已确认' if confirmed else '结果未确认，本次不重发'))
    if confirmed:
        receipt={'id':'group-idle:'+str(ticket),'chat':chat,'text':text,'group':True}
        for retry in range(3):
            try:
                response=G.LOCAL_HTTP.post(base+'/api/care/sent',json=receipt,headers=headers,timeout=15)
                response.raise_for_status()
                if response.json().get('ok'):
                    break
                if retry == 2:
                    G.log_warn('群聊主动消息已发出，写入上下文失败；不会重发正文')
            except Exception:
                if retry==2:
                    G.log_warn('群聊主动消息已发出，写入上下文失败；不会重发正文')


def watch(runtime,G):
    while True:
        G.time.sleep(60)
        try:
            run_once(runtime,G)
        except Exception as exc:
            G.log_throttled('group-idle-loop','群聊冷场检查失败 type=%s' % type(exc).__name__,ttl=60)

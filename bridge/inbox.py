"""Account-scoped durable handoff. Ambiguous external effects are never replayed."""
import hashlib
import json
import os
import sqlite3
import threading
import time


RETRY_DELAYS = (1, 2, 4, 8, 16, 16, 16, 16)


def definitely_not_submitted(exc):
    """Only retry failures known to precede the first request byte."""
    from desktop_pipe import DesktopPipeError
    if isinstance(exc, DesktopPipeError):
        return getattr(exc, 'before_write', False) is True
    if isinstance(exc, ConnectionRefusedError):
        return True
    try:
        from requests.exceptions import ConnectTimeout, ConnectionError as HTTPConnectionError
        from urllib3.exceptions import MaxRetryError, NewConnectionError
    except ImportError:
        return False
    if isinstance(exc, (ConnectTimeout, NewConnectionError)):
        return True
    # A generic ConnectionError also covers resets after a successful write.
    if isinstance(exc, HTTPConnectionError) and exc.args:
        exc = exc.args[0]
    return isinstance(exc, MaxRetryError) and isinstance(exc.reason, NewConnectionError)


class InboxWriteError(RuntimeError):
    pass


class Inbox:
    def __init__(self, directory, account):
        os.makedirs(directory, exist_ok=True)
        name = hashlib.sha256(str(account).encode()).hexdigest()[:24]
        self.lock = threading.RLock()
        self.db = sqlite3.connect(os.path.join(directory, name + '.sqlite'), check_same_thread=False)
        self.db.execute('PRAGMA journal_mode=WAL')
        self.db.execute('PRAGMA synchronous=FULL')
        self.db.execute('PRAGMA secure_delete=ON')
        self.db.execute("CREATE TABLE IF NOT EXISTS inbox (id TEXT PRIMARY KEY, body TEXT, state TEXT, at REAL)")
        with self.db:
            self.db.execute("CREATE TABLE IF NOT EXISTS inbox_retry "
                            "(id TEXT PRIMARY KEY, retries INTEGER NOT NULL, retry_at REAL NOT NULL)")
            self.db.execute("UPDATE inbox SET state='uncertain',body=NULL WHERE state='sending'")
            self.db.execute("UPDATE inbox SET state='pending' WHERE state='processing'")
            self.db.execute("DELETE FROM inbox_retry WHERE NOT EXISTS "
                            "(SELECT 1 FROM inbox WHERE id=inbox_retry.id AND state='pending')")
        self.active = set()
        self.deferred = {}

    def accept(self, msg):
        try:
            identity = [msg.get(k) for k in ('username', 'shard', 'local_id', 'sort_seq')]
            if identity[2] is None:
                raise ValueError('missing message identity')
            key = hashlib.sha256(json.dumps(identity, ensure_ascii=False).encode()).hexdigest()
            body = json.dumps(msg, ensure_ascii=False)
            with self.lock, self.db:
                self.db.execute("INSERT OR IGNORE INTO inbox VALUES (?,?,'pending',?)", (key, body, time.time()))
            return key
        except Exception as exc:
            raise InboxWriteError(type(exc).__name__) from exc

    def pending(self, limit=100):
        with self.lock:
            for key, state in list(self.deferred.items()):
                self.transition([key], state)
                self.deferred.pop(key, None)
            rows = self.db.execute(
                "SELECT i.id,i.body,COALESCE(r.retries,0) FROM inbox i LEFT JOIN inbox_retry r ON r.id=i.id "
                "WHERE i.state='pending' AND (r.retry_at IS NULL OR r.retry_at<=?) ORDER BY i.at,i.rowid LIMIT ?",
                (time.time(), limit + len(self.active))).fetchall()
            result = []
            for key, body, retries in rows:
                if key not in self.active:
                    msg = json.loads(body)
                    msg['_inbox_ids'] = [key]
                    msg['_inbox_retries'] = retries
                    result.append(msg)
                    self.active.add(key)
                    if len(result) >= limit:
                        break
            return result

    def transition(self, ids, state):
        if not ids:
            return
        if state in ('pending', 'retry'):
            return self._retry_unsubmitted(ids, before_send=state == 'pending')
        terminal = state in ('done', 'expired', 'uncertain')
        with self.lock:
            with self.db:
                for key in ids:
                    if terminal:
                        self.db.execute('DELETE FROM inbox_retry WHERE id=?', (key,))
                        self.db.execute('UPDATE inbox SET state=?,body=NULL WHERE id=?', (state, key))
                    else:
                        self.db.execute('UPDATE inbox SET state=? WHERE id=?', (state, key))
            if terminal:
                self.active.difference_update(ids)

    def _retry_unsubmitted(self, ids, *, before_send):
        """Commit pending + backoff together before releasing a claimed batch."""
        expired = 0
        released = []
        with self.lock:
            now = time.time()
            with self.db:
                for key in ids:
                    row = self.db.execute(
                        "SELECT i.state,COALESCE(r.retries,0) FROM inbox i LEFT JOIN inbox_retry r ON r.id=i.id "
                        "WHERE i.id=? AND i.body IS NOT NULL", (key,)).fetchone()
                    if row is None:
                        continue
                    state, retries = row
                    # 单纯退还占位不算失败，也不能把可能已发送的消息改回 pending。
                    if before_send and state == 'pending':
                        released.append(key)
                        continue
                    if state != ('processing' if before_send else 'sending'):
                        continue
                    released.append(key)
                    if retries >= len(RETRY_DELAYS):
                        expired += 1
                        self.db.execute("DELETE FROM inbox_retry WHERE id=?", (key,))
                        self.db.execute("UPDATE inbox SET state='expired',body=NULL WHERE id=?", (key,))
                    else:
                        # 处理阶段首次失败立即重试；记住重放身份，避免被 45 秒查重误拦。
                        delay = 0 if before_send and retries == 0 else RETRY_DELAYS[retries]
                        self.db.execute(
                            "INSERT OR REPLACE INTO inbox_retry VALUES (?,?,?)",
                            (key, retries + 1, now + delay))
                        self.db.execute("UPDATE inbox SET state='pending' WHERE id=?", (key,))
            self.active.difference_update(released)
        return expired

    def defer(self, ids, state):
        with self.lock:
            for key in ids:
                self.deferred[key] = state
            self.active.difference_update(ids)

    def release(self, ids):
        with self.lock:
            self.active.difference_update(ids)

    def snapshot(self):
        with self.lock:
            return dict(self.db.execute('SELECT state,COUNT(*) FROM inbox GROUP BY state').fetchall())

    def prune(self, retention=7 * 86400):
        with self.lock, self.db:
            self.db.execute("DELETE FROM inbox WHERE body IS NULL AND at < ?", (time.time() - retention,))
        with self.lock:
            self.db.execute("PRAGMA wal_checkpoint(TRUNCATE)")


def durable_listener(base, log=None):
    class DurableListener(base):
        def add_listener(self, user, callback):
            # Newly discovered chats must include the message that created the
            # session. Initial startup retains upstream watermark semantics.
            if getattr(self, '_thread', None) is not None and user not in self._watermark:
                self._watermark[user] = 0
            return super().add_listener(user, callback)

        def _run_callbacks(self, cbs, msg):
            # The upstream commits even after retries exhaust. A failed durable
            # write must block this chat until storage recovers or shutdown.
            failures = 0
            while not self._stop.is_set():
                try:
                    for cb in cbs:
                        cb(msg, self)
                    return True
                except InboxWriteError:
                    failures += 1
                    if log and (failures == 1 or failures % 60 == 0):
                        log('本地收件写入失败，暂停该会话水位确认并重试（%d 次）' % failures)
                    self._stop.wait(1)
            # The worker must not commit a failed handoff during shutdown.
            raise RuntimeError('durable handoff interrupted')
    return DurableListener

"""Listener-only discovery cache and measured adaptive polling (no vendor edits)."""
import threading
import time


class ListenerDB:
    def __init__(self, db, discovery_seconds=15, idle_seconds=2, clock=None):
        self.db = db
        self.clock = clock or time.monotonic
        self.discovery_seconds = discovery_seconds
        self.idle_seconds = idle_seconds
        self._sessions = None
        self._discovery_due = 0
        self._next = {}
        self._active_until = {}
        self._lock = threading.Lock()
        self.stats = dict(sessionQueries=0, messageQueries=0, idleSkips=0, querySeconds=0.0)

    def __getattr__(self, name):
        return getattr(self.db, name)

    def get_sessions(self, limit=500):
        with self._lock:
            now = self.clock()
            if self._sessions is None or now >= self._discovery_due:
                started = self.clock()
                rows = self.db.get_sessions(limit=limit)
                self.stats['querySeconds'] += self.clock() - started
                self.stats['sessionQueries'] += 1
                self._sessions = rows
                self._discovery_due = now + self.discovery_seconds
            return self._sessions

    def get_new_messages(self, user, since_seq=0, **kwargs):
        now = self.clock()
        if now < self._next.get(user, 0):
            self.stats['idleSkips'] += 1
            return []
        started = self.clock()
        rows = self.db.get_new_messages(user, since_seq=since_seq, **kwargs)
        self.stats['querySeconds'] += self.clock() - started
        self.stats['messageQueries'] += 1
        if rows:
            self._active_until[user] = now + 30
        self._next[user] = now if now < self._active_until.get(user, 0) else now + self.idle_seconds
        return rows

    def snapshot(self):
        return dict(self.stats)

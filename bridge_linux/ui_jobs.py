"""Persistent single-writer UI jobs with fail-closed uncertain states."""

from __future__ import annotations

import hashlib
import math
import threading
import time
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Callable, Iterable, Mapping

from .paths import ui_jobs_file
from .state_store import read_json, write_json

JOB_VERSION = 1
ACTIVE_STATES = frozenset({"claimed", "sending"})
TERMINAL_STATES = frozenset({"confirmed", "uncertain", "failed", "cancelled"})


class UiJobError(RuntimeError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


def _job_id(target_id: str, idempotency_key: str) -> str:
    digest = hashlib.sha256(
        f"{target_id}\0{idempotency_key}".encode("utf-8")
    ).hexdigest()[:32]
    return f"job:{digest}"


def text_job_rows(job: dict, jobs: Iterable[dict], messages: Iterable[dict], *,
                  target_username: str) -> list[dict]:
    """Accept only fresh, unclaimed text evidence near the actual submission."""
    from .messages import message_key
    submitted = job.get("submittedAt")
    count = len(job.get("bubbles") or [])
    # 旧任务仅有整单时间戳，不能据此推断所有分段都已提交。
    attempted = job.get("submittedBubbles", 1)
    if (not target_username or type(submitted) not in (int, float) or submitted <= 0
            or not math.isfinite(submitted) or not count
            or type(attempted) is not int or attempted != count):
        return []
    end = submitted + min(300, 30 + 10 * count)
    used = {key for other in jobs if other.get("id") != job.get("id")
            and other.get("status") == "confirmed" and other.get("targetId") == job.get("targetId")
            for key in (other.get("evidence") or {}).get("matchedMessageIds", [])}
    return [row for row in messages if row.get("username") == target_username
            and (row.get("msg_id") or (row.get("shard") and row.get("local_id")))
            and type(row.get("create_time")) in (int, float) and submitted - 60 <= row["create_time"] <= end
            and message_key(row) not in used and row.get("type", "文本") == "文本"
            and row.get("content") != "[文本]"]


class UiJobStore:
    def __init__(
        self,
        path: Path | None = None,
        *,
        clock: Callable[[], float] = time.time,
    ):
        self.path = Path(path or ui_jobs_file())
        self.clock = clock
        self._thread_lock = threading.RLock()
        self._state = self._load()

    def _default(self) -> dict[str, Any]:
        return {
            "version": JOB_VERSION,
            "paused": False,
            "pauseReason": "",
            "jobs": {},
        }

    def _load(self) -> dict[str, Any]:
        value = read_json(self.path, self._default())
        if not isinstance(value, dict) or value.get("version") != JOB_VERSION:
            return self._default()
        jobs = value.get("jobs")
        if not isinstance(jobs, dict):
            return self._default()
        return {
            **self._default(),
            **value,
            "paused": bool(value.get("paused", False)),
            "jobs": jobs,
        }

    @contextmanager
    def _locked(self):
        with self._thread_lock:
            lock_file = None
            try:
                self.path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
                lock_file = (self.path.parent / (self.path.name + ".lock")).open("a+")
                try:
                    import fcntl

                    fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX)
                except ImportError:
                    pass
                self._state = self._load()
                yield
                write_json(self.path, self._state)
            finally:
                if lock_file is not None:
                    try:
                        import fcntl

                        fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)
                    except (ImportError, OSError):
                        pass
                    lock_file.close()

    def pause(self, reason: str) -> None:
        with self._locked():
            self._state["paused"] = True
            self._state["pauseReason"] = str(reason or "manual_control")[:160]

    def resume(self) -> None:
        with self._locked():
            self._state["paused"] = False
            self._state["pauseReason"] = ""

    def create(
        self,
        *,
        target_id: str,
        target_title: str,
        bubbles: Iterable[str],
        baseline: Mapping[str, Any] | Iterable[Any],
        idempotency_key: str,
    ) -> dict[str, Any]:
        clean_bubbles = [str(item) for item in bubbles if str(item).strip()]
        if not target_id or not target_title or not clean_bubbles or not idempotency_key:
            raise UiJobError("job_invalid", "target, bubbles, and idempotency key are required")
        job_id = _job_id(target_id, idempotency_key)
        with self._locked():
            existing = self._state["jobs"].get(job_id)
            if isinstance(existing, dict):
                return dict(existing)
            now = self.clock()
            job = {
                "id": job_id,
                "targetId": str(target_id),
                "targetTitle": str(target_title),
                "bubbles": clean_bubbles,
                "baseline": baseline,
                "status": "pending",
                "owner": "",
                "claimExpiresAt": 0.0,
                "createdAt": now,
                "updatedAt": now,
                "submittedAt": 0.0,
                "reason": "",
                "evidence": {},
            }
            self._state["jobs"][job_id] = job
            return dict(job)

    def get(self, job_id: str) -> dict[str, Any] | None:
        value = self._load()["jobs"].get(str(job_id))
        return dict(value) if isinstance(value, dict) else None

    def _expire_locked(self) -> None:
        now = self.clock()
        for job in self._state["jobs"].values():
            if not isinstance(job, dict):
                continue
            status = str(job.get("status") or "")
            if status == "claimed" and float(job.get("claimExpiresAt") or 0) <= now:
                job.update({
                    "status": "pending",
                    "owner": "",
                    "claimExpiresAt": 0.0,
                    "reason": "claim_expired",
                    "updatedAt": now,
                })
            elif status == "sending" and float(job.get("claimExpiresAt") or 0) <= now:
                job.update({
                    "status": "uncertain",
                    "owner": "",
                    "claimExpiresAt": 0.0,
                    "reason": "sending_lease_expired",
                    "updatedAt": now,
                })

    def claim(self, job_id: str, owner: str, *, ttl_seconds: int = 30) -> dict[str, Any]:
        owner = str(owner or "").strip()
        if not owner:
            raise UiJobError("owner_required", "job owner is required")
        if not 10 <= int(ttl_seconds) <= 300:
            raise UiJobError("lease_invalid", "job lease must be 10-300 seconds")
        with self._locked():
            if self._state["paused"]:
                raise UiJobError("ui_paused", "automatic UI writes are paused")
            self._expire_locked()
            job = self._state["jobs"].get(str(job_id))
            if not isinstance(job, dict):
                raise UiJobError("job_unknown", "UI job does not exist")
            if any(
                item.get('status') in ACTIVE_STATES and item.get('id') != job_id
                for item in self._state['jobs'].values() if isinstance(item, dict)
            ):
                raise UiJobError('ui_writer_busy', 'another UI job already owns the editor')
            status = str(job.get("status") or "")
            if status == "uncertain":
                raise UiJobError("job_uncertain", "uncertain jobs are never automatically retried")
            if status == "sending":
                raise UiJobError("job_sending", "another writer crossed the submit boundary")
            if status not in {"pending", "failed"}:
                raise UiJobError("job_not_claimable", "UI job is not claimable")
            now = self.clock()
            job.update({
                "status": "claimed",
                "owner": owner,
                "claimExpiresAt": now + int(ttl_seconds),
                "reason": "",
                "updatedAt": now,
            })
            return dict(job)

    def mark_sending(self, job_id: str, owner: str, *, submit_method: str,
                     baseline: Mapping[str, Any] | None = None) -> dict[str, Any]:
        with self._locked():
            job = self._state["jobs"].get(str(job_id))
            if not isinstance(job, dict):
                raise UiJobError("job_unknown", "UI job does not exist")
            if job.get("status") != "claimed" or job.get("owner") != owner:
                raise UiJobError("job_not_owned", "UI job claim is not owned by this writer")
            if float(job.get("claimExpiresAt") or 0) <= self.clock():
                raise UiJobError("job_claim_expired", "UI job claim expired before submission")
            now = self.clock()
            if baseline is not None:
                # 预检失败后可重新领取。只保留本次导航结束后、首次提交前的基线。
                job.update(baseline=dict(baseline), submittedBubbles=0)
            job.update({
                "status": "sending",
                "submittedAt": now,
                "submitMethod": str(submit_method or "auto"),
                "updatedAt": now,
            })
            return dict(job)

    def note_submitted_bubble(self, job_id: str, owner: str) -> dict[str, Any]:
        with self._locked():
            job = self._state["jobs"].get(job_id)
            if not job or job.get("status") != "sending" or job.get("owner") != owner:
                raise UiJobError("job_not_owned", "UI job submission is not owned by this writer")
            count = job["submittedBubbles"] + 1
            if count > len(job["bubbles"]):
                raise UiJobError("job_already_submitted", "all bubbles have already been submitted")
            job.update(submittedBubbles=count, updatedAt=self.clock())
            return dict(job)

    def complete(
        self,
        job_id: str,
        owner: str,
        *,
        status: str,
        reason: str,
        evidence: Mapping[str, Any] | None = None,
    ) -> dict[str, Any]:
        if status not in TERMINAL_STATES:
            raise UiJobError("job_status_invalid", "terminal job status is required")
        with self._locked():
            job = self._state["jobs"].get(str(job_id))
            if not isinstance(job, dict):
                raise UiJobError("job_unknown", "UI job does not exist")
            if job.get("owner") != owner:
                raise UiJobError("job_not_owned", "UI job claim is not owned by this writer")
            if job.get("status") not in ACTIVE_STATES:
                raise UiJobError("job_not_active", "UI job is no longer active")
            now = self.clock()
            job.update({
                "status": status,
                "reason": str(reason or status)[:160],
                "evidence": dict(evidence or {}),
                "owner": "",
                "claimExpiresAt": 0.0,
                "updatedAt": now,
            })
            return dict(job)

    def reconcile_send(self, job_id: str, *, target_id: str, target_username: str,
                       own_username: str, messages: Iterable[dict[str, Any]],
                       strict_window: bool = False) -> dict[str, Any]:
        from .readback import SendBaseline, confirm_send

        with self._locked():
            job = self._state['jobs'].get(str(job_id))
            if not isinstance(job, dict) or job.get('targetId') != target_id:
                raise UiJobError('job_target_mismatch', 'readback target does not match the job')
            if job.get('status') != 'uncertain':
                raise UiJobError('job_not_uncertain', 'only uncertain submissions need reconciliation')
            stored = job.get('baseline') or {}
            cursor = stored.get('cursor')
            if not isinstance(cursor, list) or len(cursor) != 4 or not target_username:
                raise UiJobError('job_baseline_invalid', 'a verified send baseline is required')
            before = SendBaseline(tuple(cursor), frozenset(stored.get('messageKeys') or []))
            if strict_window:
                messages = text_job_rows(job, self._state['jobs'].values(), messages,
                                         target_username=target_username)
            evidence = confirm_send(before, messages, own_username=own_username,
                                    bubbles=job['bubbles'], submitted=True,
                                    target_username=target_username)
            if evidence['status'] == 'confirmed':
                job.update(status='confirmed', reason='late_database_confirmation',
                           evidence=evidence, owner='', claimExpiresAt=0.0, updatedAt=self.clock())
            return dict(job)

    def reconcile_media_send(
        self, job_id: str, *, target_id: str, target_username: str,
        own_username: str, messages: Iterable[dict[str, Any]], kinds: Iterable[str],
    ) -> dict[str, Any]:
        from .readback import SendBaseline, confirm_media_send

        with self._locked():
            job = self._state['jobs'].get(str(job_id))
            if not isinstance(job, dict) or job.get('targetId') != target_id:
                raise UiJobError('job_target_mismatch', 'readback target does not match the job')
            if job.get('status') != 'uncertain':
                raise UiJobError('job_not_uncertain', 'only uncertain submissions need reconciliation')
            stored = job.get('baseline')
            cursor = stored.get('cursor') if isinstance(stored, dict) else None
            message_keys = stored.get('messageKeys') if isinstance(stored, dict) else None
            if (
                not isinstance(cursor, list) or len(cursor) != 4
                or any(type(value) is not int for value in cursor[:3])
                or not isinstance(cursor[3], str)
                or not isinstance(message_keys, list)
                or any(not isinstance(key, str) for key in message_keys)
                or not target_username or not own_username
            ):
                raise UiJobError('job_baseline_invalid', 'a verified send baseline is required')
            before = SendBaseline(tuple(cursor), frozenset(message_keys))
            evidence = confirm_media_send(
                before,
                (row for row in messages if row.get('username') == target_username),
                own_username=own_username,
                kinds=kinds,
                submitted=True,
                target_username=target_username,
            )
            if evidence['status'] == 'confirmed':
                job.update(status='confirmed', reason='late_database_confirmation',
                           evidence=evidence, owner='', claimExpiresAt=0.0, updatedAt=self.clock())
            return dict(job)

    def snapshot(self) -> dict[str, Any]:
        with self._locked():
            self._expire_locked()
            return {
                "paused": bool(self._state["paused"]),
                "pauseReason": str(self._state["pauseReason"] or ""),
                "jobs": [
                    dict(job)
                    for job in sorted(
                        self._state["jobs"].values(),
                        key=lambda item: float(item.get("updatedAt") or 0),
                        reverse=True,
                    )
                ],
            }

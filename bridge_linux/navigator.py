"""Deterministic navigation and single-submit send orchestration."""

from __future__ import annotations

import time
from dataclasses import dataclass
from typing import Any, Callable, Iterable

from .a11y_bus import A11yBus
from .atspi import AtspiBridgeError, AtspiWechat
from .catalog import CatalogError, ChatCatalog, ChatTarget
from .readback import SendBaseline, confirm_send
from .runtime_control import ControlLease, automatic_ui_write
from .ui_jobs import UiJobError, UiJobStore


@dataclass(frozen=True)
class NavigationResult:
    target: ChatTarget
    title: str
    searched: bool
    elapsedSeconds: float

    def as_dict(self) -> dict[str, Any]:
        return {
            "targetId": self.target.stable_id,
            "title": self.title,
            "searched": self.searched,
            "elapsedSeconds": round(self.elapsedSeconds, 3),
        }


class AtspiNavigationAdapter:
    """Adapter around the existing AT-SPI bridge; tests can replace it."""

    def __init__(self, client: AtspiWechat | None = None):
        self.client = client or AtspiWechat()
        self.bus = A11yBus(self.client)

    def current_title(self) -> str:
        from .atspi import infer_current_chat

        return infer_current_chat(self.client.find_application())

    def selected_row(self) -> str:
        from .atspi import _walk
        import gi

        gi.require_version('Atspi', '2.0')
        from gi.repository import Atspi

        selected = []
        for item in _walk(self.client.find_application()):
            if item.role not in {'list item', 'table row'}:
                continue
            states = item.node.get_state_set()
            if states is not None and states.contains(Atspi.StateType.SELECTED):
                selected.append(item.name.strip())
        if len(selected) != 1:
            raise AtspiBridgeError('selected_row_unverified', 'cannot verify one selected conversation')
        return selected[0]

    def visible_titles(self) -> list[str]:
        from .atspi import _name, _role, _walk

        app = self.client.find_application()
        values = []
        for node in _walk(app):
            if _role(node.node) in {"list item", "table row"} and _name(node.node).strip():
                values.append(_name(node.node).strip())
        return values

    def search(self, title: str) -> list[str]:
        from .atspi import (
            _action,
            _action_count,
            _click_action_index,
            _editable,
            _normalize_title,
            _walk,
        )

        app = self.client.find_application()
        search = next(
            (
                item for item in _walk(app)
                if item.role in {"entry", "text"}
                and _editable(item.node) is not None
                and _normalize_title(item.name) in {"search", "find", "搜索", "搜一搜"}
            ),
            None,
        )
        if search is None:
            raise AtspiBridgeError("search_unavailable", "WeChat search input is unavailable")
        editable = _editable(search.node)
        editable.set_text_contents(str(title))
        time.sleep(0.35)
        matches = []
        for item in _walk(app):
            if item.role not in {"list item", "table row"}:
                continue
            if _normalize_title(item.name) == _normalize_title(title):
                matches.append(item)
        if len(matches) > 1:
            raise AtspiBridgeError("search_ambiguous", "search returned more than one exact conversation")
        if not matches:
            return []
        action = _action(matches[0].node)
        click_index = _click_action_index(matches[0].node)
        if action is None or _action_count(matches[0].node) < 1 or click_index is None:
            raise AtspiBridgeError("session_activate_unavailable", "conversation row cannot be activated")
        action.do_action(click_index)
        time.sleep(0.25)
        return [matches[0].name]

    def scroll(self) -> bool:
        raise AtspiBridgeError("scroll_unavailable", "session-list scrolling is not certified")


class Navigator:
    def __init__(
        self,
        catalog: ChatCatalog,
        *,
        adapter: Any | None = None,
        jobs: UiJobStore | None = None,
        control: ControlLease | None = None,
        clock: Callable[[], float] = time.time,
    ):
        self.catalog = catalog
        self.adapter = adapter or AtspiNavigationAdapter()
        self.jobs = jobs or UiJobStore()
        self.control = control or ControlLease()
        self.clock = clock

    @automatic_ui_write
    def select(self, stable_id: str, *, max_scrolls: int = 3) -> NavigationResult:
        started = self.clock()
        target = self.catalog.resolve(stable_id)
        if not self.catalog.uniqueness(target):
            raise CatalogError("target_ambiguous", "conversation title is not unique")
        current = self.adapter.current_title()
        selected = self.adapter.selected_row()
        searched = False
        if target.title not in {current, selected}:
            visible = self.adapter.visible_titles()
            exact_count = visible.count(target.title)
            if exact_count > 1:
                raise CatalogError("target_ambiguous", "multiple visible rows match the target title")
            if exact_count == 1:
                self.adapter.search(target.title)
                searched = True
            else:
                hits = self.adapter.search(target.title)
                searched = True
                if hits.count(target.title) != 1:
                    for _attempt in range(max_scrolls):
                        if self.adapter.scroll():
                            break
                    raise CatalogError("target_not_found", "conversation was not found exactly once")
        current = self.adapter.current_title()
        selected = self.adapter.selected_row()
        if target.title != current or target.title != selected:
            raise AtspiBridgeError(
                "selection_not_verified",
                "conversation title and selected row do not both match",
            )
        return NavigationResult(
            target=target,
            title=current,
            searched=searched,
            elapsedSeconds=max(0.0, self.clock() - started),
        )

    @automatic_ui_write
    def send_once(
        self,
        *,
        stable_id: str,
        bubbles: Iterable[str],
        own_username: str,
        idempotency_key: str,
        capture_baseline: Callable[[], SendBaseline],
        read_after: Callable[[], Iterable[dict[str, Any]]],
        submit: Callable[[str, str], Any] | None = None,
        owner: str = "bridge",
        verify_timeout: float = 6.0,
    ) -> dict[str, Any]:
        if not self.control.auto_allowed():
            raise AtspiBridgeError("manual_control_active", "automatic UI writes are paused")
        target = self.catalog.resolve(stable_id)
        expected = [str(item) for item in bubbles if str(item).strip()]
        if not expected:
            raise AtspiBridgeError("empty_text", "message text is empty")
        before = capture_baseline()
        job = self.jobs.create(
            target_id=target.stable_id,
            target_title=target.title,
            bubbles=expected,
            baseline={"cursor": list(before.cursor), "messageKeys": sorted(before.message_keys)},
            idempotency_key=idempotency_key,
        )
        if job.get("status") == "uncertain":
            raise UiJobError("job_uncertain", "uncertain jobs are never automatically retried")
        claimed = self.jobs.claim(str(job["id"]), owner)
        sending = self.jobs.mark_sending(
            str(claimed["id"]),
            owner,
            submit_method="atspi",
        )
        submitted = False
        try:
            self.select(stable_id)
            submit_result = None
            for index, text in enumerate(expected):
                if submit is not None:
                    submit_result = submit(text, target.title)
                else:
                    submit_result = self.adapter.client.send_text(text, target.title)
                status = str(getattr(submit_result, "status", "sent"))
                submitted = submitted or status in {"sent", "uncertain"}
                if status not in {"sent"}:
                    break
            deadline = self.clock() + max(1.0, float(verify_timeout))
            evidence = {}
            while True:
                evidence = confirm_send(
                    before,
                    read_after(),
                    own_username=own_username,
                    bubbles=expected,
                    submitted=submitted,
                    target_username=target.username,
                )
                if evidence["status"] == "confirmed" or self.clock() >= deadline:
                    break
                time.sleep(0.4)
            final_status = str(evidence["status"])
            completed = self.jobs.complete(
                str(sending["id"]),
                owner,
                status=final_status,
                reason=str(evidence.get("reason") or final_status),
                evidence=evidence,
            )
            return {"job": completed, "navigation": target.as_dict(), "readback": evidence}
        except Exception as exc:
            terminal = "uncertain" if submitted else "failed"
            try:
                self.jobs.complete(
                    str(sending["id"]),
                    owner,
                    status=terminal,
                    reason=str(getattr(exc, "code", type(exc).__name__)),
                )
            except UiJobError:
                pass
            raise

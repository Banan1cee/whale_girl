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

    def _rows(self):
        from .atspi import _walk
        from .login import _visible

        items = list(_walk(self.client.find_application()))
        lists = [item for item in items if item.role == 'list'
                 and item.name.strip().casefold() in {'会话', 'chats', 'conversations', '搜索结果', 'search results'}
                 and _visible(item.node)]
        return [item for item in items if item.role in {'list item', 'table row'}
                and _visible(item.node) and any(
                    item.path[:len(parent.path)] == parent.path for parent in lists)]

    @staticmethod
    def _row_title(item):
        # Qt appends the message preview after a newline in the row's accessible name.
        return item.name.split('\n', 1)[0].strip()

    def selected_row(self) -> str:
        import gi

        gi.require_version('Atspi', '2.0')
        from gi.repository import Atspi

        selected = []
        for item in self._rows():
            states = item.node.get_state_set()
            if states is not None and states.contains(Atspi.StateType.SELECTED):
                selected.append(self._row_title(item))
        if not selected:
            return ''
        if len(selected) != 1:
            raise AtspiBridgeError('selected_row_unverified', 'cannot verify one selected conversation')
        return selected[0]

    def visible_titles(self) -> list[str]:
        return [self._row_title(item) for item in self._rows() if self._row_title(item)]

    def _activate(self, title: str) -> bool:
        from .atspi import _action, _bounds, _click_action_index, _mouse_click, _walk
        from .login import _visible
        from .x11 import X11WindowController, map_atspi_bounds

        def exact():
            return [item for item in self._rows() if self._row_title(item) == title]

        matches = exact()
        if len(matches) > 1:
            raise AtspiBridgeError('search_ambiguous', 'more than one exact conversation')
        if not matches:
            return False
        click_index = _click_action_index(matches[0].node)
        if click_index is not None:
            if _action(matches[0].node).do_action(click_index) is False:
                raise AtspiBridgeError('session_activate_rejected', 'conversation activation rejected')
        else:
            from .settings import load_config, text_method
            if text_method(load_config()) == 'action':
                raise AtspiBridgeError('session_action_required', '后台严格模式不使用鼠标切换会话')

            def row_frame(app, row):
                frames = [item for item in _walk(app) if item.role == 'frame'
                          and _visible(item.node) and row.path[:len(item.path)] == item.path]
                if len(frames) != 1:
                    raise AtspiBridgeError('session_frame_ambiguous', 'conversation frame is not unique')
                return frames[0].path, _bounds(frames[0].node)

            application = self.client.find_application()
            pid = application.get_process_id()
            frame_path, frame_bounds = row_frame(application, matches[0])
            controller = X11WindowController()
            window = controller.activate(controller.find_main_window(pid, frame_bounds=frame_bounds))
            matches = exact()
            fresh = self.client.find_application()
            if (len(matches) != 1 or fresh.get_process_id() != pid
                    or row_frame(fresh, matches[0]) != (frame_path, frame_bounds)):
                raise AtspiBridgeError('session_changed', 'conversation changed before activation')
            target = matches[0]
            bounds = map_atspi_bounds(frame_bounds, _bounds(target.node), window.bounds)
            controller.assert_foreground(window)
            if not _mouse_click(bounds):
                raise AtspiBridgeError('session_activate_rejected', 'conversation activation rejected')
        time.sleep(.25)
        return True

    def search(self, title: str) -> list[str]:
        from .atspi import (
            _editable,
            _normalize_title,
            _walk,
        )

        app = self.client.find_application()
        if self._activate(title):
            return [title]
        from .login import _visible
        search = next(
            (
                item for item in _walk(app)
                if item.role in {"entry", "text"}
                and _visible(item.node)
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
        return [title] if self._activate(title) else []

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
        if current != target.title or selected != target.title:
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
            job = self.jobs.reconcile_send(str(job['id']), target_id=target.stable_id,
                target_username=target.username, own_username=own_username, messages=read_after())
            if job.get('status') != 'confirmed':
                raise UiJobError("job_uncertain", "uncertain jobs are never automatically retried")
        if job.get('status') == 'confirmed':
            return {'job': job, 'navigation': target.as_dict(), 'readback': job.get('evidence') or {}}
        claimed = self.jobs.claim(str(job["id"]), owner, ttl_seconds=300)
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

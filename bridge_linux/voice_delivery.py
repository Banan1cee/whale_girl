"""Desktop voice replies. Keep provider imports optional for server-only packages."""

from __future__ import annotations

import random
import tempfile
import time
from pathlib import Path

from . import voice_tests
from .atspi import is_filehelper_title
from .media import VoicePressSender
from .paths import data_home, runtime_home
from .readback import baseline, confirm_media_send
from .state_store import secure_dir


def _settings():
    if not (data_home() / 'voice-send.json').is_file():
        return {}
    try:
        from .voice_settings import load_settings

        return load_settings()
    except (ImportError, OSError, ValueError):
        return {}


class VoiceDelivery:
    """Select only fresh replies. Never synthesize an old outbox item on restart."""

    def __init__(self, client, navigator, can_submit, rows, own_username):
        self.sender = VoicePressSender(client)
        self.navigator = navigator
        self.can_submit = can_submit
        self.rows = rows
        self.own_username = own_username
        self.failures = 0
        self.retry_after = 0

    def choose(self, incoming, is_group, response):
        if (
            not self.navigator
            or time.monotonic() < self.retry_after
            or any(response.get(name) for name in ("commandType", "separateText", "error", "stickerOnly"))
        ):
            return None
        settings = _settings()
        if not settings.get("Enabled"):
            return None
        from bridge.voice_policy import choose

        turn = response.get("voice")
        if not choose(settings, incoming, is_group, random.random, turn=turn):
            return None
        return settings, turn.get("instructions") if isinstance(turn, dict) else None

    def poll_tests(self, catalog):
        def test(provider, allowed, report):
            from bridge.voice_media import LOCAL_PROVIDER

            settings = _settings()
            if (
                not settings.get("Enabled")
                or provider == LOCAL_PROVIDER
                or provider != settings.get("Provider")
            ):
                return "cancelled"
            target = catalog.resolve_username("filehelper")
            if target.username != "filehelper" or not is_filehelper_title(target.title):
                return "failed"
            return self.deliver(
                target, voice_tests.TEXT, (settings, None), allowed=allowed, report=report, test=True
            )

        voice_tests.poll(test)

    def deliver(
        self,
        target,
        text,
        plan,
        *,
        reserve=None,
        allowed=lambda: True,
        report=lambda message: None,
        test=False,
        verify_seconds=6,
    ):
        """After starting the native recorder, never fall back to a second message."""
        settings, instructions = plan
        recording = False
        before = None

        def cancelled():
            return not allowed() or _settings() != settings

        def permitted():
            return not cancelled() and self.can_submit()

        def reserve_recording():
            nonlocal recording, before
            if not permitted():
                raise RuntimeError('cancelled')
            before = baseline(self.rows(target.username))
            if reserve:
                reserve(before)
            recording = True

        try:
            from bridge.voice_policy import TEST_SYNTH_LIMIT

            from .voice_settings import DEVICE, endpoints, synthesize

            if not permitted() or not settings.get("Enabled"):
                return "cancelled"
            if settings.get("Device") != DEVICE or not endpoints()[0]:
                return "failed"
            report("正在合成测试语音")
            with tempfile.TemporaryDirectory(dir=secure_dir(runtime_home()), prefix="voice-") as directory:
                path = Path(directory) / "voice.wav"
                synthesize(
                    settings, text, path, instructions=instructions, limit=TEST_SYNTH_LIMIT if test else 90
                )
                if not permitted():
                    return "cancelled"
                report("正在核对会话和录音设备")
                self.navigator.select(target.stable_id)
                if not permitted():
                    return "cancelled"
                report("正在录音，切勿切换会话")
                outcome = self.sender.send(
                    path,
                    target.title,
                    can_submit=self.can_submit,
                    before_record=reserve_recording,
                    cancelled=cancelled,
                )
                if not recording or outcome.get('status') != 'submitted':
                    return "uncertain" if recording else "failed"
            report("正在回读文件传输助手的发送结果")
            deadline = time.monotonic() + verify_seconds
            while self.can_submit():
                evidence = confirm_media_send(
                    before,
                    self.rows(target.username),
                    own_username=self.own_username,
                    kinds=("语音", "voice"),
                    submitted=True,
                    target_username=target.username,
                )
                if evidence.get("status") == "confirmed":
                    self.failures = self.retry_after = 0
                    return "confirmed"
                if time.monotonic() >= deadline:
                    break
                time.sleep(0.4)
            return "uncertain"
        except Exception as exc:
            # Never log provider responses, keys, paths, utterances or contact names.
            print(
                f"[voice] stage={'recording' if recording else 'prepare'} result={type(exc).__name__}",
                flush=True,
            )
            if not test:
                self.failures += 1
                if self.failures >= 2:
                    self.retry_after = time.monotonic() + 300
            if recording:
                return "uncertain"
            return "cancelled" if cancelled() else "failed"

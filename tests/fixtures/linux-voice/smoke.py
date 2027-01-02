"""Exercise real AT-SPI, X11 and private PulseAudio without an account, mic or provider."""

import math
import os
import subprocess
import sys
import tempfile
import time
import unittest
import wave
from array import array
from contextlib import ExitStack
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
TARGET = '文件传输助手'


def wait_for(predicate):
    deadline = time.monotonic() + 8
    while not predicate():
        if time.monotonic() >= deadline:
            raise TimeoutError('fixture did not become ready')
        time.sleep(0.1)


def stop(child):
    child.terminate()
    try:
        child.wait(timeout=4)
    except subprocess.TimeoutExpired:
        child.kill()
        child.wait()


def pulse(*args):
    return subprocess.check_output(['pactl', *args], text=True, timeout=4).strip()


def exercise(directory, peer):
    from bridge_linux.atspi import AtspiWechat, _editable, _wait_text
    from bridge_linux.media import MediaError, VoicePressSender
    from bridge_linux.navigator import AtspiNavigationAdapter
    from bridge_linux.runtime_control import ControlError, ControlLease

    check = unittest.TestCase()
    control = ControlLease()
    client = AtspiWechat(control=control)
    wait_for(lambda: client.inspect(TARGET).get('sendReady'))
    check.assertEqual(client.find_application().get_process_id(), peer.pid)
    check.assertEqual(AtspiNavigationAdapter(client).selected_row(), TARGET)
    for method in ('action', 'mouse'):
        result = client.send_text('text fixture', TARGET, submit_method=method)
        check.assertEqual(result.status, 'sent')
    events = directory / 'activity'
    check.assertEqual(events.read_text().splitlines(), ['text', 'text'])
    print('PASS: selected chat + text via AT-SPI action and foreground click')

    # Leading and trailing test tones in a null sink detect a clipped recording.
    path = directory / 'probe.wav'
    samples = array(
        'h', (int(4000 * math.sin(i * math.pi / 12)) if i < 4800 or i >= 25200 else 0 for i in range(30000))
    )
    with wave.open(str(path), 'wb') as out:
        out.setparams((1, 2, 24000, 0, 'NONE', ''))
        out.writeframes(samples.tobytes())
    sender = VoicePressSender(client)
    initial = pulse('get-default-source')
    check.assertEqual(initial, 'fixture.monitor')
    editor = client.nodes(TARGET).input_node
    _editable(editor).set_text_contents('existing draft')
    check.assertTrue(_wait_text(editor, 'existing draft', 2))
    with check.assertRaises(MediaError) as refused:
        sender.send(path, TARGET)
    check.assertEqual(refused.exception.code, 'draft_not_empty')
    check.assertTrue(_wait_text(editor, 'existing draft', 1))
    _editable(editor).set_text_contents('')
    check.assertTrue(_wait_text(editor, '', 2))

    result = sender.send(path, TARGET, can_submit=control.auto_allowed)
    check.assertEqual(result['status'], 'submitted')
    wait_for(lambda: events.read_text().splitlines()[-1] == 'voice')
    recording = array('h', (directory / 'capture.pcm').read_bytes())
    audible = [n for n, v in enumerate(recording) if abs(v) > 256]
    check.assertGreater(len(audible), 7200)
    check.assertGreater(audible[-1] - audible[0], 28800)
    print('PASS: draft preserved + both tone markers captured (%s samples)' % len(recording))

    started = []

    def revoke_in_playback():
        if events.read_text().splitlines()[-1] != 'record':
            return False
        if not started:
            started.append(time.monotonic())
        return time.monotonic() - started[0] > 0.9

    with check.assertRaises(MediaError) as cancelled:
        sender.send(path, TARGET, cancelled=revoke_in_playback)
    check.assertEqual(cancelled.exception.code, 'voice_cancelled')
    wait_for(lambda: events.read_text().splitlines()[-1] == 'cancel')
    control.claim('fixture')
    with check.assertRaises(ControlError):
        sender.send(path, TARGET)
    check.assertEqual(
        events.read_text().splitlines(), ['text', 'text', 'record', 'voice', 'record', 'cancel']
    )
    check.assertEqual(pulse('get-default-source'), initial)
    check.assertEqual(len(pulse('list', 'short', 'sinks').splitlines()), 1)
    check.assertFalse(pulse('list', 'short', 'source-outputs'))
    print('PASS: playback cancellation + manual takeover + source restored')


def run():
    if len(sys.argv) == 1:
        with tempfile.TemporaryDirectory(prefix='whale-ui-') as root:
            env = dict(
                HOME=root,
                LANG='C.UTF-8',
                PATH='/usr/bin:/bin',
                XDG_RUNTIME_DIR=root,
                WHALE_DATA_HOME=root,
                WHALE_CONFIG_HOME=root + '/config',
                NO_AT_BRIDGE='0',
                PYTHONPATH=str(ROOT),
                PULSE_SERVER='unix:' + root + '/test-pulse',
            )
            subprocess.run(
                [
                    'xvfb-run',
                    '-a',
                    '-s',
                    '-screen 0 1440x900x24',
                    'dbus-run-session',
                    '--',
                    sys.executable,
                    '-B',
                    str(Path(__file__).resolve()),
                    root,
                ],
                env=env,
                cwd=ROOT,
                timeout=75,
                check=True,
            )
        return
    directory = Path(sys.argv[1])
    if (
        directory != Path(os.environ['XDG_RUNTIME_DIR'])
        or not directory.name.startswith('whale-ui-')
        or os.environ['PULSE_SERVER'] != 'unix:' + str(directory) + '/test-pulse'
    ):
        raise RuntimeError('isolated display and audio required')
    with ExitStack() as stack:

        def spawn(*args):
            process = subprocess.Popen(args, stdout=subprocess.DEVNULL)
            stack.callback(stop, process)
            return process

        spawn('openbox')
        spawn(
            'pulseaudio',
            '--daemonize=no',
            '--exit-idle-time=-1',
            '-n',
            '-L',
            'module-native-protocol-unix socket=' + str(directory / 'test-pulse'),
            '-L',
            'module-null-sink sink_name=fixture',
        )
        wait_for(lambda: (directory / 'test-pulse').is_socket())
        exercise(directory, spawn(sys.executable, '-B', str(HERE / 'peer.py')))


if __name__ == '__main__':
    run()

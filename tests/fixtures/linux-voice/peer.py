"""Isolated mock desktop. No WeChat executable, network or real account."""

import os
import subprocess
from pathlib import Path

import gi

gi.require_version('Gtk', '3.0')
gi.require_version('Atk', '1.0')
from gi.repository import Atk, GLib, Gtk  # noqa: E402

GLib.set_prgname('WeChat-Desktop-Fixture')
GLib.set_application_name('WeChat Desktop Fixture')
target = '文件传输助手'
folder = Path(os.environ['WHALE_DATA_HOME'])
if (
    not folder.name.startswith('whale-ui-')
    or os.environ.get('XDG_RUNTIME_DIR') != str(folder)
    or os.environ.get('PULSE_SERVER') != 'unix:' + str(folder / 'test-pulse')
    or not (folder / 'test-pulse').is_socket()
):
    raise RuntimeError('run smoke.py with its private audio server')


def event(label):
    with (folder / 'activity').open('a') as file:
        file.write(label + '\n')
    print('fixture event', label, flush=True)


def tagged(w, name, role=None):
    a = w.get_accessible()
    a.set_name(name)
    if role is not None:
        a.set_role(role)
    return w


window = Gtk.Window(title=target)
window.set_default_size(840, 580)
main = Gtk.Box(spacing=8)
window.add(main)
chats = tagged(Gtk.ListBox(), '会话', Atk.Role.LIST)
chats.set_size_request(192, 300)
row = tagged(Gtk.ListBoxRow(), target, Atk.Role.LIST_ITEM)
row.add(Gtk.Label(label=target))
chats.add(row)
main.pack_start(chats, False, False, 0)
right = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
main.pack_start(right, True, True, 0)
right.pack_start(Gtk.Label(label=target), False, False, 8)
messages = tagged(Gtk.ListBox(), '消息', Atk.Role.LIST)
messages.add(Gtk.Label(label='unconnected mock window'))
right.pack_start(messages, True, True, 0)
bar = tagged(Gtk.Box(spacing=4), 'toolbar', Atk.Role.TOOL_BAR)
editor = tagged(Gtk.Entry(), target)
bar.pack_start(editor, True, True, 0)


def add(label, fn):
    button = tagged(Gtk.Button(label=label), label, Atk.Role.PUSH_BUTTON)
    bar.pack_start(button, False, False, 2)
    button.connect('clicked', fn)
    return button


def submit(*args):
    if editor.get_text() == 'text fixture':
        event('text')
    editor.set_text('')


def opened(_):
    global rec, stream
    event('record')
    stream = (folder / 'capture.pcm').open('wb')
    rec = subprocess.Popen(
        [
            'parec',
            '--latency-msec=40',
            '--property=application.process.binary=wechat',
            '--property=application.process.id=' + str(os.getpid()),
            '--raw',
            '--format=s16le',
            '--rate=24000',
            '--channels=1',
        ],
        stdout=stream,
    )
    voice.hide()
    cancel.show()
    approve.show()


def close(cancelled):
    rec.terminate()
    rec.wait(timeout=3)
    stream.close()
    event('cancel' if cancelled else 'voice')
    voice.show()
    cancel.hide()
    approve.hide()


submitter = add('发送', submit)
voice = add('发语音', opened)
cancel = add('取消', lambda _: close(True))
approve = add('发送语音消息', lambda _: close(False))
right.pack_end(bar, False, False, 8)
window.connect('destroy', Gtk.main_quit)
window.show_all()
cancel.hide()
approve.hide()
chats.select_row(row)
window.present()
Gtk.main()

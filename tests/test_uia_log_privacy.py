"""在内存中执行随包驱动的真实失败日志及自检导出，禁止调用微信。"""
import ast
import ctypes
import hashlib
import io
import logging
from pathlib import Path
import sys
import tempfile
import time
import traceback
from types import SimpleNamespace as Obj
import unittest
from unittest.mock import Mock, patch
from typing import Optional

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'bridge'))
SECRET = 'fixture-private-readback'


def source(path):
    return ast.parse((ROOT / path).read_text(encoding='utf-8'))


def run(nodes, scope):
    exec(compile(ast.Module(body=nodes, type_ignores=[]), 'fixture', 'exec'), scope)


class UIALogPrivacyTests(unittest.TestCase):
    def setUp(self):
        self.output = io.StringIO()
        self.logger = logging.Logger('wechatauto', logging.DEBUG)
        self.logger.addHandler(logging.StreamHandler(self.output))
        self.file_handler = Mock()
        self.wxlog = Obj(logger=self.logger, file_handler=self.file_handler, warning=self.logger.warning)
        self.params = Obj(ENABLE_FILE_LOGGER=True, SEND_CONTENT_RATIO=0.95, BACKGROUND_SEND=False)
        self.enterContext(patch.dict(sys.modules, {
            'wechatauto': Obj(WeChatDB=lambda: Obj(get_sessions=lambda **kw: [])),
            'wechatauto.logger': Obj(wxlog=self.wxlog),
            'wechatauto._uia_send': Obj(send=Mock(return_value=None)),
            'wechatauto.param': Obj(WxParam=self.params),
        }))

    def test_main_guard_covers_real_uia_and_gui_failures_without_eating_other_reasons(self):
        guard = next(n for n in ast.walk(source('bridge/app.py')) if isinstance(n, ast.Try)
                     and any(h.name == '_wxlog_err' for h in n.handlers))
        host = Mock()
        for _ in range(2):
            run([guard], {'G': host})
        host.log_warn.assert_not_called()
        self.assertFalse(self.params.ENABLE_FILE_LOGGER)
        self.file_handler.close.assert_called_once()
        scope = dict(__package__='wechatauto', Optional=Optional, WxParam=self.params,
                     rhythm=Mock(), wxlog=self.wxlog)
        driver = Mock()
        driver._get_uia.return_value = driver
        driver._strict_readback_enabled.return_value = False
        driver._strict_readback_requested.return_value = False
        driver._paste_check_from.return_value = Obj(ok=False, reason='mismatch', want_len=7,
                                                     got_len=len(SECRET), score=0.15, got=SECRET)
        driver._paste_landed.return_value = (False, SECRET, 0.15)
        for path, name in [('uia_driver.py', 'send_text'), ('guia.py', '_pending_text_ok')]:
            node = next(n for n in ast.walk(source('vendor/wechatauto/' + path))
                        if isinstance(n, ast.FunctionDef) and n.name == name)
            run([node], scope)
            self.assertFalse(scope[name](driver, 'fixture'))
        self.logger.debug('发送消息: ' + SECRET)
        self.logger.debug('草稿检测失败：value=' + repr(SECRET))
        self.logger.warning(f'搜索词 {SECRET!r} 被粘进了聊天输入框，已清空并放弃搜索兜底')
        self.logger.error('控件树不可用 pid=%d', 123)
        output = self.output.getvalue()
        self.assertNotIn(SECRET, output)
        self.assertIn('0.15', output)
        self.assertIn('不回车', output)
        self.assertIn('不发送', output)
        self.assertIn('控件树不可用 pid=123', output)
        self.assertEqual(len(self.logger.filters), 1)

    def test_selftest_exports_structural_evidence_only(self):
        ui = Mock()
        row = Obj(Name=SECRET, AutomationId='session_list', ClassName='mmui::ChatSessionList',
                  ControlTypeName='ListControl', GetChildren=lambda: [])
        ui._win = Obj(Name=SECRET, AutomationId='MainView', ClassName='mmui::MainWindow',
                      GetChildren=lambda: [row])
        ui.ensure_window.return_value = True
        ui._session_rows_of.return_value = [(SECRET, row)]
        ui.describe_layout.return_value = {'layout': 'chat', 'title': SECRET}
        def send(_):
            self.logger.warning('内容未落进输入框（相似度 %.2f），不回车；读回=%r', 0.0, SECRET)
            return False
        ui.send_text.side_effect = send
        class LocalThread:
            def __init__(self, target, **kwargs):
                self.start = target
            def join(self, timeout):
                pass
            def is_alive(self):
                return False
        gui = Obj(GetWindowText=lambda _: SECRET, GetClassName=lambda _: 'Qt51514QWindowIcon',
                  EnumWindows=lambda cb, arg: cb(123, arg), IsIconic=lambda _: False,
                  IsWindowVisible=lambda _: True, ShowWindow=Mock(), SetWindowPos=Mock())
        self.enterContext(patch.dict(sys.modules, {
            'win32gui': gui, 'win32process': Obj(GetWindowThreadProcessId=lambda _: (1, 2)),
            'window_activation': Obj(install=Mock()), 'uia_compat': Obj(apply=Mock()),
            'wechatauto.uia_driver': Obj(WeChatUIA=Mock(return_value=ui), MAIN_CLASSES=()),
        }))
        path = Path(self.enterContext(tempfile.TemporaryDirectory())) / 'tree.txt'
        scope = dict(log=self.logger, hashlib=hashlib, ROOT='fixture', TREE_PATH=path, LOG_PATH='fixture',
                     ctypes=ctypes, sys=sys, traceback=traceback, time=Obj(time=time.time, sleep=Mock(),
                     strftime=lambda _: SECRET), threading=Obj(Thread=LocalThread), SEND_TIMEOUT=1,
                     section=Mock(), fail=Mock(), warn=Mock(), PROBLEMS=[], rect_of=lambda *_: (0, 0, 10, 10))
        methods = [n for n in source('bridge/tools/uia_selftest.py').body if isinstance(n, ast.FunctionDef)
                   and n.name in ('_log_name', '_run_selftest')]
        run(methods, scope)
        scope['_run_selftest']()
        output = self.output.getvalue() + path.read_text(encoding='utf-8')
        self.assertNotIn(SECRET, output)
        self.assertIn('session_list', output)
        self.assertIn('会话列表行数 = 1', output)
        self.assertIn('send_text() = False', output)
        ui.send_text.assert_called_once()


if __name__ == '__main__':
    unittest.main()

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/platform/phone_control.dart';

void main() {
  group('Windows 本机启动器控制', () {
    late Directory root;
    late String local;
    late File record;
    late List<String> calls;
    late PhoneControl owner;

    Future<Map<String, dynamic>> dispatch(
        String action, Map<String, dynamic> payload) async {
      calls.add(action);
      if (action == 'kernel-request') {
        final body = payload['body'] as Map<String, dynamic>;
        return {'ok': true, 'data': body['data']};
      }
      if (action == 'stop-owned-kernel') {
        return {'ok': payload['pid'] == 987654, 'pid': payload['pid']};
      }
      return {
        'ok': true,
        'action': action,
        'bytes': (payload['data'] as String?)?.length
      };
    }

    setUp(() async {
      root = await Directory.systemTemp.createTemp('whale-phone-');
      local = p.join(root.path, 'local');
      calls = [];
      final id = sha256
          .convert(utf8.encode(root.path.toUpperCase()))
          .toString()
          .toUpperCase();
      record =
          File(p.join(local, 'WhaleGirlRemoteConsole', 'launcher-$id.json'));
      owner = PhoneControl(root.path, dispatch, localAppData: local);
      addTearDown(() async {
        await owner.dispose();
        await root.delete(recursive: true);
      });
      await owner.start();
      final client =
          File(p.join(root.path, 'remote-console', 'launcher-control.js'));
      await client.parent.create();
      await File(p.join(Directory.current.parent.path, 'tools',
              'remote-console', 'launcher-control.js'))
          .copy(client.path);
    });

    Map<String, String> environment() => {
          'LOCALAPPDATA': local,
          'PHONE_TEST_RECORD': record.path,
        };

    Future<void> node(String script) async {
      final result = await Process.run('node', ['-e', _nodeClient + script],
          workingDirectory: root.path, environment: environment());
      expect(result.exitCode, 0, reason: result.stderr as String);
    }

    test('登记私有管道，普通桌面不发布 TCP 端口', () async {
      final data =
          jsonDecode(await record.readAsString()) as Map<String, dynamic>;
      expect(data.containsKey('port'), isFalse);
      expect(data['pipe'],
          matches(RegExp(r'^whale-launcher-[A-F0-9]{64}-[A-F0-9]{32}$')));
      expect(data['key'], matches(RegExp(r'^[A-F0-9]{64}$')));
    });

    test('第二个窗口不能替换或移除持有者登记，释放后允许重新登记', () async {
      final original = await record.readAsString();
      final second = PhoneControl(root.path, dispatch, localAppData: local);
      addTearDown(second.dispose);
      await expectLater(second.start(), throwsStateError);
      expect(await record.readAsString() == original, isTrue,
          reason: '启动时覆盖了登记');
      await node(_checkOwner);
      await second.dispose();
      await node(_checkOwner);
      expect(calls, ['diagnostics', 'diagnostics']);
      expect(await record.exists(), isTrue);
      expect(await record.readAsString() == original, isTrue);
      await owner.dispose();
      expect(await record.exists(), isFalse);
      final next = PhoneControl(root.path, dispatch, localAppData: local);
      addTearDown(next.dispose);
      await next.start();
      expect(await record.readAsString() == original, isFalse);
      await owner.dispose();
      expect(await record.exists(), isTrue);
    });

    test('跨进程手机操作支持并发和大帧，保留原密钥与帧边界', () async {
      await node(r'''
(async () => {
  for (let i = 0; i < 180; i++) {
    const responses = await Promise.all(Array.from({length: 4}, () => launcherControl('diagnostics')));
    assert.ok(responses.every(reply => reply.ok && reply.action === 'diagnostics'));
  }
  const data = 'x'.repeat(1024 * 1024);
  const reply = await launcherControl('kernel-request', {
    method: 'POST', path: '/api/stickers/upload', body: { data },
  });
  assert.ok(reply.ok && reply.data === data);
})();
''');
      expect(calls.length, 721);
      expect(calls.last, 'kernel-request');
    });

    test('不分发错误认证、无效 JSON、超限帧或同连接第二帧', () async {
      await node(r'''
async function send(parts) {
  const client = connect();
  let text = '';
  client.on('data', data => text += data);
  client.on('error', error => {
    if (!['EPIPE', 'ECONNRESET'].includes(error.code)) throw error;
  });
  const closed = new Promise(resolve => client.on('close', resolve));
  await once(client, 'connect');
  for (const part of parts) {
    client.write(part);
    if (parts.length > 1) await new Promise(resolve => setTimeout(resolve, 20));
  }
  await closed;
  return text;
}
(async () => {
  const frame = ' {"action":"diagnostics"}\n';
  assert.equal(await send(['x'.repeat(64) + frame]), '');
  assert.equal(await send([key + '\t' + frame.slice(1)]), '');
  assert.equal(await send(['\n']), '');
  assert.equal(await send([key + ' {bad\n']), '');
  assert.equal(await send([key + ' {"action":false}\n']), '');
  const huge = key + ' {"action":"large","payload":{"data":"' + 'x'.repeat(8 * 1024 * 1024) + '"}}\n';
  assert.equal(await send([huge]), '');
  const reply = await send([key.slice(0, 15), key.slice(15), frame + key + frame]);
  assert.equal(JSON.parse(reply).action, 'diagnostics');
})();
''');
      expect(calls, ['diagnostics']);
    });

    test('命名管道只授权当前用户，脚本能核对内核 PID 并读取正常停机回执', () async {
      const check = r'''
$ErrorActionPreference = 'Stop'
$target = Get-Content -LiteralPath $env:PHONE_TEST_RECORD -Raw | ConvertFrom-Json
$client = [IO.Pipes.NamedPipeClientStream]::new('.', $target.pipe, [IO.Pipes.PipeDirection]::InOut)
try {
  $client.Connect(2000)
  $rules = $client.GetAccessControl().GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])
  if ($rules.Count -ne 1 -or $rules[0].AccessControlType -ne 'Allow' -or
      $rules[0].IdentityReference -ne [Security.Principal.WindowsIdentity]::GetCurrent().User) { exit 9 }
} finally { $client.Dispose() }
$global:queries = 0
function Get-CimInstance {
  $global:queries++
  if ($global:queries -eq 1) {
    [pscustomobject]@{ Name = 'node.exe'; ProcessId = 987654
      CommandLine = 'node.exe "' + (Join-Path $PSScriptRoot 'server.js') + '" --desktop-pipe' }
  }
}
function taskkill.exe { exit 97 }
function Invoke-RestMethod { exit 98 }
& (Join-Path $PSScriptRoot 'stop-all.ps1') -AppRoot $PSScriptRoot
exit $LASTEXITCODE
''';
      final fixture = File(p.join(root.path, 'probe.ps1'));
      await fixture.writeAsString(check);
      await File(
              p.join(Directory.current.parent.path, 'scripts', 'stop-all.ps1'))
          .copy(p.join(root.path, 'stop-all.ps1'));
      final lock = File(p.join(root.path, 'data', '.data.lock'));
      await lock.parent.create();
      await lock.writeAsString(jsonEncode(
          {'version': 1, 'host': Platform.localHostname, 'pid': 987654}));
      final result = await Process.run('powershell.exe',
          ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', fixture.path],
          workingDirectory: root.path, environment: environment());
      expect(result.exitCode, 0, reason: result.stderr as String);
      expect(calls, ['stop-owned-kernel']);
      expect(await File(p.join(root.path, 'data', 'PAUSED')).exists(), isTrue);
    });

    test('关闭时取消挂起的连接、读取和写入，反复关闭不碰新登记', () async {
      final process = await Process.start(
          'node',
          [
            '-e',
            _nodeClient +
                r'''
(async () => {
  const incomplete = connect();
  const stalled = connect();
  for (const s of [incomplete, stalled]) s.on('error', () => {});
  await Promise.all([once(incomplete, 'connect'), once(stalled, 'connect')]);
  incomplete.write(key.slice(0, 15));
  stalled.pause();
  stalled.write(key + ' ' + JSON.stringify({
    action:'kernel-request', payload:{body:{data:'x'.repeat(1024 * 1024)}}
  }) + '\n');
  console.log('ready');
  process.stdin.once('data', () => {
    stalled.resume();
    incomplete.resume();
    process.stdin.destroy();
  });
})();
'''
          ],
          workingDirectory: root.path,
          environment: environment());
      addTearDown(() => process.kill());
      await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 4));
      for (var i = 0; i < 100 && calls.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(calls, ['kernel-request']);
      await owner.dispose().timeout(const Duration(seconds: 2));
      expect(await record.exists(), isFalse);
      process.stdin.writeln('drain');
      await process.stdin.close();
      expect(await process.exitCode.timeout(const Duration(seconds: 3)), 0);
    });

    test('未发完整帧的连接在五秒期限后关闭，其他连接仍可用', () async {
      await node(r'''
(async () => {
  const slow = connect();
  const start = Date.now();
  const closed = once(slow, 'close');
  slow.write(key.slice(0, 12));
  slow.resume();
  assert.equal((await launcherControl('diagnostics')).ok, true);
  await closed;
  assert.ok(Date.now() - start >= 4500 && Date.now() - start < 8000);
})();
''');
      expect(calls, ['diagnostics']);
    });

    test('窗口立即退出时在首次异步等待前撤销本窗口的登记', () async {
      final closing = owner.dispose();
      expect(record.existsSync(), isFalse);
      await closing;
      await owner.dispose();
    });

    test('登记内容被替换时不删除其他会话的记录', () async {
      final data =
          jsonDecode(await record.readAsString()) as Map<String, dynamic>;
      data['pipe'] = 'changed';
      await record.writeAsString(jsonEncode(data));
      await owner.dispose();
      expect(await record.exists(), isTrue);
    });
  }, skip: !Platform.isWindows);
}

const _nodeClient = r'''
const assert = require('node:assert/strict');
const { once } = require('node:events');
const { launcherControl } = require('./remote-console/launcher-control');
const { pipe, key } = JSON.parse(require('node:fs').readFileSync(process.env.PHONE_TEST_RECORD, 'utf8'));
const connect = () => require('node:net').createConnection('\\\\.\\pipe\\' + pipe);
setTimeout(() => process.exit(8), 12000).unref();
''';

const _checkOwner = r'''
launcherControl('diagnostics').then(reply => assert.equal(reply.action, 'diagnostics'));
''';

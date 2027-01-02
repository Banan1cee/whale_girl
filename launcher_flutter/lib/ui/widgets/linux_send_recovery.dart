import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../platform/linux_runtime_client.dart';
import 'launcher_widgets.dart';

/// 是否解除暂停由后台核验。桌面不能抢占人工接管，也不缓存成功提示。
class LinuxSendRecovery extends StatefulWidget {
  const LinuxSendRecovery({super.key, required this.controller});
  final LauncherAppController controller;

  @override
  State<LinuxSendRecovery> createState() => _LinuxSendRecoveryState();
}

class _LinuxSendRecoveryState extends State<LinuxSendRecovery> {
  Timer? _timer;
  int _remaining = 0;
  bool _checking = false;
  String? _message;
  LauncherAppController get c => widget.controller;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _cancel([String? message]) {
    _timer?.cancel();
    setState(() {
      _remaining = 0;
      _message = message;
    });
  }

  Future<void> _begin(LinuxRecoveryTarget target) async {
    final page = c.page;
    final confirmed = await showAppDialog(
      context,
      title: '恢复自动发送',
      body:
          '确认后请在 5 秒内切回已登录的微信，选中正确的会话并清空草稿，保持微信在前台。检查通过后将恢复已授权的自动操作，可能发送等待中的回复。',
      confirm: '开始倒计时',
      cancel: '取消',
      danger: true,
    );
    if (!mounted || !confirmed) return;
    setState(() {
      _message = null;
      _remaining = 5;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (c.exiting ||
          c.page != page ||
          target != c.linuxRecoveryTarget ||
          !c.snapshot.bridgeOnline ||
          !c.snapshot.nodeReady) {
        _cancel('会话状态已变化，请重新确认。');
        return;
      }
      setState(() => _remaining = 5 - timer.tick);
      if (_remaining <= 0) {
        timer.cancel();
        unawaited(_resume(target));
      }
    });
  }

  Future<void> _resume(LinuxRecoveryTarget target) async {
    setState(() => _checking = true);
    try {
      await c.platform.recoverLinuxControl({
        'kernelPid': target.kernelPid,
        'bridgePid': target.bridgePid,
        'epoch': target.epoch,
      });
      _message = null;
    } on LinuxRuntimeException catch (e) {
      _message = switch (e.code) {
        'send_disabled' => '自动发送未获授权，请刷新设置。',
        'control_busy' => '仍在人工接管，请先结束接管。',
        'control_changed' => '会话状态已变化，请重新确认。',
        'control_recovery_incomplete' => _incomplete(e.message),
        _ => '暂时无法确认恢复结果，请刷新桥接状态。',
      };
    } catch (_) {
      _message = '未能确认恢复结果，请刷新桥接状态。';
    } finally {
      if (mounted) {
        try {
          await c.refreshStatus();
        } catch (_) {
          _message ??= '未能刷新桥接状态，请重新检查。';
        }
        if (mounted) setState(() => _checking = false);
      }
    }
  }

  String _incomplete(String message) {
    const labels = {
      'account': '登录账号和消息回读',
      'target': '当前会话',
      'focus': '微信前台窗口',
      'draft': '输入框草稿',
      'queue': '待核对的发送任务',
      'control': '人工接管状态',
    };
    final missing = labels.entries
        .where((e) => message.contains(e.key))
        .map((e) => e.value)
        .join('、');
    if (missing.isEmpty) return '恢复检查未通过，请核对账号、会话和发送状态。';
    return '自动发送仍处于暂停状态，请检查 $missing。';
  }

  @override
  Widget build(BuildContext context) {
    final target = c.linuxRecoveryTarget;
    return Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (_remaining > 0) ...[
            Small('请切回微信，$_remaining 秒后检查'),
            LauncherButton('取消恢复', onPressed: () => _cancel()),
          ] else if (target != null)
            LauncherButton(_checking ? '正在检查…' : '检查并恢复自动发送',
                onPressed: _checking ? null : () => _begin(target)),
          if (_message != null) Small(_message!),
        ]);
  }
}

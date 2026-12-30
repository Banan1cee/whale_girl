import '../data/api/launcher_api.dart';

/// 进程、心跳、监听和窗口是四种不同的信号。未得到报告时不显示失败。
extension BridgeStatusDisplay on LauncherRuntimeSnapshot {
  bool get bridgeLowIntegrity => bridgeOnline && bridgeIntegrity == 'low';
  static const lowIntegrityHelp = '桥接以低完整性运行，请在正常的 Windows 桌面会话中重新启动鲸鲸。';

  String get heartbeatDetail {
    if (!nodeUp) return '请先启动内核';
    if (bridgeOnline) {
      return bridgeLastSeenSeconds < 0
          ? '桥接在线'
          : '心跳 $bridgeLastSeenSeconds 秒前';
    }
    if (bridgeLastSeenSeconds >= 0) {
      return '上次心跳 $bridgeLastSeenSeconds 秒前，请检查桥接日志';
    }
    return bridgeOwned ? '进程已启动，等待首次心跳' : '尚未收到心跳，请检查桥接日志';
  }

  String get listenerLabel => switch (bridgeListenerState) {
        true => '监听中',
        false => '监听已停止',
        null => '监听待确认',
      };

  bool? get automationReady => switch (bridgeUiaState) {
        'ready' => true,
        'not_ready' || 'window_unavailable' || 'permission_mismatch' => false,
        _ => null,
      };

  String automationLabel({required bool windows}) {
    final channel = windows ? 'UIA' : 'AT-SPI';
    if (windows &&
        bridgeLowIntegrity &&
        bridgeUiaState == 'window_unavailable') {
      return 'UIA 未就绪';
    }
    return switch (bridgeUiaState) {
      'ready' => '$channel 正常',
      'checking' => '$channel 检查中',
      'account_pending' => '账号待确认',
      'window_unavailable' => '主窗口不可用',
      'not_ready' => '$channel 未就绪',
      'timeout' => '$channel 检查超时',
      'permission_mismatch' => '权限不匹配',
      'probe_error' => '$channel 检查异常',
      _ => '$channel 待命',
    };
  }

  String automationDetail({required bool windows}) {
    if (!bridgeOnline) return '等待桥接上线';
    final label = automationLabel(windows: windows);
    if (windows && bridgeLowIntegrity) return label;
    if (windows && bridgeUiaState == 'not_ready') {
      // 只给出已知窗口状态的操作提示，不把桥接返回的原始窗口文本显示在诊断页。
      final action = switch (wechatWindow) {
        '在托盘（窗口隐藏）' => '从托盘打开微信，点开一个会话',
        '已最小化' => '从任务栏展开微信，点开一个会话',
        '可见' => '在微信中点开一个会话',
        _ => '展开微信，点开一个会话',
      };
      return '$label，请$action后重查';
    }
    return switch (bridgeUiaState) {
      'permission_mismatch' => '$label，请用普通权限重新打开微信和鲸鲸',
      'window_unavailable' || 'not_ready' => '$label，请打开微信主窗口',
      'probe_error' || 'timeout' => '$label，请稍后重查或查看桥接日志',
      _ => label,
    };
  }

  String get integrityDetail {
    String level(String value) => switch (value) {
          'low' => '低',
          'medium' => '中',
          'high' => '高',
          'system' => '系统',
          _ => '未知',
        };
    return '桥接 ${level(bridgeIntegrity)} · 微信 ${level(wechatIntegrity)}';
  }

  String bridgeSummary({required bool windows, bool showTime = false}) {
    if (!bridgeOnline) return heartbeatDetail;
    return [
      if (windows && bridgeLowIntegrity) '桥接低完整性',
      if (showTime) heartbeatDetail,
      automationLabel(windows: windows),
      listenerLabel,
    ].join(' · ');
  }
}

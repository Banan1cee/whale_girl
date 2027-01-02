part of 'launcher_controller.dart';

// 外部 HTTP 没有子进程句柄，同一端口也可能已换进程。自管进程对象则能区分
// PID 被复用的两次启动，包括两次不同的管道会话。
typedef _BridgeSession = ({
  LauncherProcessInfo? kernel,
  int pid,
  int port,
  bool ipc,
});

class _RetiredHeartbeat {
  _RetiredHeartbeat(this.session);

  final _BridgeSession session;
  final _elapsed = Stopwatch()..start();
  int? _firstUptime;

  bool isStale(LauncherRuntimeSnapshot next) {
    if (!next.bridgeOnline) return false;
    // 网关会保留约 45 秒的在线状态，lastSeenSec 四舍五入到整秒。
    // 首次停机后的内核运行时间也可作下界，避免把上次轮询到停机之间
    // 的心跳误认作新桥接。旧内核若不提供年龄，则等在线窗口过期。
    final age = next.bridgeLastSeenSeconds;
    final uptime = _firstUptime ??= next.uptimeSeconds;
    if (age < 0) return _elapsed.elapsed.inSeconds < 46;
    return next.uptimeSeconds - uptime <= age + 1 &&
        _elapsed.elapsedMilliseconds <= age * 1000 + 500;
  }
}

LauncherRuntimeSnapshot _withoutHeartbeat(LauncherRuntimeSnapshot state) =>
    state.copyWith(
      bridgeOnline: false,
      bridgeLastSeenSeconds: -1,
      bridgeListener: false,
      bridgeUia: false,
      bridgeWechatPid: 0,
      wechatOnline: false,
      verifiedWechatAccount: '',
      verifiedWechatAccountNick: '',
      wechatAccountIssue: '',
      wechatAccountGuard: false,
      wechatWindow: '',
    );

// 控制请求已由 LinuxRuntimeClient 鉴权。返回数据顶层 pid 是 Supervisor，
// 顶层 ok 还取决于登录等其他组件，核对启停只能看 components 和操作后的状态。
typedef LinuxRecoveryTarget = ({int kernelPid, int bridgePid, int epoch});

class _LinuxComponents {
  _LinuxComponents(this.response);

  final Map<String, dynamic> response;

  Map<String, dynamic>? _component(String name) {
    final components = response['components'];
    final value = components is Map ? components[name] : null;
    return value is Map<String, dynamic> ? value : null;
  }

  int? runningPid(String name) {
    final component = _component(name);
    final pid = component?['pid'];
    return component?['running'] == true && pid is int && pid > 0 ? pid : null;
  }

  Map<String, dynamic> get _control =>
      response['control'] is Map<String, dynamic>
          ? response['control'] as Map<String, dynamic>
          : const {};

  LinuxRecoveryTarget? get recoveryTarget {
    final kernel = runningPid('kernel'), bridge = runningPid('bridge');
    final epoch = _control['epoch'];
    if (kernel == null ||
        bridge == null ||
        epoch is! int ||
        epoch < 0 ||
        _component('bridge')?['state'] != 'running' ||
        _control['owner'] != '' ||
        _control['recoveryRequired'] != true ||
        _control['autoAllowed'] != false ||
        _control['sendEnabled'] != true) {
      return null;
    }
    return (kernelPid: kernel, bridgePid: bridge, epoch: epoch);
  }

  String? get controlHint {
    if ((_control['owner'] ?? '') != '') return '微信正在由人工接管，自动操作已暂停。';
    if (recoveryTarget != null) {
      return '自动操作已暂停，请在微信桥接中检查并恢复。';
    }
    if (_control['autoAllowed'] == true &&
        _control['sendEnabled'] == true &&
        _control['recoveryRequired'] == false &&
        _component('bridge')?['state'] == 'running') {
      return '微信桥接已连接，自动发送已授权。';
    }
    return null;
  }

  String? get bridgeHint {
    if (runningPid('bridge') == null) return null;
    return switch (_component('bridge')?['state']) {
      'waiting-client' => '请安装 Linux 微信并登录',
      'waiting-login' => '请打开 Linux 微信并登录',
      'initializing' => '正在连接微信',
      _ => null,
    };
  }

  bool get stopped => ['kernel', 'bridge'].every((name) {
        final component = _component(name);
        return component?['running'] == false && component?['pid'] == 0;
      });

  bool matchesKernel(LauncherRuntimeSnapshot state) =>
      state.nodeUp &&
      state.nodeReady &&
      state.kernelPid > 0 &&
      state.kernelPid == runningPid('kernel');
}

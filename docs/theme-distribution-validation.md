# 主题分发定向验证记录

更新时间：2026-12-21

本记录只描述主题分发链路的定向证据。正式插件市场目前没有已上架主题，因此本地 HTTP 服务用于验证传输和校验流程，不能作为公共市场在线验收结果。

## 已验证

- `launcher_flutter/test/theme_distribution_validation_test.dart`
  - 使用实际 `HttpServer` 提供目录和 ZIP 响应。
  - 测试客户端只把测试中的受信任 HTTPS URL 映射到本机 HTTP 端口；生产下载白名单仍只接受正式 HTTPS 主机，没有放宽生产信任规则。
  - 目录读取、SHA-256 校验、ZIP 校验、安装、服务重建读取和卸载均通过。
  - 固定版本字节覆盖 1.0.0 首装、2.0.0 更新、损坏下载保留旧版、成功升级、恢复上一版和偏好保留。
  - light、partial、full 三种布局均完成安装、重建读取、界面资源解析和卸载。
  - 主题切换定向检查确认只改变启动器主题状态，切换路径未触发启动、停止或重启生命周期操作。

运行命令：

```powershell
cd launcher_flutter
flutter test --no-pub test/theme_distribution_validation_test.dart -r expanded
```

结果：分发 3 项通过；与插件市场服务 14 项组合共 17 项通过。新增 light 判断仍限定主题包，普通功能插件继续沿原扫描链路处理。

## 仍需正式验收

- 公共市场真实目录和真实下载地址的在线安装、升级、回滚。
- Windows、Linux、macOS 三端实际 WebView 加载、输入法、窗口行为和长时间稳定性。
- 真实启动器重启后读取已安装主题，以及真实内核和微信进程保持运行的客户端验收。

这些项目需要真实市场数据或安装客户端环境，当前定向测试没有将本机 HTTP 和源码测试结果冒充为正式线上或实机验收。

补充说明：主题清单继续统一使用 `runtime: theme-runtime`；分发校验器现在依据 `theme.json` 是否包含 runtime 或背景资源判断是否需要执行布局校验。纯 token light 主题可以安装、重建读取和卸载，不要求虚构 UI surface。

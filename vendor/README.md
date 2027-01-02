# vendored wechatauto（上游包 wechatauto-replica 1.3.0.17）

这个目录是**上游源码树的逐字节副本**，不是本项目写的代码；本项目不在这里打补丁。

## 上游与版本

- 包名：`wechatauto-replica`
- 版本：`1.3.0.17`
- 来源为[上游正式发布 v1.3.0.17](https://github.com/fanyuantaier/wechatauto-replica/releases/tag/v1.3.0.17)（wheel 名 `wechatauto_replica-1.3.0.17-py3-none-any.whl`）
- wheel SHA-256：`4b44b9f557193b3d308cc62ccaf4773ff6f97478ab7cf2a45bb1e0120316da4a`
- 落库日期：2027-01-02
- 内容：`wechatauto/` 是包本体（86 个文件，含 `.py`、资源与 `py.typed`），
  `wechatauto/dist-info/` 是从 wheel 里带出来的 `dist-info`（METADATA / WHEEL / RECORD /
  entry_points.txt / top_level.txt / licenses/LICENSE / licenses/NOTICE），用于许可证合规与来源追溯。

## 1.3.0.17 的补丁核对

| 范围 | 由上游处理 | 鲸鲸保留的约束 |
| --- | --- | --- |
| 窗口与输入框 | 已绑定窗口的进程核对、独立聊天与只读记录窗区分、唯一可见输入框、收起的搜索入口 | `bridge/compat/uia_compat.py` 保留多账号钉窗、托盘与 Qt 外壳识别、别名查重和搜索超时保护。仅在主窗口只显示两个空面板时复核同进程的渲染子窗。 |
| 发送与群聊 @ | `at_member` 检查草稿、追加正文、回读标记与正文、传递提交结果 | `bridge/uia_submit.py` 给单次调用提供只读 UIA 视图，避免面板直发和模糊选人。只接受唯一同名成员，按键前再核对会话、焦点和权限。后台策略仍由 `bridge/bg_sender.py` 管理，不开启第二套后台发送。 |
| 朋友圈 | 合并与独立时间线定位、作者与关键词联合匹配、真实 `tid` 和安全取消点赞 | 前台复核窗口归属，后台只查询绑定主窗。`bridge/moment_compat.py` 保留连续图像数组、禁用右键兜底、评论入口与绿色发送按钮识别、清理旧评论草稿和权限检查。 |
| 媒体 | 当前目录查找与媒体读取 | 旧目录查找和单次扫描超时、冷却仍由 `bridge/compat/media_fallback.py` 和 `bridge/media_key_compat.py` 提供。 |
| 暂存脚本 | `_search_button(win)` 已是静态方法，模块查询已限定当前进程的 `Weixin.dll` | `scripts/prepare-sticker-runtime.py` 对这两项只做校验。仅在暂存副本中修复 `db.py` 把不可读进程的 PID 当元组解包的错误。 |

仓库内的 `vendor` 和 Windows `runtime` 都保持 wheel 原始字节。当前安装工作流直接复用随库包，
不会自动执行暂存脚本。`tests/vendor-wechatauto.test.js` 核对两份包的版本、文件、wheel 的 `RECORD` 和上游接口。

## 为什么固定

1. **正确性**。桥接复用上游的私有接口，升级时要验证签名、调用顺序和失败行为。
   暂存脚本遇到未知结构会报错，避免在新实现上套用旧补丁。
2. **可离线**。仓库保留 Windows `runtime/`，打包直接复用。重建运行库时，`scripts/build-runtime.ps1`
   从本目录复制 wechatauto，其他依赖单独准备。
3. **可审计**：源码进 Git，任何一次内容变化都能 diff 出来，而不是靠 wheel 哈希事后追。

## 规矩

- **不许手改这个目录里的任何一行**。包括“顺手修个 bug”“加一行日志”“改个默认值”。
- 需要在构建期调整行为时，改 `scripts/prepare-sticker-runtime.py`：在脚本里写清楚改什么、
  为什么改、匹配不到预期结构时怎么失败（它现在就是 `raise`，别降级成猜）。
- 运行期如果需要改，同样走配置或 `bridge/` 里的适配层，不动 vendored 源码。

## 校验

`MANIFEST.sha256` 每行 `<sha256>  <相对路径>`，路径相对于本目录（`vendor/`），
覆盖 `vendor/wechatauto` 下所有文件。`scripts/build-runtime.ps1` 在复制进 runtime 之前
会逐文件核对：**任何文件哈希对不上、多一个或少一个都 fail**，并提示
「vendor/wechatauto 被手改过，请还原」。`tests/vendor-wechatauto.test.js` 也会在 CI 里跑同一组校验。

整包升级后必须重新生成清单。

```powershell
# 在仓库根目录执行（PowerShell）
$root = 'vendor'
$lines = Get-ChildItem "$root\wechatauto" -Recurse -File |
  Sort-Object FullName |
  ForEach-Object {
    $rel = $_.FullName.Substring((Resolve-Path $root).Path.Length + 1).Replace('\', '/')
    (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower() + '  ' + $rel
  }
[IO.File]::WriteAllLines("$root\MANIFEST.sha256", $lines, (New-Object Text.UTF8Encoding $false))
```

## 以后怎么升级

1. 下载上游正式发布的 wheel，核对发布页所列的 SHA-256 和包内 `RECORD`，并在本文档记录来源。
2. 解压 wheel，整棵替换 `vendor/wechatauto`（`dist-info` 一起换，改目录名为 `dist-info`）。
3. 重新生成 `MANIFEST.sha256`，同步更新构建脚本和 `tests/vendor-wechatauto.test.js` 的版本断言。
4. 用 `scripts/build-runtime.ps1` 更新随库包、元信息、`runtime/manifest.json` 与 `runtime/runtime-id.txt`。
   执行 `node scripts/runtime-integrity.js --write` 和 `node tests/vendor-wechatauto.test.js` 校验两份包。
5. 在打包暂存目录运行 `scripts/prepare-sticker-runtime.py`。
   如果它 `raise`「unknown ... layout」，说明上游改了内部结构 —— 先看 diff 再决定补丁怎么改，
   **不许猜**。
6. 运行 `python -B -m unittest discover -s tests -p "test_uia*.py"`、`python -B -m unittest discover -s tests -p "test_moment*.py"` 和 `python -B tests/test_sticker_runtime.py`。使用随库 Python 验证依赖导入。
7. 需完整构建的版本再验证离线构建，可指定不可达的 `-Mirror` 检查对索引的依赖。真机发送前先确认测试账号和收件人。

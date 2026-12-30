# vendored wechatauto（上游包 wechatauto-replica 1.3.0.14）

这个目录是**上游源码树的逐字节副本**，不是本项目写的代码；本项目不在这里打补丁。

## 上游与版本

- 包名：`wechatauto-replica`
- 版本：`1.3.0.14`
- 来源为[上游正式发布 v1.3.0.14](https://github.com/fanyuantaier/wechatauto-replica/releases/tag/v1.3.0.14)（wheel 名 `wechatauto_replica-1.3.0.14-py3-none-any.whl`）
- wheel SHA-256：`257e6c728d8b60cafc9c181e339ec5fb440f1285e919ce842aaf1b11b9552ec2`
- 落库日期：2026-12-29
- 内容：`wechatauto/` 是包本体（84 个文件，含 `.py`、资源与 `py.typed`），
  `wechatauto/dist-info/` 是从 wheel 里带出来的 `dist-info`（METADATA / WHEEL / RECORD /
  entry_points.txt / top_level.txt / licenses/LICENSE / licenses/NOTICE），用于许可证合规与来源追溯。

## 补丁放在哪里

上游已经实现朋友圈联合匹配、真实动态 `tid` 和安全取消点赞。鲸鲸仍需适配的微信界面兼容逻辑放在 `bridge/moment_compat.py`：

- OpenCV 模板匹配前保证图像数组连续；
- 定位微信 4.2.x 的评论入口和发送按钮；
- 评论发送前清理残留草稿；
- 禁用易误操作的右键动态单元格兜底。

这样 `vendor/wechatauto` 永远能和上游 manifest 对齐，升级只需换目录、重算清单；
`tests/vendor-wechatauto.test.js` 会验证 vendor 与运行库的包版本、文件清单和上游接口。

## 为什么固定

1. **正确性**：`scripts/prepare-sticker-runtime.py` 只在打包暂存目录中适配已知的上游实现
   （`uia_driver.py` 的 `_search_button`、`accessibility.py` 的进程/模块探测）。
   它按源码结构做替换，布局一变就 `raise RuntimeError('unknown ... layout')` 停住。
   上游一改动，构建就会在不可预期的地方炸，固定版本才能让构建结果可复现。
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
6. 断网全量构建一次（或用不可达的 `-Mirror` 验证不依赖索引），再真机发一条消息确认。

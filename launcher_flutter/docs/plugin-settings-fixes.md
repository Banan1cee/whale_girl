# 插件设置表单修复与验证记录

## 对照依据

- `launcher/PluginDetailPanel.cs`：声明式字段、可选字段清除、数组编辑及旧设置回退。
- `launcher/PluginSettingFormat.cs`：颜色、时间、时段归一化。
- `launcher/PluginSettingSlider.cs`：数字精度与连续取值规则。

## 已实现及专项证据

| 行为 | 当前实现 | 自动验证 |
|---|---|---|
| 标量与嵌套分组 | 按 schema 生成，未编辑可选字段不填默认值 | plugin_settings_form_test.dart |
| 受限布尔枚举 | 使用下拉，只有声明值可选 | plugin_settings_form_test.dart |
| 数字范围 | 滑块配合精确输入，不强制按步长吸附 | plugin_slider_spec_test.dart；表单点击和拖动测试 |
| 可选字段清除 | 移除字段；对象清除重置子草稿 | plugin_settings_form_test.dart |
| 数组编辑 | 新增、删除、排序、数量上限；对象行独立编辑 | plugin_settings_form_test.dart |
| 颜色与时间格式 | 有效编辑归一化，非法草稿保留且保存拒绝 | plugin_setting_formats_test.dart；plugin_settings_validation_test.dart |
| 颜色选择器 | RGB 三通道、取消保留草稿、确认后写回 `#RRGGBB` | plugin_settings_form_test.dart |
| 旧配置不合法 | 原始 JSON 回退，阻止非法返回表单；数据不静默转换 | dialog_regressions_test.dart |
| 保存失败 | 保留输入和弹窗，恢复按钮以便重试 | dialog_regressions_test.dart |

## 未完成或未证明

- 时间仍为文本输入，不是完整 WPF 时间控件。
- 对象数组目前采用纵向分组，不等同于 WPF 桌面表格布局。
- 数字滑块键盘步进未按 WPF SmallChange 完整验收。
- 文件、目录选择器已接入，但原生取消、成功及异常尚未实测。
- 插件工具运行、权限和授权代次、安装后热更新与真实宿主联调尚需逐项核对。
- 缺少 WPF 并排视觉证据；Linux/macOS 未实测。
- schema 校验仍需与宿主共享注册表支持范围逐项核对，不能称为完整协议等价。

## 本次验证快照

`flutter test --no-pub`：71 项通过，1 项跳过。此数字只代表当前测试集合，不代表整个迁移计划完成。

本记录不替代十页控件差异清单，也不把构建成功或无布局异常视为视觉验收。

### 提交前复核

- Flutter 静态分析无问题；全量测试 71 通过、1 跳过。
- Windows Release 构建成功；本次未完成 WPF 并排及 Linux/macOS 实机验收。
- 本地配置读写专项测试、分层检查通过。
- 暂存源码导出快照：隐私扫描通过，发布检查 22 项通过。工作目录扫描仍命中被忽略的本机构建缓存，不将这些缓存纳入提交或发布。

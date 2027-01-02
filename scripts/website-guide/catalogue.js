'use strict';

// 链接使用稳定短名，不依赖中文标题和仓库路径。省略文件名的条目取自官网原有分步教程。
const categories = [
  ['start', '快速开始', [
    ['首次使用', [
      ['install', '下载与安装'], ['model', '配置模型'], ['wechat-bridge', '接入微信'], ['first-reply', '测试第一条回复'],
    ]],
    ['故障排查', [
      ['troubleshooting', '常见问题'], ['logs', '功能日志', '功能日志'], ['data', '备份与隐私'], ['recovery', '升级与恢复'],
    ]],
    ['其他设备', [
      ['phone-control', '手机远程控制'], ['remote-console', '远程控制排障', '../tools/remote-console/README'],
      ['linux', 'Linux 部署', 'linux-deployment'], ['docker', 'Docker 部署', 'docker/windows-online'],
    ]],
  ]],
  ['features', '功能指南', [
    ['工作台', [
      ['workbench-43', '功能设置'], ['settings', '设置说明', '设置说明'], ['notifications', '公告与通知', '公告与通知'],
    ]],
    ['微信与聊天', [
      ['wechat', '微信与群聊', '接入微信'], ['background', '后台发送', '微信消息后台发送'],
      ['group-chat', '群聊主动搭话', '群聊主动搭话'], ['moments-guide', '朋友圈', '朋友圈实现'],
      ['diary', '日记', '日记功能'], ['memory', '记忆系统', '记忆系统'],
    ]],
    ['知识与工具', [
      ['knowledge', '知识库', 'knowledge-base'], ['search', '联网搜索', '搜索模块'], ['agent', 'Agent 工具', 'Agent工具链'],
    ]],
  ]],
  ['extensions', '插件与主题', [
    ['使用插件', [
      ['plugins', '安装与启用'], ['plugin-permissions', '权限与数据'], ['plugin-verification', '来源与校验'],
      ['plugin-install', '安装、更新和回退', '插件下载指南'], ['plugin-security', '安全检测', '插件安全检测'],
      ['plugin-risk', '第三方插件风险', '插件免责声明'],
    ]],
    ['创作与投稿', [
      ['author-skill', '用 AI 制作插件'], ['plugin-author', '插件作者入门', '插件作者入门'],
      ['plugin-tools', '只读 Agent 工具', '只读Agent插件工具'], ['plugin-submit', '分享与投稿'], ['market-rules', '插件市场规范', '插件市场规范'],
    ]],
    ['个性化', [
      ['persona-packs', '人设打包与分享', '人设打包与分享'], ['sticker-packs', '表情包制作与分享', '表情包制作与分享'],
      ['themes', '主题', '主题'], ['theme-regions', '主题功能区', '主题功能区'],
    ]],
  ]],
  ['android', '安卓测试版', [
    ['安装与使用', [
      ['android-install', '安装与首次回复', 'android:TESTING'], ['android-compat', '设备兼容', 'android:COMPATIBILITY'],
      ['android-help', '常见问题', 'android:HELP'], ['android-guide', '进阶使用手册', 'android:GUIDE'],
    ]],
    ['版本与开发', [
      ['android-readme', '项目说明', 'android:README'], ['android-changelog', '更新记录', 'android:CHANGELOG'],
      ['android-privacy', '隐私说明', 'android:PRIVACY'], ['android-notice', '署名与许可', 'android:NOTICE'],
      ['android-build', '本地构建', 'android:BUILD'], ['android-contribute', '参与贡献', 'android:CONTRIBUTING'],
    ]],
  ]],
  ['development', '开发文档', [
    ['开发入门', [
      ['contributing', '贡献指南', '../CONTRIBUTING'], ['architecture', '架构总览', '架构总览'],
      ['launcher', 'Flutter 启动器', '../launcher_flutter/README'], ['gateway', '网关协议', 'GATEWAY'],
      ['capabilities', '能力契约规范', '能力契约规范'], ['scheduling', '统一信息调度', '统一调度规范'],
    ]],
    ['构建与维护', [
      ['packaging', '打包与签名', '打包与签名'], ['code-signing', '代码签名策略', 'CODE_SIGNING_POLICY'],
      ['updates', '强制更新与熔断', '强制更新与熔断'], ['linux-data', 'Linux 数据布局', 'linux-wcdb-layout'],
      ['bridge-review', '桥接接口回归复盘', '桥接接口回归复盘'],
    ]],
    ['开发计划（未发布）', [
      ['plans', '5.0 计划', '5.0更新/README'], ['plans-upgrade', '整体升级', '5.0更新/整体升级计划'],
      ['plans-themes', '主题系统', '5.0更新/主题系统改进计划'], ['plans-tasks', '分批工作项', '5.0更新/分批工作项'],
      ['plans-baseline', '性能基线', '5.0更新/性能基线'],
    ]],
    ['历史审查记录', [
      ['audits', '审查说明', 'audit/README'], ['audit-fixes', '修复记录', 'audit/00-fixes'],
      ['audit-kernel', '内核与通信', 'audit/01-kernel-comm'], ['audit-process', '跨进程', 'audit/02-cross-process'],
      ['audit-modules', '功能模块', 'audit/03-modules'], ['audit-capabilities', '能力契约', 'audit/04-capabilities'],
      ['audit-launcher', '启动器契约', 'audit/05-launcher-contracts'], ['audit-prompt', '审查提示词', 'audit/PROMPT-gpt6.3A'],
    ]],
  ]],
  ['releases', '版本记录', [
    ['发行与版本', [
      ['download-check', '下载与校验', 'DOWNLOAD'], ['windows-changelog', 'Windows 更新记录', 'CHANGELOG'],
      ['linux-changelog', 'Linux 更新记录', 'linux/CHANGELOG'], ['docker-changelog', 'Docker 更新记录', 'docker/CHANGELOG'],
      ['fixes', '问题修复记录', 'BUGS'],
    ]],
    ['隐私与许可', [
      ['privacy', '隐私政策', 'PRIVACY'], ['credits', '素材署名与许可', 'NOTICE'],
      ['license', '开源许可', '../LICENSE'], ['third-party', 'FFmpeg 许可证', 'licenses/FFmpeg-LGPL-2.1.txt'],
    ]],
  ]],
  ['languages', '多语言', [
    ['项目介绍', [
      ['readme', '简体中文', '../README'], ['zh-tw', '繁體中文', 'README.zh-TW'], ['english', 'English', 'README.en'],
      ['japanese', '日本語', 'README.ja'], ['korean', '한국어', 'README.ko'],
    ]],
  ]],
];
// 市场左栏只放入门教程，名称和顺序与文档一致。
const pluginTopics = categories.find(([id]) => id === 'extensions')[2]
  .flatMap(([, items]) => items).filter(([, , file]) => !file);
module.exports = { categories, pluginTopics };

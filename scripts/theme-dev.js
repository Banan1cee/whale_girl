'use strict';
const fs = require('node:fs');
const path = require('node:path');
const http = require('node:http');
const {TextDecoder} = require('node:util');

// The same file runs in the host, the author skill and a standalone project.
const bundledKit = path.resolve(__dirname, '../assets/theme-dev');
const fromSkill = fs.existsSync(path.join(bundledKit, 'catalog.json'));
const examples = fromSkill ? path.join(bundledKit, 'templates') :
  path.resolve(__dirname, '../launcher_flutter/examples');
const engines = new Set(['html', 'webview2']);
const textAsset = /\.(?:html?|json|txt)$/i;
const extendedAsset = /\.(?:html?|json|txt|mjs|avif|ico|otf)$/i;
const types = {'.html': 'text/html', '.htm': 'text/html', '.css': 'text/css',
  '.js': 'text/javascript', '.mjs': 'text/javascript', '.svg': 'image/svg+xml',
  '.mp4':'video/mp4', '.webm':'video/webm',
  '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.gif': 'image/gif',
  '.webp': 'image/webp', '.avif': 'image/avif', '.ico': 'image/x-icon',
  '.woff': 'font/woff', '.woff2': 'font/woff2', '.ttf': 'font/ttf', '.otf': 'font/otf',
  '.json': 'application/json', '.txt': 'text/plain'};

// Keep validation available in copied .whale-dev projects without a running launcher.
function validateDialogSpec(value, contract = developerCatalog().dialogStyle) {
  const record = item => item !== null && typeof item === 'object' && !Array.isArray(item);
  const label = (v, max) => typeof v === 'string' && v.length <= max && v.trim().length &&
    !/[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/.test(v);
  const limits = {label:40,titleText:120,bodyText:512};
  function invalid(key) { throw new Error('Invalid ' + key + ' in theme.json'); }
  function check(group, data, key, level = 2) {
    if (!record(data)) invalid(key);
    const rules = contract[group];
    for (const [name,v] of Object.entries(data)) {
      const here = key + '.' + name;
      const rule = Object.hasOwn(rules,name) ? rules[name] : null;
      if (name === 'dark' && level === 0) {
        check('style',v,here,1);
      } else if (level < 2 && (name === 'variants' || name === 'byTitle') || rule === 'actions') {
        if (!record(v) || Object.keys(v).length > 64) invalid(here);
        for (const [id,style] of Object.entries(v)) {
          if (name === 'variants' ? !/^[a-zA-Z][a-zA-Z0-9_.-]{0,63}$/.test(id) : !label(id,120)) invalid(here);
          check(rule === 'actions' ? 'button' : 'style',style,here + '.' + id);
        }
      } else if (rule === 'labels') {
        if (!record(v) || Object.keys(v).length > 96 ||
            Object.entries(v).some(([k,text])=>!label(k,120)||!label(text,160))) invalid(here);
      } else if (typeof rule === 'string' && record(contract[rule])) {
        check(rule,v,here);
      } else if (rule === 'color') {
        if (typeof v !== 'string' || !/^#?(?:[A-F0-9]{6}|[A-F0-9]{8})$/i.test(v.trim())) invalid(here);
      } else if (rule === 'bool') {
        if (typeof v !== 'boolean') invalid(here);
      } else if (Object.hasOwn(limits,rule)) {
        if (!label(v,limits[rule])) invalid(here);
      } else if (Array.isArray(rule)) {
        if (rule.length === 2 && rule.every(Number.isFinite)) {
          if (!Number.isFinite(v) || v < rule[0] || v > rule[1] ||
              (['corner','duration'].includes(name) && !Number.isInteger(v))) invalid(here);
        } else if (!rule.includes(v)) invalid(here);
      } else invalid(here);
    }
  }
  check('style',value,'dialog',0);
  function luminance(hex) {
    const rgb = parseInt(hex.trim().slice(-6),16);
    const channel = byte => {
      const c = (byte & 255) / 255;
      return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
    };
    return 0.2126 * channel(rgb >> 16) + 0.7152 * channel(rgb >> 8) + 0.0722 * channel(rgb);
  }
  function contrast(fg,bg,group) {
    if (!fg || !bg) return;
    const a = luminance(fg), b = luminance(bg);
    if ((Math.max(a,b) + .05)/(Math.min(a,b) + .05) < 4.5) {
      throw new Error('Low contrast in dialog.' + group + ' for theme.json');
    }
  }
  function merge(...layers) {
    const out = Object.create(null);
    for (const layer of layers) {
      for (const [key,v] of Object.entries(layer || {})) {
        if (record(v) && record(out[key])) out[key]=merge(out[key],v);
        else out[key]=v;
      }
    }
    return out;
  }
  const {dark={},variants={},byTitle={},...base} = value;
  const {variants:nightVariants={},byTitle:nightTitles={},...night} = dark;
  for (const mode of [false,true]) {
    const defaults = mode ? merge(base,night) : base;
    const layers = [defaults];
    for (const [shared,extra] of [[variants,nightVariants],[byTitle,nightTitles]]) {
      for (const id of new Set([...Object.keys(shared),...Object.keys(extra)])) {
        layers.push(merge(defaults,shared[id],mode && extra[id]));
      }
    }
    for (const skin of layers) {
      contrast(skin.body?.color,skin.surface,'body');
      contrast(skin.body?.color,skin.surfaceEnd,'body');
      contrast(skin.title?.color,skin.header?.surface || skin.surface,'title');
      for (const name of ['button','confirm','cancel','danger','input','menu']) {
        const role = ['confirm','cancel','danger'].includes(name) ? merge(skin.button,skin[name]) : skin[name];
        contrast(role?.color,role?.surface,name);
      }
      for (const button of Object.values(skin.actions || {})) contrast(button.color,button.surface,'actions');
    }
  }
}

function validatePermissions(theme) {
  const grants = theme.permissions === undefined ? [] : theme.permissions;
  const {permissions,dialogStyle} = developerCatalog();
  if (Object.hasOwn(theme,'dialog')) validateDialogSpec(theme.dialog,dialogStyle);
  if (!Array.isArray(grants) || grants.some(key => !permissions.includes(key)) ||
      grants.length !== new Set(grants).size) throw new Error('Expected unique, supported theme permissions');
  const embedded = grants.includes('features.embed');
  if (!embedded && grants.some(key => ['features.invoke', 'settings.fields.read', 'settings.fields.write'].includes(key))) {
    throw new Error('Feature commands and setting fields require features.embed');
  }
  if (!embedded) return;
  if (theme.ui?.layout !== 'full' || !engines.has(theme.ui.engine)) {
    throw new Error('features.embed requires full HTML layout');
  }
  const {sdk, platforms} = theme.compatibility || {};
  if (sdk !== undefined && (typeof sdk !== 'string' ||
      !/^(?:\^1\.0\.\d+|\^?1\.1\.0)$/.test(sdk))) {
    throw new Error('features.embed requires a range compatible with SDK 1.1.0');
  }
  if (platforms !== undefined && (!Array.isArray(platforms) || !platforms.includes('windows'))) {
    throw new Error('features.embed requires Windows');
  }
}

function validate(directory) {
  const root = fs.realpathSync(directory);
  const files = new Map();
  const names = new Set();
  function read(name, limit = 2 * 1024 * 1024) {
    if (typeof name !== 'string' || !/^[A-Za-z0-9._/-]+$/.test(name) ||
        name.split('/').some(part => !part || part.endsWith('.') ||
          /^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)/i.test(part))) {
      throw new Error(`Invalid resource path: ${name}`);
    }
    let current = root;
    for (const part of name.split('/')) {
      current = path.join(current, part);
      if (fs.lstatSync(current).isSymbolicLink()) throw new Error(`Links are not allowed: ${name}`);
    }
    if (names.has(name.toLowerCase())) throw new Error(`Duplicate resource: ${name}`);
    names.add(name.toLowerCase());
    const stat = fs.statSync(current);
    if (!stat.isFile() || !stat.size || stat.size > limit) throw new Error(`Resource size invalid: ${name}`);
    const data = fs.readFileSync(current);
    if (/\.(json|html?|txt|css|m?js|svg)$/i.test(name)) new TextDecoder('utf-8', {fatal: true}).decode(data);
    files.set(name, data);
    return data;
  }
  const manifest = JSON.parse(read('plugin.json', 32 * 1024));
  if (manifest.format !== 'whale-plugin/1' || manifest.kind !== 'theme' ||
      manifest.runtime !== 'theme-runtime' || manifest.entry !== 'theme.json') {
    throw new Error('Expected whale-plugin/1 theme-runtime manifest with theme.json entry');
  }
  const theme = JSON.parse(read(manifest.entry, 64 * 1024));
  const ui = theme.ui;
  if (!manifest.id || theme.id !== manifest.id || !manifest.name || !manifest.version || theme.schema !== 1) {
    throw new Error('This tool supports Schema 1 themes only');
  }
  if (ui !== undefined && (ui === null || typeof ui !== 'object' || Array.isArray(ui))) throw new Error('ui must be an object');
  const layout = ui?.layout;
  validatePermissions(theme);
  const bg = theme.background;
  if (bg) {
    if (bg.image && bg.html) throw new Error('Choose an image or an HTML background');
    if (bg.image) read(bg.image, 5 * 1024 * 1024);
    if (bg.html) {
      if (!/\.html?$/i.test(bg.html)) throw new Error('HTML wallpaper required');
      read(bg.html);
    }
    if (bg.script) {
      if (!bg.html || !/\.js$/i.test(bg.script)) throw new Error('A background script requires background.html');
      read(bg.script);
    }
  }
  if (layout && layout !== 'full') throw new Error('ui.layout only supports full; partial themes omit it');
  const fields = layout === 'full' ? ['layout', 'engine', 'entry', 'script', 'fallback', 'assets'] :
    ['surfaces', 'chrome', 'assets'];
  if (layout === 'full' && theme.permissions?.includes('features.embed')) fields.push('chrome');
  if (ui && Object.keys(ui).some(key => !fields.includes(key))) {
    throw new Error('Unknown ui field');
  }
  if (layout === 'full' && (!engines.has(ui.engine) || ui.fallback !== 'native' || !/\.html?$/i.test(ui.entry || ''))) {
    throw new Error('Full HTML themes require an HTML entry and native fallback');
  }
  if (ui?.entry) read(ui.entry);
  if (ui?.script) {
    if (!/\.js$/i.test(ui.script)) throw new Error('JavaScript script required');
    read(ui.script);
  }
  const surfaces = ui?.surfaces || [];
  if (ui?.surfaces !== undefined && !Array.isArray(ui.surfaces)) throw new Error('ui.surfaces must be an array');
  if (surfaces.length > 12) throw new Error('At most 12 surfaces allowed');
  for (const surface of surfaces) {
    if (!surface || typeof surface !== 'object' || !/\.html?$/i.test(surface.entry || '')) throw new Error('Partial surface HTML entry required');
    if (Object.keys(surface).some(key => !['pages', 'page', 'engine', 'entry', 'script', 'class', 'mode'].includes(key))) throw new Error('Unknown partial surface field');
    if (!engines.has(surface.engine)) throw new Error('Partial surfaces require html or webview2');
    if (surface.entry === bg?.html || (surface.script && surface.script === bg?.script)) {
      throw new Error('Wallpaper and surfaces require separate entries');
    }
    if (surface.mode !== undefined && !['replace', 'overlay'].includes(surface.mode)) throw new Error('Partial surface mode is invalid');
    const pages = surface.pages || (surface.page ? [surface.page] : []);
    if ((surface.page==='startup' || (Array.isArray(pages) && pages.includes('startup'))) &&
        (surfaces.length!==1 || pages.length!==1 || (surface.pages && surface.page) ||
         layout || theme.permissions?.length || ui.chrome || bg?.image || bg?.html ||
         (surface.mode && surface.mode!=='replace'))) throw new Error('startup requires one standalone unprivileged replacement surface');
    if (!Array.isArray(pages) || pages.length === 0 || pages.some(page => typeof page !== 'string' || !/^[a-z][a-z0-9-]{1,31}$|^\*$/.test(page))) throw new Error('Partial surface pages are invalid');
    if (!files.has(surface.entry)) read(surface.entry);
    if (surface.script) {
      if (!/\.js$/i.test(surface.script)) throw new Error('JavaScript script required');
      if (!files.has(surface.script)) read(surface.script);
    }
  }
  const assets = ui?.assets === undefined ? [] : ui.assets;
  if (!Array.isArray(assets)) throw new Error('assets must be an array');
  if (assets.length > 50) throw new Error('At most 50 assets allowed');
  for (const asset of assets) {
    if (/\.(mp4|webm)$/i.test(asset) && !surfaces.some(s=>s.page==='startup'||s.pages?.includes('startup'))) throw new Error('Video requires startup page');
    if (typeof asset !== 'string' || !Object.hasOwn(types, path.posix.extname(asset).toLowerCase())) {
      throw new Error(`Unsupported asset: ${asset}`);
    }
    const bytes = read(asset, textAsset.test(asset) ? 256 * 1024 : undefined);
    if (/\.json$/i.test(asset)) JSON.parse(new TextDecoder().decode(bytes));
  }
  const webview2 = ui?.engine === 'webview2' || surfaces.some(surface => surface.engine === 'webview2');
  if (webview2 && theme.compatibility?.platforms && !theme.compatibility.platforms.includes('windows')) {
    throw new Error('webview2 requires Windows');
  }
  const styledDialog = Object.keys(theme.dialog || {}).some(key=>!['surface','corner','border'].includes(key));
  if (styledDialog || webview2 || (layout !== 'full' && assets.length) || /\.htm$/i.test(ui?.entry) || assets.some(name => extendedAsset.test(name))) {
    const [major, minor] = String(manifest.minAppVersion).split('.').map(Number);
    if (!/^\d+\.\d+\.\d+(?:\.\d+)?$/.test(manifest.minAppVersion) || major < 4 || (major === 4 && minor < 10)) {
      throw new Error(styledDialog ? 'Extended dialog styles require minAppVersion 4.10.0 or later' :
        'Extended web resources require minAppVersion 4.10.0 or later');
    }
  }
  // 只打包清单声明的文件，让源码 README 和本地开发文件留在项目目录。
  if (files.size > 62) throw new Error('At most 62 files allowed');
  if ([...files.values()].reduce((size, data) => size + data.length, 0) > 16 * 1024 * 1024) {
    throw new Error('Theme exceeds 16 MiB');
  }
  return {manifest, theme, files};
}

function crc32(data) {
  let crc = 0xffffffff;
  for (const byte of data) {
    crc ^= byte;
    for (let bit = 0; bit < 8; bit++) crc = (crc >>> 1) ^ ((crc & 1) ? 0xedb88320 : 0);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function zip(files) {
  const local = [], central = [];
  let offset = 0;
  // 按包内路径排序，固定 DOS 日期，确保不同主机能复现同一份 ZIP。
  for (const [name, data] of [...files].sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0)) {
    const filename = Buffer.from(name);
    const header = Buffer.alloc(30);
    header.writeUInt32LE(0x04034b50);
    header.writeUInt16LE(20, 4);
    header.writeUInt16LE(0x800, 6);
    header.writeUInt16LE(0x21, 12); // 1980-01-01
    header.writeUInt32LE(crc32(data), 14);
    header.writeUInt32LE(data.length, 18);
    header.writeUInt32LE(data.length, 22);
    header.writeUInt16LE(filename.length, 26);
    const record = Buffer.alloc(46);
    record.writeUInt32LE(0x02014b50);
    record.writeUInt16LE(20, 4);
    header.copy(record, 6, 4, 28);
    record.writeUInt32LE(offset, 42);
    local.push(header, filename, data);
    central.push(record, filename);
    offset += header.length + filename.length + data.length;
  }
  const directory = Buffer.concat(central);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50);
  end.writeUInt16LE(files.size, 8);
  end.writeUInt16LE(files.size, 10);
  end.writeUInt32LE(directory.length, 12);
  end.writeUInt32LE(offset, 16);
  const result = Buffer.concat([...local, directory, end]);
  if (result.length > 16 * 1024 * 1024) throw new Error('ZIP exceeds 16 MiB');
  return result;
}

function developerCatalog() {
  const local = path.join(__dirname, 'catalog.json');
  const file = fs.existsSync(local) ? local : fromSkill ? path.join(bundledKit,'catalog.json') :
    path.join(examples,'theme-dev/catalog.json');
  const catalog = JSON.parse(fs.readFileSync(file,'utf8'));
  if (fs.existsSync(local)) return catalog;
  const labels = path.join(path.dirname(file),'action-labels.json');
  return {...catalog,labels:JSON.parse(fs.readFileSync(labels,'utf8'))};
}

// Reuse the native SDK's geometry, popup lifecycle and attribute bindings.
// The preview replaces only the privileged side of the channel.
function previewSdk() {
  const local = path.join(__dirname, 'mock-sdk.js');
  if (fs.existsSync(local)) return fs.readFileSync(local,'utf8');
  const sdk = fs.readFileSync(fromSkill ? path.join(bundledKit, 'feature-sdk.txt') :
    path.join(__dirname,'../launcher_flutter/lib/data/theme/theme_sdk.dart'),'utf8');
  const shared = sdk.match(/\/\/ <feature-sdk>([\s\S]+?)\/\/ <\/feature-sdk>/);
  if (!shared) throw new Error('Missing shared feature SDK');
  const mock = fs.readFileSync(fromSkill ? path.join(bundledKit,'mock-sdk.js') :
    path.join(examples,'theme-dev/mock-sdk.js'),'utf8');
  return 'window.whaleFeatureFactory = function(call){\n' + shared[1] +
    '\nreturn {featureApi,openField,dialogApi,dialogSkin};};\nwindow.whalePreviewCatalog='+
    JSON.stringify(developerCatalog())+';\n'+mock;
}

function installTools(directory) {
  const tools = path.join(directory, '.whale-dev');
  fs.mkdirSync(tools);
  fs.copyFileSync(__filename, path.join(tools, 'theme-dev.js'), fs.constants.COPYFILE_EXCL);
  fs.writeFileSync(path.join(tools,'mock-sdk.js'),previewSdk(),{flag:'wx'});
  fs.writeFileSync(path.join(tools,'catalog.json'),JSON.stringify(developerCatalog(),null,2)+'\n',{flag:'wx'});
  const types = fromSkill ? path.join(bundledKit, 'whale.d.ts') :
    path.join(__dirname, '../launcher_flutter/docs/whale.d.ts');
  fs.copyFileSync(types, path.join(tools, 'whale.d.ts'), fs.constants.COPYFILE_EXCL);
  const guide = fromSkill ? path.join(__dirname,'../references/theme-self-draw.md') :
    path.join(__dirname,'../launcher_flutter/docs/theme-self-draw.md');
  fs.copyFileSync(guide, path.join(tools,'theme-self-draw.md'), fs.constants.COPYFILE_EXCL);
}

function projectGuide(variant) {
  const start = variant === 'whalehaus' ? [
    '在 `ui/pages/` 找页面。每个文件用 `sections` 列出分区和操作，用 `load` 读取数据，用 `render` 绘制内容。',
    '例如，环境检查在 `ui/pages/diagnostics.js`。工作台与诊断页共用的状态文字和连接进度在 `ui/runtime.js`，样式在 `ui/runtime.css`。',
    '切换主题在 `ui/pages/themes.js`，下载和管理文件在 `ui/pages/plugins.js`。侧栏和工作台外框在 `ui/index.html`。'
  ] : [
    '从 `ui/app.js` 开始。改 `render` 调整页面内容，改 `status` 调整运行反馈。样式在 `ui/style.css`。',
    '用 `entry.id` 区分页面，读取 `model` 并在用户操作时调用 `run(command)`。导航、取消旧请求、调用原生编辑器由 `ui/host.js` 处理。'
  ];
  return [
    '# 第一次改页面', ...start, '下面的命令在当前工程目录运行。',
    '```sh\nnode .whale-dev/theme-dev.js list 自检\nnode .whale-dev/theme-dev.js locate . diagnostics.checks\nnode .whale-dev/theme-dev.js serve . 4173\n```',
    '浏览器预览使用示例数据。改完后停止预览并打包。',
    '```sh\nnode .whale-dev/theme-dev.js validate .\nnode .whale-dev/theme-dev.js pack . ../my-theme.zip\n```',
    '在鲸鲸 4.10 的插件市场导入 ZIP，在「外观与主题」启用。用鼠标单击看得见的按钮，确认正文、操作结果、失败反馈以及切回原生外观。只通过预览或打包不能作为桌面点击验收。',
    '工程可以自行组织。新增脚本和样式要在 `theme.json` 的 `ui.assets` 声明，并在 HTML 中引用。清单的 `ui.script` 由宿主加载一次。这个说明文件和 `.whale-dev/` 不进入主题包。'
  ].join('\n\n')+'\n';
}

function initialize(directory, variant = 'full') {
  if (!['full', 'light', 'minimal', 'color', 'dialog', 'partial', 'startup', 'workspace', 'selfdraw', 'whalehaus'].includes(variant)) throw new Error('Template must be full, light, minimal, color, dialog, startup, partial, workspace, selfdraw or whalehaus');
  const destination = path.resolve(directory);
  const id = path.basename(destination);
  if (!/^[a-z][a-z0-9-]{0,47}$/.test(id) || /^(con|prn|aux|nul|com[1-9]|lpt[1-9])$/.test(id)) throw new Error('Directory basename must be a valid theme ID');
  if (fs.existsSync(destination)) throw new Error('Destination exists; refusing overwrite');
  const sourceNames = variant === 'color' ? ['html-color-theme', 'color-theme'] :
    variant === 'dialog' ? ['dialog-theme'] :
    variant === 'whalehaus' ? ['whalehaus'] : [`html-${variant}-theme`];
  const source = sourceNames.map(name => path.join(examples, name)).find(fs.existsSync);
  if (!source) throw new Error(`Template not found: ${variant}`);
  const project = validate(source);
  fs.mkdirSync(destination);
  try {
    for (const [name, bytes] of project.files) {
      const file = path.join(destination, name);
      fs.mkdirSync(path.dirname(file), {recursive: true});
      fs.writeFileSync(file, bytes, {flag: 'wx'});
    }
    for (const name of ['plugin.json', 'theme.json']) {
      const file = path.join(destination, name);
      const value = JSON.parse(fs.readFileSync(file, 'utf8'));
      value.id = id; value.name = id;
      fs.writeFileSync(file, JSON.stringify(value, null, 2) + '\n');
    }
    installTools(destination);
    if (variant === 'selfdraw' || variant === 'whalehaus') {
      fs.writeFileSync(path.join(destination,'README.md'),projectGuide(variant),{flag:'wx'});
    }
  } catch (error) {
    fs.rmSync(destination, {recursive: true, force: true});
    throw error;
  }
  return destination;
}

const dialogPreview = `
  <form id="example">
    <label>弹窗标题 <input id="heading" maxlength="120" value="新建工作区" required></label>
    <label>类型 <select id="kind">
      <option value="confirm">确认</option><option value="prompt">输入</option>
      <option value="alert">提示</option><option value="danger">删除</option>
      <option value="choice">选项</option>
    </select></label>
    <label><input id="night" type="checkbox"> 深色</label>
    <button type="submit">预览弹窗</button>
  </form>
  <script src="/__whale/mock.js"></script>
  <script>
  document.getElementById('example').onsubmit=async event=>{
    event.preventDefault();
    const title=document.getElementById('heading').value.trim();
    if(!title)return;
    await whale.dialogs.configure({dark:document.getElementById('night').checked});
    const kind=document.getElementById('kind').value;
    const message='你可以在外观与主题中随时切换。';
    if(kind==='prompt')await whale.dialogs.prompt({title,label:'名称',initial:'鲸鲸'});
    else if(kind==='choice')await whale.dialogs.choice({title,message,
      actions:[{id:'copy',label:'存为副本'},{id:'save',label:'保存',role:'confirm'}]});
    else if(kind==='alert')await whale.dialogs.alert({title,message});
    else await whale.dialogs.confirm({title,message,danger:kind==='danger',confirm:kind==='danger'?'删除':'确定'});
  };
  </script>`;

function previewServer(directory) {
  const mock = previewSdk();
  return http.createServer((request, response) => {
    try {
      const pathname = decodeURIComponent(new URL(request.url, 'http://localhost').pathname);
      const result = validate(directory);
      const version = JSON.stringify([...result.files].map(([name, data]) => [name, data.length, crc32(data)]));
      response.setHeader('Cache-Control', 'no-store');
      if (pathname === '/__whale/version') {
        response.setHeader('Content-Type', 'application/json');
        response.end(JSON.stringify(version));
        return;
      }
      if (pathname === '/__whale/mock.js') {
        response.setHeader('Content-Type', 'text/javascript; charset=utf-8');
        const data = Object.fromEntries((result.theme.ui?.assets || []).filter(name => textAsset.test(name))
          .map(name => [name, new TextDecoder().decode(result.files.get(name))]));
        response.end('window.whalePreviewPermissions='+JSON.stringify(result.theme.permissions || [])+
          ';\nwindow.whalePreviewDialog='+JSON.stringify(result.theme.dialog || {})+
          ';\nwindow.whalePreviewAssets='+JSON.stringify(data)+';\n'+mock);
        return;
      }
      const background = result.theme.background;
      const rootEntry = result.theme.ui?.entry || result.theme.ui?.surfaces?.find(surface => surface.entry)?.entry ||
        background?.html || background?.image;
      if (pathname === '/' && !rootEntry) {
        const colors = result.theme.colors || {};
        response.setHeader('Content-Type', 'text/html; charset=utf-8');
        const escapeHtml = value => String(value).replace(/[&<>"']/g, char => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[char]));
        const safeColor = value => String(value).replace(/[^#(),.%\w\s-]/g, '');
        response.end(`<!doctype html><meta charset="utf-8"><title>${escapeHtml(result.theme.name)}</title><style>
          :root{font-family:system-ui,sans-serif;color:${safeColor(colors.text || '#17202b')};background:${safeColor(colors.background || '#f7f9fc')}}
          body{margin:0;padding:48px}main{max-width:760px;margin:auto}h1{font-size:32px}section{display:flex;gap:12px;flex-wrap:wrap}
          .swatch{width:140px;padding:16px;border-radius:10px;background:${safeColor(colors.surface || '#fff')};border:1px solid ${safeColor(colors.border || '#d6dde7')}}
          .chip{height:48px;border-radius:8px;margin-bottom:8px}
          #example{margin-top:24px;display:flex;align-items:center;flex-wrap:wrap;gap:14px}
          #example :is(input:not([type=checkbox]),select,button),dialog button{font:inherit;padding:8px 12px;border-radius:12px;border:1px solid #b3bfe0}
          #example button{background:#194edc;color:white;cursor:pointer}
          dialog{box-sizing:border-box}dialog h2,dialog p{margin:0}dialog h2{margin-bottom:12px}
          dialog button{overflow-wrap:anywhere}
        </style><main><h1>${escapeHtml(result.theme.name)}</h1><p>Schema 1 token preview</p><section>${Object.entries(colors).map(([key,value]) => `<div class="swatch"><div class="chip" style="background:${safeColor(value)}"></div><b>${escapeHtml(key)}</b><div>${escapeHtml(value)}</div></div>`).join('')}</section>${result.theme.dialog ? dialogPreview : ''}</main>`);
        return;
      }
      const name = pathname === '/' ? rootEntry : pathname.slice(1);
      let data = result.files.get(name);
      if (!data) {response.writeHead(404); response.end('Undeclared resource'); return;}
      response.setHeader('Content-Type', `${types[path.extname(name).toLowerCase()] || 'application/octet-stream'}; charset=utf-8`);
      const surface = result.theme.ui?.surfaces?.find(item => item.entry === name);
      if ((name === rootEntry && name !== background?.image) || surface) {
        const base = `/${encodeURI(path.posix.dirname(name)).replaceAll('"', '%22')}/`;
        const wallpaper = name === background?.html;
        const scriptName = wallpaper ? background.script : surface?.script || result.theme.ui?.script;
        const script = scriptName ? `<script src="/${encodeURI(scriptName).replaceAll('"', '%22')}"></script>` : '';
        const reload = `<script>const previewVersion=${JSON.stringify(version)};setInterval(async()=>{try{const next=await(await fetch('/__whale/version')).json();if(next!==previewVersion)location.reload();}catch(_){}},1000);</script>`;
        data = Buffer.from(data.toString('utf8').replace(/<head\b[^>]*>/i,
          match => `${match}<base href="${base}">` + (wallpaper ? '' : '<script src="/__whale/mock.js"></script>'))
          .replace(/<\/body>/i, `${script}${reload}</body>`));
      }
      response.end(data);
    } catch (error) {response.writeHead(400, {'Content-Type': 'text/plain; charset=utf-8'}); response.end(error.message);}
  });
}

// 启动走独立的运行时接口。和分区命令分开列出，避免作者误用 features.run。
const runtimeSections = new Map([
  ['status.overview', '工作台首页 启动鲸鲸 重试启动 启动失败 启动按钮 运行控制 #power runtime.start'],
  ['diagnostics.checks', '运行诊断 启动鲸鲸 重试启动 启动失败 启动按钮 runtime.start']
]);

function describeFeature(id) {
  const {features, fields, labels={}, models, pageFields} = developerCatalog();
  const entry = features.find(feature => feature.id === id);
  if (!entry) throw new Error('Unknown feature. Run list [keyword] to find a feature ID.');
  const {permission,requests} = models[entry.id];
  return {
    ...entry, permission,
    actions: entry.actions.map(action => ({
      action, label: labels[entry.id]?.[action] || action,
      method: requests.includes(action) ? 'pages.execute' : 'features.run'
    })),
    pageFields: pageFields[entry.id] ?? null,
    settings: fields.filter(field => field.feature === entry.id)
  };
}

// 只读清单声明的资源。作者可以改目录结构，也可以完全不用示例的分区注册表。
function locateFeature(directory, id) {
  const feature = describeFeature(id);
  const {theme, files} = validate(directory);
  const ui = theme.ui;
  const surface = ui?.layout === 'full' ? ui : ui?.surfaces?.find(item =>
    (item.pages || [item.page]).some(key => key === feature.page || key === '*'));
  if (!surface) throw new Error('No HTML surface for ' + feature.page + ' in this theme.');
  const expected = 'ui/pages/' + feature.page + '.js';
  const module = files.get(expected)?.toString('utf8');
  const split = module?.includes('window.WhalePages.' + feature.page);
  const edit = split ? expected : surface.script || surface.entry;
  const shared = [];
  if (split && runtimeSections.has(id)) {
    for (const file of ['ui/runtime.js', 'ui/runtime.css']) if (files.has(file)) shared.push(file);
  }
  if (!split && files.has('ui/host.js')) shared.push('ui/host.js');
  const result = {edit, shared, entryHtml: surface.entry, ...feature};
  if (runtimeSections.has(id)) {
    result.start = {
      method:'runtime.start', permission:'runtime.control',
      declared:(theme.permissions || []).includes('runtime.control'),
      requiresUserAction:true
    };
  }
  // 首页电源按钮在分区之外。仅当页面、控件和脚本都匹配参考工程时才补充这些路径。
  if (split && id === 'status.overview' && surface.script &&
      /<button\b[^>]*\sid=["']power["']/.test(files.get(surface.entry)?.toString('utf8')) &&
      files.get(surface.script)?.includes('#power')) {
    const button = {selector:'#power', edit:surface.entry, handler:surface.script};
    if (files.get('ui/style.css')?.includes('#power.start-now')) button.style = 'ui/style.css';
    if (files.get('ui/runtime.js')?.includes('启动鲸鲸')) button.label = 'ui/runtime.js';
    if (files.get('ui/controls.js')?.includes('runtimeMenu')) button.menu = 'ui/controls.js';
    result.homeButton = button;
  }
  return result;
}

function run([command, directory, output, ...extra]) {
  if (command === 'dialogs') {
    const {dialogStyle} = developerCatalog();
    if (output !== undefined || directory && !Object.hasOwn(dialogStyle,directory)) {
      throw new Error('dialogs [' + Object.keys(dialogStyle).join('|') + ']');
    }
    console.log(JSON.stringify(directory ? dialogStyle[directory] : dialogStyle,null,2));
    return;
  }
  if (command === 'list') {
    const {features,fields,labels={},pageFields={}}=developerCatalog();
    const term=(directory||'').toLowerCase();
    const rows=features.map(f=>[f.id,f.label,[f.keywords,runtimeSections.get(f.id)].filter(Boolean).join(' '),f.actions.join(' ')])
      .concat(fields.map(f=>[f.path,f.label,f.feature,f.direct?'read/write':'editor']),
        features.flatMap(f=>f.actions.map(a=>[f.id+'#'+a,labels[f.id]?.[a]||a,'command'])),
        Object.entries(pageFields).flatMap(([id,group])=>group.fields.map(f=>[f.path,f.label,id,group.write])));
    console.log(rows.filter(row=>row.join(' ').toLowerCase().includes(term)).map(row=>row.join('\t')).join('\n'));
    return;
  }
  if (command === 'inspect') {
    if (!directory || output !== undefined) throw new Error('inspect <feature-id> (see list)');
    console.log(JSON.stringify(describeFeature(directory),null,2));
    return;
  }
  if (command === 'locate') {
    if (!directory || !output || extra.length) throw new Error('locate <directory> <feature-id>');
    console.log(JSON.stringify(locateFeature(directory, output),null,2));
    return;
  }
  if (command === 'init') {
    if (!directory) throw new Error('init <new-directory> [full|light|minimal|color|dialog|partial|startup|workspace|selfdraw|whalehaus]');
    console.log(initialize(directory, output));
    return;
  }
  if (!['validate', 'pack', 'serve'].includes(command) || !directory || (command === 'pack' && !output)) {
    throw new Error('Usage: node scripts/theme-dev.js list [keyword] | inspect <feature-id> | locate <directory> <feature-id> | dialogs [group] | init <new-directory> [selfdraw|workspace] | validate <directory> | pack <directory> <output.zip> | serve <directory> [port]');
  }
  const result = validate(directory);
  if (command === 'serve') {
    const port = output === undefined ? 4173 : Number(output);
    if (!Number.isInteger(port) || port < 0 || port > 65535) throw new Error('Invalid port');
    const server = previewServer(directory);
    server.on('error', error => {console.error(error.message); process.exitCode = 1;});
    server.listen(port, '127.0.0.1', () => console.log(`Theme preview http://127.0.0.1:${server.address().port}/`));
  }
  if (command === 'pack') fs.writeFileSync(output, zip(result.files), {flag: 'wx'});
  console.log(`${result.manifest.id}: ${result.files.size} declared files validated${command === 'pack' ? `; wrote ${output}` : ''}`);
  console.log('Host installation remains the authoritative compatibility check.');
}

if (require.main === module) {
  try { run(process.argv.slice(2)); }
  catch (error) { console.error(error.message); process.exitCode = 1; }
}
module.exports = {validate, validatePermissions, validateDialogSpec, developerCatalog, zip, previewServer, initialize, installTools, locateFeature, run};

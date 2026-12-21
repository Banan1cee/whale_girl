'use strict';
const fs = require('node:fs');
const path = require('node:path');
const http = require('node:http');
const {TextDecoder} = require('node:util');

function validate(directory) {
  const root = fs.realpathSync(directory);
  const files = new Map();
  function read(name) {
    if (typeof name !== 'string' || !name || name.includes('\\') || name.includes(':') ||
        name.split('/').some(part => !part || part === '.' || part === '..') || path.isAbsolute(name)) {
      throw new Error(`Invalid resource path: ${name}`);
    }
    let current = root;
    for (const part of name.split('/')) {
      current = path.join(current, part);
      if (fs.lstatSync(current).isSymbolicLink()) throw new Error(`Links are not allowed: ${name}`);
    }
    const data = fs.readFileSync(current);
    if (!data.length || data.length > 2 * 1024 * 1024) throw new Error(`Resource size invalid: ${name}`);
    if (/\.(json|html|css|js|svg)$/i.test(name)) new TextDecoder('utf-8', {fatal: true}).decode(data);
    if (files.has(name)) throw new Error(`Duplicate resource: ${name}`);
    files.set(name, data);
    return data;
  }
  const manifest = JSON.parse(read('plugin.json'));
  if (manifest.format !== 'whale-plugin/1' || manifest.kind !== 'theme' ||
      manifest.runtime !== 'theme-runtime' || manifest.entry !== 'theme.json') {
    throw new Error('Expected whale-plugin/1 theme-runtime manifest with theme.json entry');
  }
  const theme = JSON.parse(read(manifest.entry));
  const ui = theme.ui;
  if (!manifest.id || theme.id !== manifest.id || !manifest.name || !manifest.version ||
      theme.schema !== 1 || ui?.layout !== 'full' || ui.engine !== 'html' || ui.fallback !== 'native') {
    throw new Error('This tool supports Schema 1 full HTML themes only');
  }
  if (Object.keys(ui).some(key => !['layout', 'engine', 'entry', 'script', 'fallback', 'assets'].includes(key))) {
    throw new Error('Unknown full-layout field');
  }
  if (!/\.html$/i.test(ui.entry)) throw new Error('HTML entry required');
  read(ui.entry);
  if (ui.script) {
    if (!/\.js$/i.test(ui.script)) throw new Error('JavaScript script required');
    read(ui.script);
  }
  if (ui.assets !== undefined && !Array.isArray(ui.assets)) throw new Error('assets must be an array');
  if ((ui.assets || []).length > 50) throw new Error('At most 50 assets allowed');
  for (const asset of ui.assets || []) {
    if (typeof asset !== 'string' || !/\.(css|js|png|jpg|jpeg|webp|gif|svg|woff|woff2|ttf)$/i.test(asset)) {
      throw new Error(`Unsupported asset: ${asset}`);
    }
    read(asset);
  }
  // 只打包清单声明的文件，让源码 README 和本地开发文件留在项目目录。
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
  for (const [name, data] of files) {
    const filename = Buffer.from(name);
    const header = Buffer.alloc(30);
    header.writeUInt32LE(0x04034b50);
    header.writeUInt16LE(20, 4);
    header.writeUInt16LE(0x800, 6);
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

function initialize(directory, variant = 'full') {
  if (!['full', 'light'].includes(variant)) throw new Error('Template must be full or light');
  const destination = path.resolve(directory);
  const id = path.basename(destination);
  if (!/^[a-z][a-z0-9-]{0,47}$/.test(id) || /^(con|prn|aux|nul|com[1-9]|lpt[1-9])$/.test(id)) throw new Error('Directory basename must be a valid theme ID');
  if (fs.existsSync(destination)) throw new Error('Destination exists; refusing overwrite');
  const source = path.join(__dirname, `../launcher_flutter/examples/html-${variant}-theme`);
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
    const tools = path.join(destination, '.whale-dev');
    fs.mkdirSync(tools);
    fs.copyFileSync(__filename, path.join(tools, 'theme-dev.js'), fs.constants.COPYFILE_EXCL);
    fs.copyFileSync(path.join(__dirname, '../launcher_flutter/examples/theme-dev/mock-sdk.js'), path.join(tools, 'mock-sdk.js'), fs.constants.COPYFILE_EXCL);
    fs.copyFileSync(path.join(__dirname, '../launcher_flutter/docs/whale.d.ts'), path.join(tools, 'whale.d.ts'), fs.constants.COPYFILE_EXCL);
  } catch (error) {
    fs.rmSync(destination, {recursive: true, force: true});
    throw error;
  }
  return destination;
}

function previewServer(directory) {
  const localMock = path.join(__dirname, 'mock-sdk.js');
  const mock = fs.readFileSync(fs.existsSync(localMock) ? localMock : path.join(__dirname, '../launcher_flutter/examples/theme-dev/mock-sdk.js'));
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
        response.end(mock);
        return;
      }
      const name = pathname === '/' ? result.theme.ui.entry : pathname.slice(1);
      let data = result.files.get(name);
      if (!data) {response.writeHead(404); response.end('Undeclared resource'); return;}
      const types = {'.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript',
        '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.json': 'application/json'};
      response.setHeader('Content-Type', `${types[path.extname(name)] || 'application/octet-stream'}; charset=utf-8`);
      if (name === result.theme.ui.entry) {
        const base = `/${encodeURI(path.posix.dirname(name)).replaceAll('"', '%22')}/`;
        const script = result.theme.ui.script ? `<script src="/${encodeURI(result.theme.ui.script).replaceAll('"', '%22')}"></script>` : '';
        const reload = `<script>const previewVersion=${JSON.stringify(version)};setInterval(async()=>{try{const next=await(await fetch('/__whale/version')).json();if(next!==previewVersion)location.reload();}catch(_){}},1000);</script>`;
        data = Buffer.from(data.toString('utf8').replace(/<head\b[^>]*>/i,
          match => `${match}<base href="${base}"><script src="/__whale/mock.js"></script>`)
          .replace(/<\/body>/i, `${script}${reload}</body>`));
      }
      response.end(data);
    } catch (error) {response.writeHead(400, {'Content-Type': 'text/plain; charset=utf-8'}); response.end(error.message);}
  });
}

if (require.main === module) {
  try {
    const [command, directory, output] = process.argv.slice(2);
    if (command === 'init') {
      if (!directory) throw new Error('init <new-directory> [full|light]');
      console.log(initialize(directory, output));
      process.exit(0);
    }
    if (!['validate', 'pack', 'serve'].includes(command) || !directory || (command === 'pack' && !output)) {
      throw new Error('Usage: node scripts/theme-dev.js validate <directory> | pack <directory> <output.zip> | serve <directory> [port]');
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
  } catch (error) { console.error(error.message); process.exitCode = 1; }
}
module.exports = {validate, zip, previewServer, initialize};

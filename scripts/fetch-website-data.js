'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { describeError } = require('../src/infra/errors');
const { syncSupporters } = require('./website-supporters');
const APP = 'Banan1cee/whale_girl';
const MARKET = 'Muzi0336/WG-plugins';
const INDEXES = ['index-v5.json', 'index-personas.json'];
const COMMIT_ID = /^(?:[a-f0-9]{40}|[a-f0-9]{64})$/;

async function collectPages(readPage) {
  const result = [];
  for (let page = 1; page <= 100; page += 1) {
    const items = await readPage(page);
    if (!Array.isArray(items)) throw new Error('GitHub 分页数据无效');
    result.push(...items);
    if (items.length < 100) return result;
  }
  throw new Error('GitHub 分页超过安全上限，拒绝发布截断的历史');
}

async function getJson(url, token) {
  const headers = { 'User-Agent': 'WhaleGirl-Website', Accept: 'application/vnd.github+json' };
  // Token 只用于 GitHub API，不转发给原始文件或重定向目标。
  if (token && new URL(url).hostname === 'api.github.com') headers.Authorization = `Bearer ${token}`;
  let response;
  try {
    response = await fetch(url, { headers, redirect: 'error', signal: AbortSignal.timeout(30000) });
  } catch (error) {
    error.code = error.cause?.code || error.code;
    error.detail = `${new URL(url).hostname} ${error.cause?.message || error.message}`;
    throw error;
  }
  if (!response.ok) {
    const error = new Error('官网数据请求失败');
    error.status = response.status;
    error.detail = new URL(url).pathname;
    throw error;
  }
  return response.json();
}

function catalogEntry(item, index) {
  if (index !== 'index-v5.json') return { ...item, SourceIndex: index };
  const manifest = item?.manifest;
  const archive = item?.package;
  if (!manifest || manifest.format !== 'whale-plugin/1' || !archive) {
    throw new Error('统一插件目录缺少 manifest/package');
  }
  // 官网展示层沿用平铺字段；只转换目录元数据，不执行插件或改变下载校验。
  // 上界和分段兼容范围一并带出：官网详情页本来就有「最高声明版本」的展示位，
  // 这里漏传会让它永远显示不出来，看上去就像插件只声明了下界。
  return {
    Id: manifest.id, Name: manifest.name, Author: manifest.author,
    Version: manifest.version, MinAppVersion: manifest.minAppVersion,
    ...(manifest.maxAppVersion === undefined ? {} : { MaxAppVersion: manifest.maxAppVersion }),
    ...(manifest.appCompatibility === undefined ? {} : { AppCompatibility: manifest.appCompatibility }),
    Description: manifest.description, Api: 5, Level: manifest.level, Kind: 'plugin',
    Provides: manifest.provides, Calls: manifest.calls, DataAccess: manifest.dataAccess || [],
    Download: archive.download, Sha256: archive.sha256, SourceIndex: index,
  };
}

async function fetchData(token = process.env.GH_TOKEN) {
  const api = name => `https://api.github.com/repos/${name}`;
  const [releases, head, repo, supporters] = await Promise.all([
    collectPages(page => getJson(`${api(APP)}/releases?per_page=100&page=${page}`, token)),
    getJson(`${api(MARKET)}/commits/main`, token),
    // Star 数缺失时仍发布官网，按钮继续链接至仓库。
    getJson(api(APP), token).catch(() => null),
    syncSupporters(),
  ]);
  if (!COMMIT_ID.test(head.sha)) throw new Error('插件市场源码 commit 无效');
  const catalogs = await Promise.all(INDEXES.map(async index => {
    let items;
    try { items = await getJson(`https://raw.githubusercontent.com/${MARKET}/${head.sha}/${index}`); }
    catch (error) {
      // 市场尚未发布 index-v5.json 时官网仍可发布人设目录；v5 一旦存在就必须是合法数组。
      if (index === 'index-v5.json' && error.status === 404) return [];
      throw error;
    }
    if (!Array.isArray(items)) throw new Error(`插件目录格式无效：${index}`);
    return items.map(item => catalogEntry(item, index));
  }));
  const feeds = require('./platform-releases').platformFeeds(releases);
  const windows = feeds.windows;
  // Windows 更换运行库时只有完整包，仍需保留正式清单里的新标识。
  for (const feed of [windows, feeds.docker]) {
    const item = releases.find(r => r.tag_name === feed.tag);
    if (!item || !(feed.platform === 'windows' ? feed.packages.full : feed.packages.slim)) continue;
    const name = feed.platform === 'windows' ? 'release-manifest.json' : 'docker-images.json';
    const asset = item.assets.find(a => a.name === name);
    if (!asset || asset.size > 524288) continue;
    const response = await fetch('https://github.com/' + APP + '/releases/download/' + feed.tag + '/' + name,
      { signal: AbortSignal.timeout(15000) });
    if (!response.ok) throw new Error('无法读取 ' + feed.tag + '/' + name);
    const bytes = Buffer.from(await response.arrayBuffer());
    if ('sha256:' + require('node:crypto').createHash('sha256').update(bytes).digest('hex') !== asset.digest) {
      throw new Error(name + ' 校验失败');
    }
    const metadata = JSON.parse(bytes.toString('utf8'));
    if (feed.platform === 'windows') {
      item.runtime_id = metadata.runtime_id;
      // GitHub 正文可单独精简，更新源优先保留已校验清单中的完整说明。
      if (typeof metadata.release_details === 'string' && metadata.release_details.trim()) {
        item.manifestDetails = metadata.release_details;
      }
    } else item.images = metadata.images;
  }
  const latest = releases.find(item => item.tag_name === windows.tag);
  if (!latest) throw new Error('缺少可下载的 Windows 正式版');
  if (supporters.source !== 'live') console.warn('爱发电同步失败：' + (supporters.snapshot ? '沿用上次名单' : '暂无可用快照'));
  return { latest, releases, stars: repo?.stargazers_count, plugins: catalogs.flat(), sourceCommit: head.sha, fetchedAt: new Date().toISOString(), supporters: supporters.snapshot };
}

if (require.main === module) {
  const output = process.argv[2];
  if (!output) throw new Error('用法：node scripts/fetch-website-data.js <输出 JSON>');
  fetchData().then(data => {
    fs.mkdirSync(path.dirname(path.resolve(output)), { recursive: true });
    fs.writeFileSync(output, JSON.stringify(data, null, 2) + '\n');
    console.log(`官网数据：${data.releases.length} 个发行版本，${data.plugins.length} 个插件`);
  }).catch(error => { console.error(describeError(error)); process.exitCode = 1; });
}

module.exports = { catalogEntry, collectPages, fetchData, COMMIT_ID };

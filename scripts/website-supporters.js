'use strict';

const AFDIAN = 'https://ifdian.net';
const CREATOR = 'Banan1ce';
const SNAPSHOT_FILE = 'supporters.json';
const PREVIOUS_SNAPSHOT = 'https://wgirl.zyyc.cc/' + SNAPSHOT_FILE;
const MAX_PAGES = 100;
const MAX_PAGE_SIZE = 20;

async function getJson(url) {
  const response = await fetch(url, {
    headers: { Accept: 'application/json' },
    redirect: 'error',
    signal: AbortSignal.timeout(10000),
  });
  if (!response.ok) throw new Error('赞助名单请求失败（HTTP ' + response.status + '）');
  return response.json();
}

function validateSnapshot(snapshot) {
  const { syncedAt, names } = snapshot || {};
  if (typeof syncedAt !== 'string' || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/.test(syncedAt)
      || !Number.isFinite(Date.parse(syncedAt)) || new Date(syncedAt).toISOString() !== syncedAt
      || !Array.isArray(names) || names.length > MAX_PAGES * MAX_PAGE_SIZE
      || names.some(name => typeof name !== 'string' || !name.trim() || name.length > 160)) {
    throw new Error('赞助名单快照格式无效');
  }
  return { syncedAt, names };
}

async function fetchSupporters(readJson) {
  // 只读公开创作者页使用的榜单，保留爱发电已处理过的显示昵称。
  const profile = await readJson(new URL('/api/user/get-profile-by-slug?url_slug=' + CREATOR, AFDIAN));
  const user = profile?.data?.user;
  const publicList = user?.creator?.show_sponsor_list;
  const publicSponsors = user?.creator?.privacy_public_sponsor;
  if (profile?.ec !== 200 || user?.url_slug !== CREATOR
      || typeof user.user_id !== 'string' || !/^[a-f0-9]{32}$/.test(user.user_id)
      || ![0, 1].includes(publicList) || ![0, 1].includes(publicSponsors)) {
    throw new Error('无法确认爱发电公开榜单');
  }
  if (publicList === 0 || publicSponsors === 0) return [];

  const seen = new Set();
  const names = [];
  for (let page = 1; page <= MAX_PAGES; page += 1) {
    const url = new URL('/api/creator/get-sponsors', AFDIAN);
    url.search = new URLSearchParams({ user_id: user.user_id, page: String(page) });
    const response = await readJson(url);
    const { list, has_more } = response?.data || {};
    if (response?.ec !== 200 || ![0, 1].includes(has_more) || !Array.isArray(list)
        || list.length > MAX_PAGE_SIZE || (has_more && !list.length)) {
      throw new Error('爱发电榜单分页无效');
    }
    for (const item of list) {
      if (typeof item?.user_id !== 'string' || !item.user_id || seen.has(item.user_id)) {
        throw new Error('爱发电榜单分页重复或缺少标识');
      }
      seen.add(item.user_id);
      names.push(item.name);
    }
    if (!has_more) return names.reverse();
  }
  throw new Error('爱发电榜单超过分页上限');
}

async function syncSupporters(readJson = getJson) {
  try {
    const names = await fetchSupporters(readJson);
    return { snapshot: validateSnapshot({ syncedAt: new Date().toISOString(), names }), source: 'live' };
  } catch {
    // 只有完整取得新名单才更新时间，避免把半页或错误响应当成正式结果覆盖。
    try {
      const snapshot = validateSnapshot(await readJson(new URL(PREVIOUS_SNAPSHOT)));
      return { snapshot, source: 'previous' };
    } catch {
      return { snapshot: null, source: 'unavailable' };
    }
  }
}

module.exports = { SNAPSHOT_FILE, syncSupporters, validateSnapshot };

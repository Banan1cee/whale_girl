"use strict";
// Only reads existing files; does not start the kernel or migrate the library.
const path = require('node:path');
const root = process.cwd();
const { loadConfig } = require(path.join(root, 'src/infra/config'));
const stickers = require(path.join(root, 'src/adapters/stickers'));
(async () => {
  const config = loadConfig({ root, readOnly: true });
  const dir = stickers.stickerDir(config, root);
  const categories = Object.entries(stickers.EMOTIONS).map(([key, label]) => ({ key, label }));
  for (const cat of stickers.readExtraCategories(config, root)) {
    categories.push({ key: stickers.extraKey(cat.label), label: cat.label });
  }
  const seen = new Set(categories.map(cat => cat.label));
  const fs = require('node:fs/promises');
  try {
    for (const entry of await fs.readdir(dir, { withFileTypes: true })) {
      if (entry.isDirectory() && !entry.name.startsWith('.') && !seen.has(entry.name)) {
        const label = stickers.cleanCategoryLabel(entry.name);
        if (label === entry.name) categories.push({ key: stickers.extraKey(label), label });
      }
    }
  } catch (error) { if (error.code !== 'ENOENT') throw error; }
  const emotions = [];
  for (const cat of categories) {
    const items = await stickers.categoryItemsAsync(dir, cat.key);
    emotions.push({ ...cat, items, count: items.length });
  }
  const meanings = require(path.join(root, 'src/adapters/stickerMeanings'));
  await meanings.forConfig(config).refresh({ readOnly: true });
  meanings.annotate(config, emotions);
  process.stdout.write(JSON.stringify({ ok: true, dir, ...meanings.settings(config),
    configuredDir: config.sticker?.dir || '',
    testChat: config.sticker?.testChat || '文件传输助手',
    demandChance: config.sticker?.demandChance ?? 0.7,
    collectReceived: config.sticker?.collectReceived === true, emotions }));
})().catch(() => { process.stderr.write('读取本地图库失败'); process.exitCode = 1; });

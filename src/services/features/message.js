'use strict';

/**
 * 发送能力。
 *
 * 插件要发消息只能排队到宿主的发送通道（桥接来领）：kind='plugin' 会带上
 * 插件 id + 安装包摘要，撤销授权后队列里未发出的任务会被取消、已领取的标未确认。
 * 返回 queued 只代表「已排队」，不是微信已送达；插件不得把它当送达证据。
 *
 * 文字转语音走 delivery:'voice'；播放已有 WAV 要求独立授权，仍由原队列处理。
 *
 * 发言范围（禁言 / 白名单）不在能力里另判一套：排进队列不等于能发，桥接真正发送前
 * 用 src/core/wechatSendPolicy 的同一个规则核对；这里只保留插件身份（必须有插件上下文）。
 *
 * message.submit@1 保持注册表里的 enabled:false：它已弃用，改用 message.send@1，
 * 故意不实现，插件调用时由分发层直接报 host_capability_disabled。
 */

const { error, text } = require('./helpers');
const { capturePluginAuthorization } = require('../pluginTaskAuthorization');
const { resolveCoverArtifact } = require('../coverArtifact');
const stickers = require('../../adapters/stickers');
const remoteImage = require('../remoteImage');
const { getWave, stageWave, discardWave } = require('../pluginAudio');
const { pluginDataPath } = require('../pluginDataPath');
const crypto = require('node:crypto');
const path = require('node:path');

const MAX_TEXT = 16000;
const TERMINAL_STATUS = new Set(['done', 'failed', 'canceled', 'unconfirmed']);

// 调用方取消或截止时间已到时必须停手：只让分发层事后判超时的话，
// 下载完成后仍会把任务排进队列，调用方却以为没有发生副作用。
function throwIfStopped(signal, deadline) {
  if (signal?.aborted) throw error('capability_aborted');
  if (Number.isFinite(deadline) && Date.now() >= deadline) throw error('capability_timeout');
}

function create(runtime) {
  return {
    'message.status@1': (input, plugin) => {
      const owner = capturePluginAuthorization(plugin);
      // 只查同一安装和授权代次的任务；不存在与不属于调用者统一返回 unknown。
      const item = (runtime.reminders.items || []).find(row => row.id === input.id && row.kind === 'plugin'
        && row.pluginId === owner.pluginId && row.pluginHash === owner.pluginHash
        && row.pluginEpoch === owner.pluginEpoch && row.pluginAuthRevision === owner.pluginAuthRevision);
      const sticker = !item && runtime.stickerService && runtime.stickerService.jobs
        ? runtime.stickerService.jobs.get(input.id) : null;
      const ownedSticker = sticker && sticker.pluginId === owner.pluginId && sticker.pluginHash === owner.pluginHash
        && sticker.pluginEpoch === owner.pluginEpoch && sticker.pluginAuthRevision === owner.pluginAuthRevision
        ? sticker : null;
      const state = item?.status || ownedSticker?.status;
      const status = ['pending', 'retry', 'retrying'].includes(state) ? 'queued'
        : state === 'queued' || state === 'reserved' ? 'queued'
          : state === 'confirmed' ? 'done'
            : state === 'cancelled' || state === 'expired' ? 'canceled'
              : ['sending', 'done', 'failed', 'canceled', 'unconfirmed'].includes(state) ? state : 'unknown';
      // finishedAt 只在终态有值：表情任务的 at 是创建时间，不能冒充完成时间。
      const finishedAt = TERMINAL_STATUS.has(status) ? (item?.finishedAt || ownedSticker?.finishedAt || 0) : 0;
      return { id: input.id, status, confirmed: status === 'done',
        ...(Number.isFinite(finishedAt) && finishedAt > 0 ? { finishedAt: Math.max(0, finishedAt) } : {}) };
    },
    'message.send@1': (input, plugin) => {
      // kind='plugin' 的队列项必须绑定具体插件：没有插件上下文就没有撤销依据。
      if (!plugin) throw error('plugin_required');
      if (!input || typeof input !== 'object' || Array.isArray(input)) throw error('invalid_host_capability_input');
      const chatId = text(input.chatId, 120).trim();
      const content = String(input.text ?? '').replace(/\u0000/g, '').trim().slice(0, MAX_TEXT);
      if (!chatId || !content) throw error('invalid_host_capability_input');
      const authorization = capturePluginAuthorization(plugin);
      const item = runtime.reminders.enqueueNow({
        wxid: chatId,
        name: text(input.name, 80),
        chatType: input.chatType === 'group' ? 'group' : 'private',
        text: content,
        kind: 'plugin',
        ...authorization,
        pluginCall: 'message.send@1',
        delivery: input.delivery === 'voice' ? 'voice' : 'text',
      });
      return { id: String(item.id ?? '').slice(0, 80), status: 'queued', confirmed: false };
    },

    'message.sendCover@1': (input, plugin) => {
      if (!plugin) throw error('plugin_required');
      if (!input || typeof input !== 'object' || Array.isArray(input)) throw error('invalid_host_capability_input');
      const chatId = text(input.chatId, 120).trim();
      const coverId = text(input.coverId, 80).trim();
      if (!chatId || !coverId) throw error('invalid_host_capability_input');
      let artifact;
      try {
        artifact = resolveCoverArtifact(runtime.config, coverId);
      } catch (failure) {
        if (failure && failure.code) throw failure;
        throw error('cover_artifact_invalid');
      }
      const authorization = capturePluginAuthorization(plugin);
      const idempotencyKey = crypto.createHash('sha256')
        .update([authorization.pluginId, authorization.pluginHash, chatId, artifact.coverId, artifact.coverSha256].join('\0'))
        .digest('hex');
      const item = runtime.reminders.enqueueNow({
        wxid: chatId,
        name: text(input.name, 80),
        chatType: input.chatType === 'group' ? 'group' : 'private',
        text: '翻唱语音',
        kind: 'plugin',
        ...authorization,
        pluginCall: 'message.sendCover@1',
        delivery: 'cover',
        coverId: artifact.coverId,
        coverArtifact: artifact.coverArtifact,
        coverSha256: artifact.coverSha256,
        coverSize: artifact.coverSize,
        idempotencyKey,
      });
      return { id: String(item.id ?? '').slice(0, 80), status: 'queued', confirmed: false };
    },

    'message.sendAudio@1': async (input, plugin, { signal, deadline } = {}) => {
      if (!plugin) throw error('plugin_required');
      const chatId = text(input.chatId, 120).trim();
      if (!chatId) throw error('invalid_host_capability_input');
      const owner = capturePluginAuthorization(plugin);
      throwIfStopped(signal, deadline);
      const remaining = Number.isFinite(deadline) ? deadline - Date.now() : Infinity;
      let audio;
      try {
        const body = await getWave(input, plugin, { fetchImpl: runtime.fetchImpl, signal,
          timeoutMs: Math.max(1, Math.min(10000, remaining)) });
        throwIfStopped(signal, deadline);
        audio = stageWave(runtime.config, body);
        throwIfStopped(signal, deadline);
        const item = runtime.reminders.enqueueNow({
          wxid: chatId, name: text(input.name, 80), chatType: input.chatType,
          kind: 'plugin', text: '插件原音频', delivery: 'audio', pluginCall: 'message.sendAudio@1',
          ...owner, ...audio,
        });
        return { id: item.id, status: 'queued', confirmed: false };
      } catch (failure) {
        if (audio) discardWave(runtime.config, audio.audioId);
        throwIfStopped(signal, deadline);
        if (failure?.code === 'audio_timeout' && remaining < 10000) throw error('capability_timeout');
        throw failure;
      }
    },

    'message.sendImage@1': async (input, plugin, { signal, deadline } = {}) => {
      if (!plugin) throw error('plugin_required');
      if (!input || typeof input !== 'object' || Array.isArray(input)) throw error('invalid_host_capability_input');
      throwIfStopped(signal, deadline);
      const chatId = text(input.chatId, 120).trim();
      if (!chatId) throw error('invalid_host_capability_input');
      const displayName = text(input.name, 80) || chatId;
      runtime.stickerService?.requireEnabled?.();
      const localFile = text(input.file, 400).trim();
      if (localFile) {
        const authorization = capturePluginAuthorization(plugin);
        const source = path.isAbsolute(localFile) ? localFile
          : pluginDataPath(plugin.pluginData, localFile, 'file');
        const item = runtime.stickerService.enqueueFile(source, chatId, displayName,
          { ...authorization, pluginCall: 'message.sendImage@1' });
        return { id: String(item.id ?? '').slice(0, 80), status: 'queued', confirmed: false };
      }
      throwIfStopped(signal, deadline);
      const deadlineBound = Number.isFinite(deadline) && deadline - Date.now() < 10000;
      let image;
      try {
        image = await remoteImage.fetchImage(input.url, {
          fetchImpl: runtime.fetchImpl,
          signal,
          ...(Number.isFinite(deadline) ? { timeoutMs: Math.max(1, Math.min(10000, deadline - Date.now())) } : {}),
        });
      } catch (failure) {
        throwIfStopped(signal, deadline);
        if (failure?.code === 'image_download_aborted') throw error('capability_aborted');
        if (failure?.code === 'image_timeout' && deadlineBound) throw error('capability_timeout');
        if (failure?.code) throw failure;
        throw error('image_download_failed');
      }
      throwIfStopped(signal, deadline);
      const root = stickers.stickerDir(runtime.config, runtime.config.root);
      stickers.safeDirectory(path.join(root, image.folder));
      const cachedFile = remoteImage.saveImage(root, image);
      throwIfStopped(signal, deadline);
      const authorization = {
        ...capturePluginAuthorization(plugin),
        pluginCall: 'message.sendImage@1',
      };
      // 显示名只用于展示/搜索；定位会话必须用 canonical chatId，否则改昵称或
      // 备注不同时桥接会找不到会话，甚至命中另一位同名联系人。
      const item = runtime.stickerService.enqueueImage(cachedFile, displayName, authorization, chatId, image.sha256);
      return { id: String(item.id ?? '').slice(0, 80), status: 'queued', confirmed: false };
    },
  };
}

module.exports = { create, MAX_TEXT };

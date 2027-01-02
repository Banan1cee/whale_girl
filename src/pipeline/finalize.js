'use strict';

const { FRIENDLY } = require('../llm/client');

// 模型把内部 DSML 工具调用标记当正文吐出来时（完整、截断、前面带普通文字都算），
// 不能落库也不能拆成气泡发出去。竖线可能是全角或半角，截图里的形态两侧还带空格。
// 必须同时出现「<」「竖线」「DSML」「竖线」才算标记，普通的 <、| 或提到 DSML 的句子不受影响。
const DSML_MARKUP = /<\s*\/?\s*[｜|]\s*DSML\s*[｜|]/i;

function containsDsmlMarkup(text) {
  return DSML_MARKUP.test(String(text == null ? '' : text));
}

function splitActionControlMarks(input, { stripSilenceMark, stripStickerMarks, stripPatMark }) {
  let text = String(input == null ? '' : input);
  const silence = stripSilenceMark(text);
  text = silence.text;
  const sticker = stripStickerMarks(text);
  text = sticker.text;
  const pat = stripPatMark(text);
  return {
    text: pat.text,
    silenceMinutes: Number(silence.minutes) || 0,
    stickerCategory: String(sticker.category || ''),
    pat: Boolean(pat.pat),
  };
}

function stripActionControlMarks(input, strips) {
  return splitActionControlMarks(input, strips).text;
}

function createFinalizer({ persona, stripInternalTimestamps, stripSilenceMark, stripStickerMarks, stripPatMark, isFeatureOn, describeError }) {
  const strips = { stripSilenceMark, stripStickerMarks, stripPatMark };
  function finalize(decision, text, { error = false, hostActions = null } = {}) {
    let failed = error;
    if (!decision?.key) return [];
    decision.finalText = '';
    // 在解析动作标记、落库、截断和拆分气泡之前检查原文，命中就整条换成失败提示，
    // 泄漏内容里的表情、拍一拍或静默标记也不会触发动作。
    const dsmlLeaked = containsDsmlMarkup(text);
    if (dsmlLeaked) {
      this.logger?.warn?.('[finalize] stage=dsml_leak 拦截内部工具调用标记，改发失败提示');
      text = FRIENDLY.default;
      failed = true;
    }
    // 插件可以修改正文，但只有宿主原始回复的标记能触发动作。
    const parsed = splitActionControlMarks(stripInternalTimestamps(text), strips);
    text = parsed.text;
    const { silenceMinutes, stickerCategory, pat: patRequested } = dsmlLeaked ? {} : (hostActions || parsed);
    if (silenceMinutes) this.applyModelSilence(decision, silenceMinutes);
    if (stickerCategory) decision.stickerCategory = stickerCategory;
    // 开关语义走 features.isOn：默认值、字符串 "false"、缺字段都由登记表统一裁决。
    if (patRequested && decision.msg?.chatType === 'private'
        && isFeatureOn(this.config, 'pat')) {
      decision.pat = true;
      // 占额度并拿回执单号：拍没拍成要等桥接 /api/pat/ack 回来才落账（BUGS #128）。
      if (!decision.patId && typeof this.reservePat === 'function') decision.patId = this.reservePat(decision.msg);
    }
    const msg = decision.msg || {};
    if (persona.emojiChanceFor(this.config) === 0) text = persona.stripEmoji(text);
    const beforeDiary = text;
    if (/\[\[diary:[^\]]{1,32}\]\]/i.test(text)) text = this.expandDiaryMark(decision, text);
    if (!text) return [];

    // 先检查完整内容，防止截断、拆分掩盖群聊隐私泄漏。
    if (typeof this.guardGroupText === 'function') text = this.guardGroupText(decision, text).text;
    const whole = decision.action === 'command' || decision.diaryExpanded;
    if (!whole) text = persona.limitReply(text, persona.maxCharsFor(this.config, msg));
    const bubbles = whole ? [text] : persona.splitBubbles(text, {
      maxBubbles: this.config.chat.maxBubbles,
      preferSeparate: msg.separateRequested,
    });
    if (!bubbles.length) return [];
    decision.finalText = text;
    this._guardGroupReply(decision, bubbles);
    decision.separateText = Boolean(msg.separateRequested && bubbles.length > 1);
    // 聊天记忆只记录最终可发内容，日记原文留在独立存档里。
    const storeText = decision.diaryExpanded
      ? beforeDiary.replace(/\[\[diary:[^\]]{1,32}\]\]/gi, '（读取日记）')
      : decision.finalText;
    try {
      const saved = this.store.appendMessage(decision.key, {
        role: 'assistant',
        name: this.config.persona.name,
        replyToUserId: msg.senderId,
        text: storeText,
        ts: this.now().getTime(),
        failed,
      });
      if (!failed && saved?.seq && decision.nativeLinkCalls) {
        const token = Symbol();
        saved[this.nativeLinkTag] = token;
        this.nativeLinkHistory.delete(decision.key);
        if (this.nativeLinkHistory.size >= 16) this.nativeLinkHistory.delete(this.nativeLinkHistory.keys().next().value);
        this.nativeLinkHistory.set(decision.key, { token, calls: decision.nativeLinkCalls, expires: this.now().getTime() + 1800000 });
      }
    } catch (err) {
      this.logger && this.logger.error('写入回复失败（照常发送）：' + describeError(err));
    }
    if (!failed && decision.generatedTitle) {
      try { this.store.setGeneratedTitle?.(decision.key, decision.generatedTitle); }
      catch (err) { this.logger?.warn('保存会话标题失败：' + describeError(err)); }
    }
    // 每轮一个 checkpoint：重启后能知道停在哪、episode 有没有关
    try {
      this.store.checkpoint(decision.key);
    } catch (err) {
      this.logger && this.logger.error('写 checkpoint 失败（照常发送）：' + describeError(err));
    }
    return bubbles;
  }
  return { finalize };
}

module.exports = { createFinalizer, splitActionControlMarks, stripActionControlMarks };

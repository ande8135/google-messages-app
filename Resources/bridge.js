/*
 * Relay bridge — injected into https://messages.google.com/web by the native app.
 *
 * Responsibilities:
 *   1. Observe the Google Messages DOM and post compact JSON snapshots
 *      (connection phase, conversation list, open thread) to the native side.
 *   2. Expose commands on window.__relay that the native side calls with
 *      WKWebView.callAsyncJavaScript (open a conversation, send, attach, …).
 *
 * Google Messages has no public API, so everything here depends on its markup.
 * All selectors live in SEL below, each with fallbacks, so a markup change is a
 * one-line fix. Use Develop ▸ Inspect (Safari ▸ Develop ▸ Relay) to find new ones.
 */
(() => {
  'use strict';
  if (window.__relay) return;

  const post = (type, payload) => {
    try {
      window.webkit?.messageHandlers?.relay?.postMessage(JSON.stringify({ type, payload }));
    } catch (_) {
      /* native side not attached (tests, plain browser) */
    }
  };

  const log = (level, message) => post('log', { level, message: String(message).slice(0, 4000) });

  // Not on Google Messages (e.g. accounts.google.com sign-in): only report the phase.
  if (location.hostname !== 'messages.google.com') {
    /** Leave the open conversation (so Google doesn't mark new messages read). */
  function closeConversation() {
    if (!currentConversationId()) return true;
    navigate('/web/conversations');
    schedule();
    return true;
  }

  window.__relay = { snapshot: () => ({ phase: 'auth' }) };
    post('phase', { phase: 'auth', banner: '' });
    return;
  }

  const SEL = {
    conversationList: ['mws-conversations-list', '[data-e2e-conversations-list]'],
    conversationItem: ['mws-conversation-list-item', '[data-e2e-conversation-list-item]'],
    conversationLink: ['a[href*="/conversations/"]'],
    conversationName: ['[data-e2e-conversation-name]', 'h2.name', '.name', 'h3'],
    conversationSnippet: ['[data-e2e-conversation-snippet]', 'mws-conversation-snippet', '.snippet-text', '.snippet'],
    conversationTime: ['[data-e2e-conversation-timestamp]', 'mws-relative-timestamp', '.timestamp'],
    avatarImg: ['mws-conversation-avatar img', 'mws-avatar img', 'mws-group-avatar img', 'img.avatar', 'img'],
    avatar: ['mws-avatar', '.avatar'],
    messageWrapper: ['mws-message-wrapper', '[data-e2e-message-wrapper]'],
    separator: ['mws-tombstone-message-wrapper', 'mws-message-separator', '[data-e2e-tombstone]'],
    messageText: ['.text-msg-content', '[data-e2e-text-message-content]', 'mws-text-message-part', '.text-msg'],
    messageImage: ['mws-image-message-part img', 'mws-media-message-part img', '.image-msg img'],
    messageStatus: ['mws-message-status', '[data-e2e-message-status]', '.msg-status'],
    messageSender: ['[data-e2e-message-sender]', '[data-e2e-sender-name]', '.sender-name', '.sender', '.participant-name'],
    messageAvatar: ['mws-avatar', '[data-e2e-avatar]'],
    reactions: ['mw-message-reactions-display', 'mws-message-reactions-display', '[data-e2e-reactions]'],
    messageTime: ['[data-e2e-message-timestamp]', 'mws-relative-timestamp'],
    threadHeader: ['[data-e2e-conversation-header]', 'mw-conversation-header', 'mws-conversation-header'],
    threadTitle: ['[data-e2e-conversation-name]', 'h2', '.title', 'h1'],
    // Live page: <div contenteditable data-e2e-message-input-box> inside mws-autosize-textarea.
    composeInput: [
      '[data-e2e-message-input-box]',
      'mws-message-compose [contenteditable="true"]',
      'mws-message-compose [contenteditable]',
      'mws-message-compose textarea',
      'textarea.input',
    ],
    sendButton: [
      'button[data-e2e-send-text-button]',
      'mws-message-send-button button',
      'mws-message-compose button[aria-label^="Send" i]',
    ],
    composeRoot: ['mws-message-compose', '[data-e2e-message-input]'],
    pickerButton: ['mws-message-compose button[data-e2e-picker-button]', 'mws-message-compose-picker-buttons button'],
    fileInput: ['mws-message-compose input[type="file"]', 'input[type="file"]'],
    qrCode: ['mw-qr-code', 'mws-qr-code', 'mw-authentication', '[data-e2e-qr-code]'],
    startChat: ['a[href$="/conversations/new"]', '[data-e2e-start-button]'],
    contactInput: ['mw-contact-chips-input input', 'input[data-e2e-contact-input]', 'mw-contact-selector input'],
    contactSuggestion: ['mw-contact-selector-button button', '[data-e2e-send-to-button]', 'mw-contact-list-item', 'mws-contact-row'],
    typing: ['mws-typing-indicator', '[data-e2e-typing-indicator]'],
    banner: ['mws-banner', 'mw-banner', '[data-e2e-banner]'],
  };

  // ---------- DOM helpers ----------
  const q = (root, list) => {
    for (const s of list) {
      try {
        const el = root.querySelector(s);
        if (el) return el;
      } catch (_) {}
    }
    return null;
  };
  const qa = (root, list) => {
    for (const s of list) {
      try {
        const els = root.querySelectorAll(s);
        if (els.length) return [...els];
      } catch (_) {}
    }
    return [];
  };
  const clean = (s) => (s || '').replace(/[\u200b-\u200f\u202a-\u202e]/g, '').replace(/[ \t]+/g, ' ').trim();
  const textOf = (el) => clean(el ? el.innerText ?? el.textContent : '');
  /** Emoji that Google draws as pictures (big lone emoji, some inline ones) carry the character in their label. */
  const EMOJI_IMG = 'img[data-is-emoji], img.emoji, img[alt][src*="emoji"]';
  const emojiLabel = (img) => img.getAttribute('aria-label') || img.getAttribute('alt') || '';
  const inReactions = (el) => !!el.closest('mw-message-reactions-display, mws-message-reactions-display, [data-e2e-reactions]');

  /** Text of a message part with picture-emoji turned back into characters. */
  function textWithEmoji(el) {
    if (!el) return '';
    const emoji = [...el.querySelectorAll(EMOJI_IMG)].filter((i) => emojiLabel(i) && !inReactions(i));
    if (!emoji.length) return textOf(el);
    const copy = el.cloneNode(true);
    const copies = [...copy.querySelectorAll(EMOJI_IMG)].filter((i) => emojiLabel(i) && !inReactions(i));
    for (const img of copies) img.replaceWith(copy.ownerDocument.createTextNode(emojiLabel(img)));
    return clean(copy.textContent);
  }

  const PICTOGRAPH = /\p{Extended_Pictographic}(?:\u200d\p{Extended_Pictographic}|[\ufe0f\u{1f3fb}-\u{1f3ff}])*/gu;

  /**
   * Animated emoji (Lottie): the character may sit in a label, or only in the
   * animation's URL (".../notoemoji/latest/1f643/lottie.json" = U+1F643).
   */
  function lottieEmoji(el) {
    for (const lottie of el.querySelectorAll('mws-lottie-animation, [class*="lottie"]')) {
      if (inReactions(lottie)) continue;
      const chain = [];
      for (let n = lottie; n && n !== el.parentElement; n = n.parentElement) chain.push(n);
      for (const node of chain) {
        for (const attr of node.attributes) {
          const direct = attr.value.match(PICTOGRAPH);
          if (direct) return direct.join('');
          const code = attr.value.match(/(?:^|[\/_=])((?:u?[0-9a-f]{4,6})(?:[-_]u?[0-9a-f]{4,6})*)(?=[\/.?]|$)/i);
          if (code && /(?:emoji|lottie|gstatic)/i.test(attr.value)) {
            const chars = code[1].split(/[-_]/).map((h) => parseInt(h.replace(/^u/i, ''), 16));
            if (chars.every((c) => c >= 0x00a9 && c <= 0x1faff)) return String.fromCodePoint(...chars);
          }
        }
      }
    }
    // Last resort: an emoji in the message's own accessibility labels (after "<name> said").
    for (const node of el.querySelectorAll('[aria-label]')) {
      if (inReactions(node)) continue;
      const found = node.getAttribute('aria-label').match(PICTOGRAPH);
      if (found) return found.join('');
    }
    return el.querySelector('mws-lottie-animation') ? 'Animated emoji' : '';
  }

  /** Emoji pictures anywhere in a message (outside reactions), for messages with no text part at all. */
  function emojiOnlyText(el) {
    return clean(
      [...el.querySelectorAll(EMOJI_IMG)]
        .filter((i) => !inReactions(i) && !i.closest('mws-avatar'))
        .map(emojiLabel)
        .join('')
    );
  }

  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const waitFor = async (fn, timeout = 8000, interval = 80) => {
    const t0 = Date.now();
    for (;;) {
      const v = fn();
      if (v) return v;
      if (Date.now() - t0 > timeout) return null;
      await sleep(interval);
    }
  };
  const idFromHref = (href) => {
    const m = (href || '').match(/conversations\/([^/?#]+)/);
    return m && m[1] !== 'new' ? decodeURIComponent(m[1]) : null;
  };
  const currentConversationId = () => idFromHref(location.pathname);

  // ---------- Scrapers ----------
  function phase() {
    if (q(document, SEL.conversationList) || qa(document, SEL.conversationItem).length) return 'ready';
    if (q(document, SEL.qrCode) || /authentication|welcome|pair/.test(location.pathname)) return 'pairing';
    return 'loading';
  }

  /**
   * Google renders a long and a short timestamp in one element and hides one with
   * CSS, so innerText can read "FridayFri" or "December 12Dec 12". Keep the long one.
   */
  function cleanTimestamp(text) {
    const t = clean(text);
    for (let i = Math.ceil(t.length / 2); i < t.length; i++) {
      const head = t.slice(0, i).trim();
      const tail = t.slice(i).trim();
      if (tail && head.length > tail.length && (head.startsWith(tail) || head.startsWith(tail.replace(/\.$/, '')))) {
        return head;
      }
    }
    return t;
  }

  /** Text of the first visible child that has text, else the element's own text. */
  function visibleTimestamp(el) {
    if (!el) return '';
    const parts = [...el.querySelectorAll('*')].filter(
      (c) => !c.children.length && clean(c.textContent) && c.getClientRects().length && getComputedStyle(c).display !== 'none'
    );
    const visible = parts.filter((c) => {
      const r = c.getBoundingClientRect();
      return r.width > 1 && r.height > 1;
    });
    if (visible.length === 1) return clean(visible[0].textContent);
    return cleanTimestamp(textOf(el));
  }

  const CLOCK = /\b(\d{1,2}:\d{2}(?:\s?[AaPp]\.?[Mm]\.?)?)(?!\d)/g;
  const DAY =
    /\b(Today|Yesterday|Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday|(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec)[a-z]*\.?\s+\d{1,2}(?:,\s*\d{4})?)\b/;

  /** A clock time (and day, when given) in a label such as "… Received on Friday at 1:05 PM." */
  function timeIn(label) {
    if (!label) return null;
    const clocks = [...label.matchAll(CLOCK)];
    if (!clocks.length) return null;
    const last = clocks.at(-1);
    const days = [...label.slice(0, last.index).matchAll(new RegExp(DAY.source, 'g'))];
    const time = last[1].replace(/\./g, '').replace(/\s*([AaPp][Mm])$/, ' $1').toUpperCase();
    return { time, day: days.length ? days.at(-1)[1] : null };
  }

  /**
   * When a message was sent. Google shows a time on only some messages, but its
   * accessibility labels and hover timestamps carry one for each.
   */
  function messageTimeOf(el) {
    const absolute = el.querySelector('mws-absolute-timestamp');
    const fromAbsolute = absolute && timeIn(clean(absolute.textContent) || absolute.getAttribute('aria-label'));
    if (fromAbsolute) return { ...fromAbsolute, source: 'absolute' };
    for (const node of [el, ...el.querySelectorAll('[aria-label]')]) {
      if (node.closest('mw-message-reactions-display, mws-message-reactions-display')) continue;
      const found = timeIn(node.getAttribute('aria-label'));
      if (found) return { ...found, source: 'aria' };
    }
    const shown = timeIn(visibleTimestamp(q(el, SEL.messageTime)));
    if (shown) return { ...shown, source: 'shown' };
    return null;
  }

  /** Google's status line without the time and separator dots (e.g. "Read"). */
  function cleanStatus(text) {
    const rest = clean((text || '').replace(CLOCK, ' ').replace(/[·•]/g, ' '));
    return rest || null;
  }

  /** Photos in a message, skipping broken ones (e.g. a revoked upload preview) and repeats. */
  function imagesOf(el) {
    const sources = qa(el, SEL.messageImage)
      .filter((img) => !(img.complete && img.naturalWidth === 0 && img.getAttribute('src')))
      .map((img) => img.getAttribute('src'))
      .filter((s) => s && !s.startsWith('data:image/svg'));
    return [...new Set(sources)];
  }

  const weightOf = (el) => (el ? parseInt(getComputedStyle(el).fontWeight, 10) || 400 : 400);

  /** Explicit unread markers on a list item (class, data attribute, label). */
  function unreadMarker(item, link) {
    const flagged = [item, link].some(
      (el) =>
        el &&
        (el.classList.contains('unread') ||
          el.getAttribute('data-e2e-is-unread') === 'true' ||
          el.getAttribute('is-unread') === 'true' ||
          /\bunread\b/i.test(el.getAttribute('aria-label') || ''))
    );
    return flagged || !!item.querySelector('.unread, [data-e2e-is-unread="true"], [is-unread="true"]');
  }

  function scrapeConversations() {
    const out = [];
    const seen = new Set();
    const items = [];
    for (const item of qa(document, SEL.conversationItem)) {
      const link = item.matches('a[href]') ? item : q(item, SEL.conversationLink);
      const id = idFromHref(link && link.getAttribute('href'));
      if (!id || seen.has(id)) continue;
      seen.add(id);

      const snippetEl = q(item, SEL.conversationSnippet);
      const snippet = textOf(snippetEl);
      // The contact photo, never an emoji picture from the message preview.
      const snippetSelector = SEL.conversationSnippet.join(',');
      const img = qa(item, SEL.avatarImg).find(
        (i) => !i.closest(snippetSelector) && !/\/emoji|emoji\//i.test(i.getAttribute('src') || '')
      );
      const src = img && img.getAttribute('src');
      items.push({ snippetEl, nameEl: q(item, SEL.conversationName) });

      out.push({
        id,
        name: textOf(q(item, SEL.conversationName)) || 'Unknown',
        snippet: snippet.replace(/\s*\n\s*/g, ' '),
        timestamp: visibleTimestamp(q(item, SEL.conversationTime)),
        unread: unreadMarker(item, link),
        fromMe: /^(you|me)\s*:/i.test(snippet),
        isGroup:
          qa(item, SEL.avatar).length > 1 ||
          item.querySelector('mws-group-avatar, [data-e2e-is-group="true"]') !== null,
        avatarURL: src && /^https:\/\//.test(src) ? src : null,
      });
    }

    // No explicit markers anywhere? Google shows unread conversations in bold:
    // flag items whose snippet is heavier than the lightest snippet in the list.
    if (!out.some((c) => c.unread) && items.length > 1) {
      for (const key of ['snippetEl', 'nameEl']) {
        const weights = items.map((x) => weightOf(x[key]));
        const lightest = Math.min(...weights);
        out.forEach((c, i) => {
          if (weights[i] >= 500 && weights[i] > lightest) c.unread = true;
        });
        if (out.some((c) => c.unread)) break;
      }
      unreadSource = out.some((c) => c.unread) ? 'font-weight' : 'none';
    } else {
      unreadSource = out.some((c) => c.unread) ? 'marker' : 'none';
    }
    return out;
  }

  let unreadSource = 'none';

  const SAID = /^(.{1,60}?)\s+(?:said|says|wrote|sent)\b/i;
  const GENERIC_LABEL = /^(avatar|profile|photo|picture|image|contact|you)\b/i;

  /**
   * Who sent an incoming message, and how we know. Google's group markup isn't
   * confirmed, so try an explicit name element, then the avatar's label, then the
   * message's accessibility label ("Alice said: …").
   */
  function senderOf(el) {
    const explicit = textOf(q(el, SEL.messageSender));
    if (explicit) return { name: explicit, source: 'selector' };
    for (const avatar of qa(el, SEL.messageAvatar)) {
      for (const node of [avatar, ...avatar.querySelectorAll('img, [aria-label], [title]')]) {
        for (const attr of ['aria-label', 'title', 'alt', 'data-e2e-sender-name']) {
          const value = clean(node.getAttribute(attr));
          if (value && value.length <= 60 && !GENERIC_LABEL.test(value)) return { name: value, source: 'avatar' };
        }
      }
    }
    for (const node of [el, ...el.querySelectorAll('[aria-label]')]) {
      const match = (node.getAttribute('aria-label') || '').match(SAID);
      if (match && !/^you$/i.test(match[1].trim())) return { name: clean(match[1]), source: 'aria' };
    }
    return null;
  }

  /**
   * Shares names within a run of consecutive incoming messages. A name above a
   * run (selector/aria) applies to the messages after it; an avatar (shown on the
   * last message of a run) applies to the messages before it.
   */
  function fillSenders(messages, found) {
    let carry = null;
    for (const m of messages) {
      if (m.kind !== 'message' || m.outgoing) carry = null;
      else if (found.has(m.id)) carry = found.get(m.id).source === 'avatar' ? null : m.sender;
      else if (carry) m.sender = carry;
    }
    carry = null;
    for (let i = messages.length - 1; i >= 0; i--) {
      const m = messages[i];
      if (m.kind !== 'message' || m.outgoing) carry = null;
      else if (found.has(m.id)) carry = found.get(m.id).source === 'avatar' ? m.sender : null;
      else if (carry && !m.sender) m.sender = carry;
    }
  }

  const EMOJI = /\p{Extended_Pictographic}|\p{Regional_Indicator}/u;
  const graphemes = (text) =>
    typeof Intl !== 'undefined' && Intl.Segmenter
      ? [...new Intl.Segmenter(undefined, { granularity: 'grapheme' }).segment(text)].map((x) => x.segment)
      : [...text];

  /** "❤️ 2 👍" → [{emoji: "❤️", count: 2}, {emoji: "👍", count: 1}] */
  function parseReactions(text) {
    const out = [];
    let digits = '';
    const flush = () => {
      if (digits && out.length) out[out.length - 1].count = parseInt(digits, 10) || 1;
      digits = '';
    };
    for (const g of graphemes(text || '')) {
      if (/^\d$/.test(g)) {
        digits += g;
      } else if (EMOJI.test(g)) {
        flush();
        out.push({ emoji: g, count: 1 });
      } else {
        flush();
      }
    }
    flush();
    const merged = new Map();
    for (const r of out) merged.set(r.emoji, (merged.get(r.emoji) || 0) + r.count);
    return [...merged].map(([emoji, count]) => ({ emoji, count }));
  }

  /** The reactions element for a message: inside it, or just after it. */
  function reactionsElement(el, wrapperSelector) {
    const inside = q(el, SEL.reactions);
    if (inside) return inside;
    let sibling = el.nextElementSibling;
    for (let i = 0; sibling && i < 3 && !sibling.matches(wrapperSelector); i++) {
      if (SEL.reactions.some((s) => sibling.matches(s))) return sibling;
      const nested = q(sibling, SEL.reactions);
      if (nested) return nested;
      sibling = sibling.nextElementSibling;
    }
    return null;
  }

  const REACTION_WORDS =
    /\b(reacted|reacts|reaction|reactions|with|to|by|from|and|this|that|message|loved|liked|laughed|emphasized|questioned|disliked|an?|the|others?|more|people|person|view|see|all|tap|click|details)\b/gi;

  /** Accessibility labels and tooltips inside a reactions element. */
  function reactionLabels(node) {
    const nodes = [node, ...node.querySelectorAll('[aria-label], [title], [data-tooltip], [mattooltip]')];
    const labels = [];
    for (const n of nodes) {
      for (const attr of ['aria-label', 'title', 'data-tooltip', 'mattooltip']) {
        const v = clean(n.getAttribute(attr));
        if (v && !labels.includes(v)) labels.push(v);
      }
    }
    return labels;
  }

  /** "Lynn Chaffey, Mom reacted with ❤️" → ["Lynn Chaffey", "Mom"] */
  function namesIn(label) {
    const stripped = graphemes(label)
      .filter((g) => !EMOJI.test(g) && !/\d/.test(g))
      .join('')
      .replace(REACTION_WORDS, ',')
      .replace(/[():;.]/g, ',');
    return stripped
      .split(/,|\s{2,}/)
      .map((x) => clean(x))
      .filter((x) => x.length > 1 && /\p{L}/u.test(x) && !/^you$/i.test(x));
  }

  /** Text of elements referenced by aria-describedby (Material tooltips live there). */
  function describedText(el) {
    return (el.getAttribute('aria-describedby') || '')
      .split(/\s+/)
      .map((id) => id && document.getElementById(id))
      .filter(Boolean)
      .map((n) => clean(n.textContent))
      .filter(Boolean)
      .join(', ');
  }

  /**
   * Live page: span.reaction[data-e2e-reaction] > span.mat-mdc-tooltip-trigger
   * [aria-describedby] > img[aria-label="😂"]. The emoji is the img label; who
   * reacted is the tooltip text, reachable through aria-describedby.
   */
  function reactionsFromItems(node) {
    const items = node.querySelectorAll('[data-e2e-reaction], .reaction');
    const merged = new Map();
    for (const item of items) {
      const labels = [item, ...item.querySelectorAll('img, [aria-label], [data-e2e-reaction-emoji]')]
        .map((n) => n.getAttribute('aria-label') || n.getAttribute('alt') || '')
        .join(' ');
      const emoji = parseReactions(`${labels} ${item.innerText || ''}`)[0]?.emoji;
      if (!emoji) continue;
      const described = [item, ...item.querySelectorAll('[aria-describedby]')].map(describedText).filter(Boolean).join(', ');
      const from = namesIn(described);
      if (/\byou\b/i.test(described)) from.push('You');
      const digits = ((item.innerText || '').match(/\d+/) || [])[0];
      const count = parseInt(digits, 10) || Math.max(1, from.length);
      const prev = merged.get(emoji);
      if (prev) {
        prev.count += count;
        prev.from = [...new Set([...prev.from, ...from])];
      } else {
        merged.set(emoji, { emoji, count, from });
      }
    }
    return [...merged.values()];
  }

  function reactionsOf(el, wrapperSelector) {
    const node = reactionsElement(el, wrapperSelector);
    if (!node) return [];
    const fromItems = reactionsFromItems(node);
    if (fromItems.length) return fromItems;
    const labels = reactionLabels(node);
    // Prefer visible text; fall back to accessibility labels ("❤️ reaction from Alice").
    let reactions = parseReactions(node.innerText || node.textContent);
    if (!reactions.length) reactions = parseReactions(labels.join(' '));
    for (const r of reactions) {
      const own = labels.filter((l) => l.includes(r.emoji));
      const source = own.length ? own : reactions.length === 1 ? labels : [];
      r.from = [...new Set(source.flatMap(namesIn))];
      if (/\byou\b/i.test(source.join(' '))) r.from.push('You');
    }
    return reactions;
  }

  function isOutgoing(el) {
    const host = el.closest('[is-outgoing]');
    if (host) return host.getAttribute('is-outgoing') === 'true';
    return el.classList.contains('outgoing') || !!el.querySelector('.outgoing');
  }

  let lastSenderSources = [];
  let lastTimeSources = [];
  let lastSkipped = [];

  function scrapeThread() {
    const conversationId = currentConversationId();
    const empty = { conversationId, title: null, messages: [], canSend: false, typing: false };
    if (!conversationId) return empty;

    const header = q(document, SEL.threadHeader);
    const title = header ? textOf(q(header, SEL.threadTitle)) || null : null;
    const selector = [...SEL.messageWrapper, ...SEL.separator].join(',');
    const messages = [];
    lastTimeSources = [];
    lastSkipped = [];
    const senders = new Map();
    const used = new Set();
    let index = 0;

    for (const el of document.querySelectorAll(selector)) {
      index += 1;
      // Skip separators nested inside a message wrapper (rare) to avoid duplicates.
      if (el.parentElement && el.parentElement.closest(selector)) continue;

      let id = el.getAttribute('msg-id') || el.getAttribute('data-e2e-message-id') || `n${index}`;
      if (used.has(id)) id = `${id}-${index}`;
      used.add(id);

      if (SEL.separator.some((s) => el.matches(s))) {
        const text = cleanTimestamp(textOf(el));
        if (text) messages.push({ id, kind: 'separator', text, outgoing: false, images: [] });
        continue;
      }

      let parts = qa(el, SEL.messageText).map(textWithEmoji).filter(Boolean);
      const images = imagesOf(el);
      if (!parts.length && !images.length) {
        // Big lone emoji are drawn as pictures rather than text.
        const emoji = emojiOnlyText(el) || lottieEmoji(el);
        if (emoji) parts = [emoji];
      }
      if (!parts.length && !images.length) {
        lastSkipped.push(el);
        continue;
      }

      const outgoing = isOutgoing(el);
      const sender = outgoing ? null : senderOf(el);
      if (sender) senders.set(id, sender);
      messages.push({
        id,
        kind: 'message',
        text: [...new Set(parts)].join('\n'),
        outgoing,
        sender: sender ? sender.name : null,
        status: cleanStatus(textOf(q(el, SEL.messageStatus))),
        timestamp: visibleTimestamp(q(el, SEL.messageTime)) || null,
        ...(() => {
          const when = messageTimeOf(el);
          lastTimeSources.push(when ? when.source : 'none');
          return { time: when ? when.time : null, day: when ? when.day : null };
        })(),
        images,
        reactions: reactionsOf(el, SEL.messageWrapper.join(',')),
      });
    }

    fillSenders(messages, senders);
    lastSenderSources = [...senders.values()].map((x) => x.source);

    const input = q(document, SEL.composeInput);
    return {
      conversationId,
      title,
      messages,
      canSend: !!input && !input.disabled,
      typing: !!q(document, SEL.typing),
    };
  }

  // When nobody is looking at the thread (window closed or app in the background)
  // only the conversation list is read: that is all alerts and the badge need.
  // Reading the thread forces layout, so skipping it saves most of the idle CPU.
  let observeThread = true;

  function snapshot() {
    const p = phase();
    const banner = textOf(q(document, SEL.banner)).slice(0, 200);
    const snap = {
      phase: { phase: p, banner },
    };
    if (p === 'ready') snap.conversations = scrapeConversations();
    if (p !== 'ready') snap.thread = { conversationId: null, title: null, messages: [], canSend: false, typing: false };
    else if (observeThread) snap.thread = scrapeThread();
    return snap;
  }

  // ---------- Change detection (only post what changed) ----------
  const last = {};
  function flush() {
    const snap = snapshot();
    for (const key of ['phase', 'conversations', 'thread']) {
      if (!(key in snap)) continue;
      const json = JSON.stringify(snap[key]);
      if (json !== last[key]) {
        last[key] = json;
        post(key, snap[key]);
      }
    }
  }
  let timer = null;
  const schedule = () => {
    if (timer) return;
    // Busy and quick while the thread is on screen; relaxed in the background.
    timer = setTimeout(() => {
      timer = null;
      flush();
    }, observeThread ? 120 : 1000);
  };
  /** Native side: whether the open thread should be read and reported. */
  function setObserveThread(on) {
    on = !!on;
    if (on === observeThread) return true;
    observeThread = on;
    if (on) {
      delete last.thread; // re-send the thread when it comes back into view
      flush();
    }
    return true;
  }
  new MutationObserver(schedule).observe(document.documentElement, {
    subtree: true,
    childList: true,
    characterData: true,
    attributes: true,
    attributeFilter: ['class', 'is-outgoing', 'data-e2e-is-unread', 'aria-label', 'src', 'disabled'],
  });
  for (const ev of ['popstate', 'hashchange', 'load']) window.addEventListener(ev, schedule);
  // Relative timestamps ("2 min") update without DOM mutations we track; refresh slowly.
  setInterval(schedule, 30000);

  // ---------- Diagnostics ----------
  // Counts how many elements each selector matches. Never includes message text.
  function selectorReport(keys = Object.keys(SEL)) {
    const report = {};
    for (const key of keys) {
      report[key] = SEL[key].map((s) => {
        let count = -1;
        try {
          count = document.querySelectorAll(s).length;
        } catch (_) {}
        return `${s} → ${count}`;
      });
    }
    return report;
  }

  function matchSummary(keys) {
    return keys
      .map((key) => {
        const hit = SEL[key].find((s) => {
          try {
            return document.querySelector(s);
          } catch (_) {
            return false;
          }
        });
        return `${key}=${hit ? `"${hit}"` : 'none'}`;
      })
      .join(' ');
  }

  // Tag/class/attribute-name outline of a subtree (no text, no attribute values).
  function outline(el, depth = 0, maxDepth = 6, lines = [], withText = false) {
    if (!el || depth > maxDepth || lines.length > 150) return lines;
    const cls = typeof el.className === 'string' && el.className.trim() ? '.' + el.className.trim().split(/\s+/).join('.') : '';
    const attrs = [...el.attributes]
      .map((a) => a.name)
      .filter((n) => n !== 'class' && n !== 'style' && !n.startsWith('_ng'))
      .map((n) => `[${n}]`)
      .join('');
    let extra = '';
    if (withText) {
      // Lengths and label shapes only, never the text itself.
      const own = [...el.childNodes].filter((n) => n.nodeType === 3).map((n) => n.textContent.trim()).join('');
      if (own) extra += ` {text:${own.length}}`;
      const label = el.getAttribute('aria-label');
      if (label) extra += SAID.test(label) ? ' {aria-label:"<name> said…"}' : ` {aria-label:${label.length}}`;
      for (const attr of ['alt', 'title']) if (el.getAttribute(attr)) extra += ` {${attr}:${el.getAttribute(attr).length}}`;
    }
    lines.push(`${'  '.repeat(depth)}${el.tagName.toLowerCase()}${cls}${attrs}${extra}`);
    for (const child of el.children) outline(child, depth + 1, maxDepth, lines, withText);
    return lines;
  }

  /** Names and sizes of the page's IndexedDB stores (no contents), to judge reading Google's cache. */
  /// The shape of a stored value (types, field names, sizes) with no content,
  /// to judge whether Google's cache could be read directly.
  function shapeOf(value, depth = 0) {
    if (value === null || value === undefined) return String(value);
    if (typeof value === 'string') return `string(${value.length})`;
    if (typeof value !== 'object') return typeof value;
    if (value instanceof ArrayBuffer) return `ArrayBuffer(${value.byteLength})`;
    if (ArrayBuffer.isView(value)) return `${value.constructor.name}(${value.byteLength})`;
    if (value instanceof Blob) return `Blob(${value.size}, ${value.type || 'no type'})`;
    if (value instanceof Date) return 'Date';
    if (Array.isArray(value)) {
      return depth > 2 ? `Array(${value.length})` : `Array(${value.length})[${value.length ? shapeOf(value[0], depth + 1) : ''}]`;
    }
    const keys = Object.keys(value);
    if (depth > 2) return `{${keys.length} keys}`;
    const out = {};
    for (const key of keys.slice(0, 12)) out[key] = shapeOf(value[key], depth + 1);
    if (keys.length > 12) out['…'] = `${keys.length - 12} more`;
    return out;
  }

  function sampleShapes(db, store) {
    return new Promise((resolve) => {
      const samples = [];
      try {
        const req = db.transaction(store, 'readonly').objectStore(store).openCursor();
        req.onsuccess = () => {
          const cursor = req.result;
          if (!cursor || samples.length >= 4) return resolve(samples);
          samples.push({ key: shapeOf(cursor.key), value: shapeOf(cursor.value) });
          cursor.continue();
        };
        req.onerror = () => resolve(samples);
      } catch (_) {
        resolve(samples);
      }
    });
  }

  async function indexedDBSummary() {
    if (!indexedDB.databases) return 'indexedDB.databases() unsupported';
    const out = [];
    for (const info of await indexedDB.databases()) {
      const summary = { name: info.name, version: info.version, stores: {} };
      try {
        const db = await new Promise((resolve, reject) => {
          const req = indexedDB.open(info.name);
          req.onsuccess = () => resolve(req.result);
          req.onerror = () => reject(req.error);
          setTimeout(() => reject(new Error('timeout')), 2000);
        });
        for (const store of db.objectStoreNames) {
          summary.samples = summary.samples || {};
          summary.samples[store] = await sampleShapes(db, store);
          summary.stores[store] = await new Promise((resolve) => {
            try {
              const req = db.transaction(store, 'readonly').objectStore(store).count();
              req.onsuccess = () => resolve(req.result);
              req.onerror = () => resolve('?');
            } catch (_) {
              resolve('?');
            }
          });
        }
        db.close();
      } catch (e) {
        summary.error = e.message;
      }
      out.push(summary);
    }
    return out;
  }

  async function diagnose() {
    const composeRoot =
      document.querySelector('mws-message-compose') ||
      (q(document, SEL.composeInput) || {}).parentElement?.parentElement ||
      document.querySelector('footer, form');
    let idb;
    try {
      idb = await indexedDBSummary();
    } catch (e) {
      idb = `failed: ${e.message}`;
    }
    const mask = (l) => l.replace(/\b\p{Lu}[\p{L}'’-]*/gu, (w) => 'X' + 'x'.repeat(Math.max(0, w.length - 1)));
    return JSON.stringify(
      {
        url: location.href,
        indexedDB: idb,
        reactionTooltips: [...document.querySelectorAll('mw-message-reactions-display [aria-describedby]')]
          .slice(0, 6)
          .map((n) => mask(describedText(n)) || '(empty)'),
        phase: phase(),
        currentConversationId: currentConversationId(),
        userAgent: navigator.userAgent,
        counts: {
          conversations: scrapeConversations().length,
          threadMessages: scrapeThread().messages.length,
        },
        selectors: selectorReport(),
        composeOutline: composeRoot ? outline(composeRoot) : 'compose area not found',
        incomingMessageOutline: (() => {
          const incoming = [...document.querySelectorAll('[is-outgoing="false"]')];
          // Prefer one that shows an avatar (end of a run) to reveal where names live.
          const pick = incoming.find((el) => q(el, SEL.messageAvatar)) || incoming[0];
          return pick ? outline(pick, 0, 9, [], true) : 'no incoming message found';
        })(),
        pendingAttachments: {
          previews: attachmentPreviews().map((el) => outline(el, 0, 2)),
          removeButtons: attachmentRemoveButtons().map((b) => b.getAttribute('aria-label') || b.className || '?'),
        },
        lottie: [...document.querySelectorAll('mws-lottie-animation')].slice(-2).map((n) => {
          const attrs = [];
          for (let el = n, depth = 0; el && depth < 4; el = el.parentElement, depth++) {
            for (const a of el.attributes) {
              if (a.name === 'class' || a.name === 'style') continue;
              attrs.push(`${el.localName}[${a.name}]=${a.value.slice(0, 90)}`);
            }
          }
          return attrs;
        }),
        skippedMessages: (() => {
          scrapeThread();
          return {
            count: lastSkipped.length,
            outlines: lastSkipped.slice(-2).map((el) => outline(el, 0, 8, [], false)),
          };
        })(),
        messageTimes: (() => {
          const thread = scrapeThread();
          const counts = {};
          for (const source of lastTimeSources) counts[source] = (counts[source] || 0) + 1;
          const keep = /^(sent|received|delivered|read|on|at|today|yesterday|am|pm|said|you|image|photo|\w+day|jan\w*|feb\w*|mar\w*|apr\w*|may|jun\w*|jul\w*|aug\w*|sep\w*|oct\w*|nov\w*|dec\w*)$/i;
          const shape = (label) => label.replace(/\p{L}+/gu, (w) => (keep.test(w) ? w : 'x'));
          const wrapper = document.querySelector(SEL.messageWrapper.join(','));
          return {
            sources: counts,
            sample: thread.messages.filter((m) => m.kind === 'message').slice(-4).map((m) => [m.day, m.time].filter(Boolean).join(' ') || 'none'),
            labelShapes: wrapper
              ? [wrapper, ...wrapper.querySelectorAll('[aria-label]')].map((n) => n.getAttribute('aria-label')).filter(Boolean).slice(0, 4).map(shape)
              : [],
          };
        })(),
        senderSources: (() => {
          scrapeThread();
          const counts = { selector: 0, avatar: 0, aria: 0 };
          for (const source of lastSenderSources) counts[source] += 1;
          return counts;
        })(),
        lottieAnimations: document.querySelectorAll('mws-lottie-animation').length,
        unread: (() => {
          const convs = scrapeConversations();
          const item = q(document, SEL.conversationItem);
          const values = {};
          for (const a of document.querySelectorAll('[data-e2e-is-unread]')) {
            const v = a.getAttribute('data-e2e-is-unread');
            values[v] = (values[v] || 0) + 1;
          }
          return {
            source: unreadSource,
            attributeValues: values,
            count: convs.filter((c) => c.unread).length,
            snippetWeights: qa(document, SEL.conversationItem)
              .slice(0, 12)
              .map((i) => weightOf(q(i, SEL.conversationSnippet))),
            firstItemOutline: item ? outline(item, 0, 7, [], true) : 'no conversation items',
          };
        })(),
        timestampsSample: scrapeConversations().slice(0, 6).map((c) => c.timestamp),
        reactionLabels: (() => {
          // Names masked (capitalized words → Xxxx) so the shape is visible without contacts.
          const node = q(document, SEL.reactions);
          return node ? reactionLabels(node).map((l) => l.replace(/\b\p{Lu}[\p{L}'’-]*/gu, (w) => 'X' + 'x'.repeat(Math.max(0, w.length - 1)))) : [];
        })(),
        reactionsOutline: (() => {
          const node = q(document, SEL.reactions);
          return node ? outline(node, 0, 8, [], true) : 'no reactions on screen';
        })(),
        reactionsFound: scrapeThread()
          .messages.filter((m) => m.reactions && m.reactions.length)
          .map((m) => m.reactions.map((r) => `${r.emoji}×${r.count}`).join(' ')),
        composeButtons: composeRoot
          ? [...composeRoot.querySelectorAll('button')].map(
              (b) => `${b.getAttribute('aria-label') || '?'}${isEnabled(b) ? '' : ' (disabled)'}`
            )
          : [],
        customElements: [...new Set([...document.querySelectorAll('*')].map((e) => e.tagName.toLowerCase()))]
          .filter((t) => t.includes('-'))
          .sort(),
      },
      null,
      2
    );
  }

  let pageErrors = 0;
  window.addEventListener('error', (e) => {
    if (pageErrors++ < 50) log('debug', `page error: ${e.message} @ ${e.filename}:${e.lineno}`);
  });
  window.addEventListener('unhandledrejection', (e) => {
    if (pageErrors++ < 50) log('debug', `page unhandled rejection: ${e.reason && (e.reason.message || e.reason)}`);
  });

  /** Wraps a command so failures are logged with which selectors matched. */
  const command = (name, keys, fn) => async (...args) => {
    log('debug', `${name} start (path=${location.pathname})`);
    try {
      return await fn(...args);
    } catch (e) {
      log('error', `${name} failed: ${e && e.message} | path=${location.pathname} | ${matchSummary(keys)}`);
      throw e;
    }
  };

  // ---------- Commands ----------
  function navigate(path) {
    history.pushState({}, '', path);
    window.dispatchEvent(new PopStateEvent('popstate', { state: {} }));
  }

  function findConversationLink(id) {
    for (const a of document.querySelectorAll('a[href*="/conversations/"]')) {
      if (idFromHref(a.getAttribute('href')) === id) return a;
    }
    return null;
  }

  /** Current text of the composer (a contenteditable div or a textarea). */
  const composerText = (el) => clean(el ? (el.isContentEditable ? el.innerText : el.value) : '');

  /**
   * Types into a contenteditable box. execCommand only works while the page has
   * keyboard focus, which Relay's hidden web view usually doesn't, so fall back to
   * writing the DOM and firing the input events a real keystroke would.
   */
  function setEditableText(el, value) {
    try {
      el.focus({ preventScroll: true });
      const selection = window.getSelection();
      const range = document.createRange();
      range.selectNodeContents(el);
      selection.removeAllRanges();
      selection.addRange(range);
      document.execCommand('insertText', false, value);
    } catch (_) {}
    if (composerText(el) === clean(value)) return 'execCommand';

    const init = { inputType: 'insertText', data: value, bubbles: true, cancelable: true };
    const notCanceled = el.dispatchEvent(new InputEvent('beforeinput', init));
    if (!notCanceled && composerText(el) === clean(value)) return 'beforeinput';
    el.textContent = '';
    value.split('\n').forEach((line, i) => {
      if (i) el.appendChild(document.createElement('br'));
      if (line) el.appendChild(document.createTextNode(line));
    });
    const range = document.createRange();
    range.selectNodeContents(el);
    range.collapse(false);
    const selection = window.getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
    el.dispatchEvent(new InputEvent('input', { inputType: 'insertText', data: value, bubbles: true }));
    el.dispatchEvent(new KeyboardEvent('keyup', { key: value.slice(-1), bubbles: true }));
    return 'dom';
  }

  function setNativeValue(el, value) {
    if (el.isContentEditable) return setEditableText(el, value);
    const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, value);
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
    return 'value';
  }

  const isEnabled = (b) =>
    !b.disabled && b.getAttribute('aria-disabled') !== 'true' && !b.classList.contains('mat-mdc-button-disabled');
  const isVisible = (el) => !!el && el.getClientRects().length > 0 && getComputedStyle(el).visibility !== 'hidden';
  /** Google renders two Send buttons (inline and floating); use the visible one. */
  const enabledSendButton = () => {
    const enabled = qa(document, SEL.sendButton).filter(isEnabled);
    return enabled.find(isVisible) || enabled[0] || null;
  };

  /** A full pointer/mouse sequence, for handlers that ignore a bare click(). */
  function pressButton(button) {
    const r = button.getBoundingClientRect();
    const base = {
      bubbles: true,
      cancelable: true,
      composed: true,
      clientX: r.left + r.width / 2,
      clientY: r.top + r.height / 2,
      button: 0,
    };
    const pointer = { ...base, pointerId: 1, pointerType: 'mouse', isPrimary: true };
    if (typeof PointerEvent === 'function') button.dispatchEvent(new PointerEvent('pointerdown', { ...pointer, buttons: 1 }));
    button.dispatchEvent(new MouseEvent('mousedown', { ...base, buttons: 1 }));
    if (typeof PointerEvent === 'function') button.dispatchEvent(new PointerEvent('pointerup', pointer));
    button.dispatchEvent(new MouseEvent('mouseup', base));
    button.dispatchEvent(new MouseEvent('click', { ...base, detail: 1 }));
  }

  // ---------- Reacting ----------
  const plainEmoji = (e) => (e || '').replace(/[\ufe0e\ufe0f]/g, '');
  const hoverOver = (el) => {
    for (const type of ['pointerover', 'pointerenter', 'mouseover', 'mouseenter', 'mousemove']) {
      el.dispatchEvent(new MouseEvent(type, { bubbles: type !== 'pointerenter' && type !== 'mouseenter', composed: true }));
    }
  };
  const ownLabel = (n) =>
    [n.getAttribute('aria-label'), n.getAttribute('title'), n.getAttribute('data-emoji'), n.textContent, ...[...n.querySelectorAll('img')].map((i) => i.getAttribute('aria-label') || i.getAttribute('alt'))]
      .filter(Boolean)
      .join(' ');

  const REACT_KEYWORDS = {
    '👍': /thumb|like|1f44d/i,
    '👎': /thumb.*down|dislike|1f44e/i,
    '❤': /heart(?!.*eyes)|love|2764/i,
    '😍': /heart.?eyes|1f60d/i,
    '😂': /joy|laugh|tears|1f602/i,
    '😮': /surpris|open.?mouth|wow|1f62e/i,
    '😢': /cry|sad|tear|1f622/i,
    '😡': /angry|rage|pout|mad|1f621|1f620/i,
  };

  /** Every reaction menu that is open anywhere (to close stale ones before starting). */
  function allReactionMenus() {
    const selectors = [...document.querySelectorAll('mw-message-reactions-selector')];
    const panels = [...document.querySelectorAll('.cdk-overlay-pane, .mat-mdc-menu-panel')].filter(
      (n) =>
        !n.closest('mws-message-wrapper, mws-conversations-list, mws-messages-list, mws-message-compose') &&
        !n.querySelector('mws-conversation-list-item, mws-message-wrapper') &&
        !!n.querySelector('button, [role="button"], [role="menuitem"], [role="option"]')
    );
    const roots = [...new Set([...selectors, ...panels])];
    return roots.filter((r) => !roots.some((o) => o !== r && o.contains(r)));
  }

  /**
   * The reaction menu for message `messageId`, and only it: the popup inside that
   * message, or else the single loose menu (never one inside another message, and
   * never a guess between several).
   */
  function reactionMenuRoots(messageId = reactCurrent) {
    const wrapperSelector = SEL.messageWrapper.join(',');
    const wrapper = messageId && document.querySelector(reactSel(messageId));
    if (!wrapper) return [];
    const own = [...wrapper.querySelectorAll('mw-message-reactions-selector')];
    if (own.length) return own;
    const loose = allReactionMenus().filter((r) => !r.closest(wrapperSelector));
    return loose.length === 1 ? loose : [];
  }

  /** Closes reaction (or other) menus left open, so a stale one can't be used. */
  async function closeStaleMenus() {
    if (!allReactionMenus().length && !openMenuPanels().length) return true;
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', code: 'Escape', keyCode: 27, bubbles: true }));
    (document.activeElement || document.body).dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', code: 'Escape', keyCode: 27, bubbles: true }));
    const backdrop = document.querySelector('.cdk-overlay-backdrop');
    if (backdrop) backdrop.click();
    return !!(await waitFor(() => !allReactionMenus().length && !openMenuPanels().length, 800));
  }

  /** Everything that could name an option: labels, picture sources, emoji data. */
  function optionText(n) {
    const bits = [ownLabel(n)];
    for (const el of [n, ...n.querySelectorAll('img, [data-emoji], [data-e2e-reaction-emoji], [class]')]) {
      for (const attr of ['src', 'data-emoji', 'data-e2e-reaction-emoji', 'alt', 'aria-label', 'class']) {
        const v = el.getAttribute && el.getAttribute(attr);
        if (v && !v.startsWith('data:')) bits.push(v);
      }
    }
    return clean(bits.join(' '));
  }

  function matchesEmoji(option, emoji) {
    const plain = plainEmoji(emoji);
    if (plainEmoji(option.label).includes(plain)) return true;
    const hex = [...plain].map((c) => c.codePointAt(0).toString(16)).join('[-_]');
    if (new RegExp(`(^|[^0-9a-f])${hex}([^0-9a-f]|$)`, 'i').test(option.hay)) return true;
    const key = REACT_KEYWORDS[plain];
    return !!key && key.test(option.hay);
  }

  /** Controls inside Google's open reaction menu, with their labels (emoji or words). */
  function reactionMenuOptions(messageId = reactCurrent) {
    const out = [];
    for (const root of reactionMenuRoots(messageId)) {
      for (const n of root.querySelectorAll('button, [role="button"], [role="menuitem"], [role="option"], img[aria-label], [data-emoji]')) {
        // Never count the button that opens the popup as one of its options.
        if (n.closest('[data-e2e-message-reactions-menu], mw-message-reactions-menu')) continue;
        const label = clean(ownLabel(n));
        const node = n.closest('button, [role="button"], [role="menuitem"], [role="option"]') || n;
        const hay = optionText(node);
        if (label || hay) out.push({ node, label: label || hay.slice(0, 30), hay });
      }
    }
    return out;
  }

  // The reaction flow is split into steps so the native side can insert real
  // mouse input (Google builds its react button only for a real hover).
  const reactSel = (id) => `[msg-id="${CSS.escape(id)}"]`;
  const reactBefore = new Map();
  const reactSnapshot = (wrapper) => JSON.stringify(reactionsOf(wrapper, SEL.messageWrapper.join(',')));
  const center = (el) => {
    const r = el.getBoundingClientRect();
    return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
  };

  /** Scrolls the message into view and returns where to hover. */
  async function reactPrepare(conversationId, messageId) {
    if (!conversationId || !(await openConversation(conversationId))) throw new Error('Could not open the conversation.');
    reactConversation = conversationId;
    reactCurrent = messageId;
    if (!(await closeStaleMenus())) throw new Error('Another menu is open in Google Messages. Close it with View ▸ Show Google Messages Web, then try again.');
    const wrapper = await waitFor(() => document.querySelector(reactSel(messageId)), 3000);
    if (!wrapper) throw new Error('That message is no longer on screen in Google Messages.');
    wrapper.scrollIntoView({ block: 'center' });
    // Wait for any scrolling to stop so the pointer lands where the message ends up.
    let last = '';
    for (let i = 0; i < 12; i++) {
      await sleep(80);
      const r = wrapper.getBoundingClientRect();
      const now = `${Math.round(r.top)}|${Math.round(r.left)}`;
      if (now === last) break;
      last = now;
    }
    reactBefore.set(messageId, reactSnapshot(wrapper));
    return center(reactTarget(wrapper));
  }

  const reactTarget = (wrapper) => wrapper.querySelector('mws-message-part-content, .msg-parts-container, .msg-row') || wrapper;

  function findReactOpener(wrapper) {
    const actions = wrapper.querySelector('mws-message-actions');
    const buttons = actions ? [...actions.querySelectorAll('button, [role="button"]')] : [];
    const attrs = (b) => `${ownLabel(b)} ${b.className} ${[...b.attributes].map((a) => `${a.name}=${a.value}`).join(' ')}`;
    return { actions, buttons, opener: buttons.find((b) => /react|emoji|smil/i.test(attrs(b))) || null };
  }

  /** Finds Google's react button (after a hover) and tries a scripted click on it. */
  async function reactOpen(messageId) {
    assertShowing(reactConversation, 'reacting');
    reactCurrent = messageId;
    const wrapper = document.querySelector(reactSel(messageId));
    if (!wrapper) throw new Error('That message is no longer on screen in Google Messages.');
    const tryFind = () => {
      const f = findReactOpener(wrapper);
      return f.opener ? f : null;
    };
    // 1. The real mouse hover the native side just did.
    let found = await waitFor(tryFind, 900);
    // 2. Keyboard focus builds the same actions for keyboard users; then scripted hover.
    if (!found) {
      const focusEl = wrapper.querySelector('[data-e2e-message-focus-element], .msg-focus-element');
      if (focusEl) {
        focusEl.focus({ preventScroll: true });
        focusEl.dispatchEvent(new FocusEvent('focusin', { bubbles: true, composed: true }));
      }
      hoverOver(wrapper);
      for (const child of wrapper.querySelectorAll('.msg-row, .msg-part-with-menu, mws-message-part-router')) hoverOver(child);
      found = await waitFor(tryFind, 900);
    }
    if (!found) {
      const f = findReactOpener(wrapper);
      const dump = f.buttons.map((b) => `${b.localName}[${[...b.attributes].map((a) => `${a.name}=${a.value.slice(0, 40)}`).join(',')}]`).join(' ; ');
      const target = reactTarget(wrapper);
      const c = center(target);
      const under = document.elementFromPoint(c.x, c.y);
      log(
        'error',
        `react: no reaction button. actions=${f.actions ? 'present' : 'absent'} buttons=${f.buttons.length}: ${dump} | ` +
          `hover: wrapper=${wrapper.matches(':hover')} target=${target.matches(':hover')} | ` +
          `pointer at (${Math.round(c.x)},${Math.round(c.y)}) is over ${under ? under.localName : 'nothing'} ` +
          `(inside message: ${!!under && wrapper.contains(under)}) | viewport ${innerWidth}x${innerHeight} | ` +
          `focus on ${document.activeElement ? document.activeElement.localName : 'none'} | ` +
          (f.actions ? outline(f.actions, 0, 5).join(' / ') : '')
      );
      return { found: false, opener: null, point: c };
    }
    log('info', `react: pressing ${describeNode(found.opener)}; its buttons: ${found.buttons.map((b) => b.getAttribute('aria-label') || b.localName).join(' | ')}`);
    pressButton(found.opener);
    const menuOpen = !!(await waitFor(() => reactionMenuOptions(messageId).length > 0, 1000));
    return { found: true, opener: clickPoint(found.opener), menuOpen };
  }

  let reactCurrent = null;
  let reactConversation = null;
  const describeNode = (n) =>
    n ? `${n.localName}[${[...n.attributes].filter((a) => a.name !== 'style').map((a) => `${a.name}=${a.value.slice(0, 50)}`).join(',')}]` : 'none';

  async function reactMenuReady() {
    const ready = !!(await waitFor(() => reactionMenuOptions().length > 0, 2000));
    if (!ready) {
      const wrapper = reactCurrent && document.querySelector(reactSel(reactCurrent));
      const overlay = document.querySelector('.cdk-overlay-container');
      log(
        'error',
        `react: the menu did not open. selector elements: ${document.querySelectorAll('mw-message-reactions-selector').length} ` +
          `${[...document.querySelectorAll('mw-message-reactions-selector')].map((n) => outline(n, 0, 6).join(' / ').slice(0, 900)).join(' || ')}; ` +
          `overlay: ${overlay ? outline(overlay, 0, 5).join(' / ').slice(0, 800) : 'none'}; ` +
          `actions now: ${wrapper && wrapper.querySelector('mws-message-actions') ? outline(wrapper.querySelector('mws-message-actions'), 0, 6).join(' / ').slice(0, 1500) : 'gone'}`
      );
    }
    return ready;
  }

  /** Picks the emoji in Google's menu: scripted first, else returns where to click. */
  async function reactPick(messageId, emoji, scripted = true) {
    assertShowing(reactConversation, 'reacting');
    if (messageId !== reactCurrent) throw new Error('The reaction menu belongs to a different message, so nothing was done.');
    const find = () => reactionMenuOptions(messageId).find((o) => matchesEmoji(o, emoji));
    let option = find();
    if (!option) {
      // Not in the quick row: try the menu's "more" control, if it has one.
      const more = reactionMenuOptions(messageId).find((o) => /\b(more|add|plus|expand|all emoji)\b|^\+$/i.test(o.label));
      if (more) {
        pressButton(more.node);
        option = await waitFor(find, 2000);
      }
    }
    if (!option) {
      const offered = [...new Set(reactionMenuOptions().map((o) => o.label.slice(0, 20)))].slice(0, 12);
      const overlay = document.querySelector('.cdk-overlay-container');
      log(
        'error',
        `react: ${emoji} not offered. menu options (${offered.length}): ${offered.join(' | ') || 'none'}; ` +
          `menus: ${reactionMenuRoots().map((r) => outline(r, 0, 4).join(' / ')).join(' || ').slice(0, 1200)}; ` +
          `overlay: ${overlay ? outline(overlay, 0, 5).join(' / ').slice(0, 1200) : 'none'}`
      );
      const supported = [...new Set(reactionMenuOptions(messageId).flatMap((o) => `${o.label} ${o.hay}`.match(PICTOGRAPH) || []))];
      document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', code: 'Escape', keyCode: 27, bubbles: true }));
      throw new Error(
        supported.length
          ? `Google Messages for web only supports these reactions: ${supported.join(' ')}`
          : offered.length
            ? `Google Messages doesn’t offer ${emoji}.`
            : 'Google’s reaction menu didn’t open.'
      );
    }
    if (scripted) {
      pressButton(option.node);
      if (await reactApplied(messageId, 1500)) return { done: true };
    }
    const point = clickPoint(option.node);
    if (!point) throw new Error('Google’s reaction menu moved before Relay could click it. Try again.');
    return { done: false, option: point };
  }

  /** Did the message's reactions change since reactPrepare? */
  async function reactApplied(messageId, timeout = 3000) {
    const before = reactBefore.get(messageId);
    // Re-find the message each time: the page may replace its element when it updates.
    const changed = await waitFor(() => {
      const now = document.querySelector(reactSel(messageId));
      return now && reactSnapshot(now) !== before;
    }, timeout);
    if (changed) schedule();
    log('info', `react: ${changed ? 'applied' : 'no change yet'}`);
    return !!changed;
  }

  /** All steps with scripted input only (used when no real input is available). */
  async function reactToMessage(conversationId, messageId, emoji) {
    await reactPrepare(conversationId, messageId);
    const opened = await reactOpen(messageId);
    if (!opened.found) throw new Error('Google Messages offers no reaction button for this message.');
    if (!opened.menuOpen && !(await reactMenuReady())) throw new Error('Google’s reaction menu didn’t open.');
    const picked = await reactPick(messageId, emoji, true);
    if (!picked.done && !(await reactApplied(messageId))) throw new Error('Clicked the reaction, but Google Messages did not apply it.');
    return true;
  }

  function placeCaretAtEnd(el) {
    try {
      el.focus({ preventScroll: true });
      const range = document.createRange();
      range.selectNodeContents(el);
      range.collapse(false);
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
    } catch (_) {}
  }

  /** The composer's full text, with picture-emoji turned back into characters. */
  const composerFullText = (el) => {
    if (!el) return '';
    if (!el.isContentEditable) return el.value || '';
    const emoji = [...el.querySelectorAll(EMOJI_IMG)].filter((i) => emojiLabel(i));
    if (!emoji.length) return el.innerText || '';
    const copy = el.cloneNode(true);
    for (const img of copy.querySelectorAll(EMOJI_IMG)) img.replaceWith(copy.ownerDocument.createTextNode(emojiLabel(img)));
    return copy.textContent || '';
  };
  // Exact except for spacing: capitals, punctuation and line breaks must all match.
  const bodyKey = (t) =>
    (t || '')
      .replace(/[\u200b-\u200f\u202a-\u202e]/g, '')
      .replace(/\r\n?/g, '\n')
      .split('\n')
      .map((l) => l.replace(/[ \t\u00a0]+/g, ' ').trim())
      .join('\n')
      .replace(/\n{2,}/g, '\n')
      .trim();
  const sameBody = (a, b) => bodyKey(a) === bodyKey(b);
  const sameText = (a, b) => normName(a) === normName(b); // names and numbers only

  /**
   * Is the composer exactly what Relay means to send, to the right conversation?
   * Returns null when it is, else a short reason (no message content, for the log).
   */
  function composerProblem(id, body, expectedAttachments) {
    if (!showing(id)) return 'conversation';
    const box = q(document, SEL.composeInput);
    if (!box) return 'no message box';
    if (!sameBody(composerFullText(box), body || '')) return 'text';
    if (typeof expectedAttachments === 'number' && attachmentCount() !== expectedAttachments) return 'attachments';
    return null;
  }

  /** A point to click with real input, only if `el` is visible and on top there. */
  function clickPoint(el) {
    if (!el || !isVisible(el)) return null;
    const r = el.getBoundingClientRect();
    if (r.width < 2 || r.height < 2) return null;
    const c = { x: r.left + r.width / 2, y: r.top + r.height / 2 };
    if (c.x < 0 || c.y < 0 || c.x > innerWidth || c.y > innerHeight) return null;
    const hit = document.elementFromPoint(c.x, c.y);
    return hit && (hit === el || el.contains(hit)) ? c : null;
  }

  /**
   * For Relay's real (OS-level) input fallback: checks the conversation and the
   * composer are still exactly as Relay left them, focuses the box and locates Send.
   */
  function sendTarget(id, body, expectedAttachments) {
    const problem = composerProblem(id, body, expectedAttachments);
    if (problem) {
      log('error', `sendTarget: refusing real input (${problem} changed)`);
      return { ok: false, problem };
    }
    const box = q(document, SEL.composeInput);
    placeCaretAtEnd(box);
    const button = enabledSendButton();
    return {
      ok: true,
      button: button ? clickPoint(button) : null,
      viewport: { width: window.innerWidth, height: window.innerHeight },
      composerFocused: document.activeElement === box,
    };
  }

  function sendState() {
    return {
      conversationId: currentConversationId(),
      composerChars: composerText(q(document, SEL.composeInput)).length,
      attachments: attachmentCount(),
      // Previews can be missed; an empty box with Send enabled still means something is attached.
      filesPresent: attachmentCount() > 0 || (!composerText(q(document, SEL.composeInput)) && !!enabledSendButton() && isVisible(enabledSendButton())),
      outgoing: outgoingCount(),
      tail: tailKey(),
      tailOutgoing: tailInfo().outgoing,
    };
  }
  const outgoingCount = () => document.querySelectorAll('[is-outgoing="true"]').length;
  /**
   * The newest message on screen: its id, and whether it is yours. A send shows up as a
   * new outgoing message at the very end. (A count would also rise when older messages
   * load at the top, and call an unsent message sent.)
   */
  function tailInfo() {
    const all = qa(document, SEL.messageWrapper);
    const last = all[all.length - 1];
    if (!last) return { key: '', outgoing: false };
    const id = last.getAttribute('msg-id') || last.getAttribute('data-e2e-message-id') || '';
    return { key: id || `t:${qa(last, SEL.messageText).map(textOf).join(' ').slice(0, 60)}`, outgoing: isOutgoing(last) };
  }
  const tailKey = () => tailInfo().key;
  const newOutgoingSince = (before) => {
    const t = tailInfo();
    return t.outgoing && t.key !== before;
  };
  /** True while a send is running: older messages are not loaded meanwhile. */
  let sendingUntil = 0;

  function pressEnter(el) {
    for (const type of ['keydown', 'keypress', 'keyup']) {
      el.dispatchEvent(new KeyboardEvent(type, { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true }));
    }
  }

  // ---------- Making sure an action reaches the right conversation ----------
  // Google changes the URL before it swaps the thread on screen, so the URL alone
  // doesn't prove the composer belongs to that conversation: the header must agree.
  const normName = (s) => plainEmoji(clean(s)).replace(/\s+/g, ' ').trim().toLowerCase();
  const digitsOf = (s) => (s || '').replace(/\D/g, '');
  /** Same phone number: identical digits, or one is the other with a country code (1–3 digits) in front. */
  function samePhoneNumber(a, b) {
    const x = digitsOf(a);
    const y = digitsOf(b);
    if (!x || !y) return false;
    if (x === y) return true;
    const [short, long] = x.length < y.length ? [x, y] : [y, x];
    return short.length >= 10 && long.length - short.length <= 3 && long.endsWith(short);
  }
  const listNameOf = (id) => {
    const item = conversationItemOf(id);
    return item ? textOf(q(item, SEL.conversationName)) : '';
  };
  const headerName = () => {
    const header = q(document, SEL.threadHeader);
    return header ? textOf(q(header, SEL.threadTitle)) : '';
  };
  /** The header that was on screen before we switched away from another conversation. */
  let staleHeader = null;
  /** The header each conversation showed once Relay saw it open. */
  const confirmedHeader = new Map();

  /** Is Google showing conversation `id` (URL and header both agree)? */
  function showing(id) {
    if (!id || currentConversationId() !== id) return false;
    const have = normName(headerName());
    if (!have) return true; // no header to compare: the URL decides
    if (staleHeader !== null && have === staleHeader && normName(listNameOf(id)) !== have) return false; // still the previous thread
    if (confirmedHeader.get(id) === have) return true;
    const want = normName(listNameOf(id));
    if (!want) return true;
    // Long names (groups) may be shortened differently in the list and the header.
    if (want === have || want.startsWith(have) || have.startsWith(want) || samePhoneNumber(want, have)) return true;
    // The names don't line up: accept only a thread that visibly changed since the previous one.
    return staleHeader !== null && have !== staleHeader;
  }

  /** Throws unless Google is showing conversation `id`. Called right before anything is pressed. */
  function assertShowing(id, what) {
    if (showing(id)) return;
    log('error', `${what}: stopped, Google is not showing the expected conversation (url=${currentConversationId() === id ? 'ok' : 'different'})`);
    throw new Error(`Stopped before ${what}: Google Messages isn’t showing that conversation any more, so nothing was done.`);
  }

  async function openConversation(id) {
    if (!id) return false;
    if (currentConversationId() !== id) {
      staleHeader = currentConversationId() ? normName(headerName()) || null : null;
      const link = findConversationLink(id);
      if (link) link.click();
      else navigate(`/web/conversations/${encodeURIComponent(id)}`);
    }
    const ok = await waitFor(() => showing(id) && q(document, SEL.composeInput), 8000);
    if (ok) {
      const header = normName(headerName());
      if (header) confirmedHeader.set(id, header);
      staleHeader = null;
      await sleep(60); // let the composer settle on the new thread
    }
    schedule();
    return !!(ok && showing(id));
  }

  /**
   * Sends exactly `body` (plus exactly the attachments Relay put there) to
   * conversation `id`, and nothing else:
   * - the conversation must be the one on screen (URL and header) before anything is pressed;
   * - text left in Google's box is replaced, never sent along;
   * - options.expectedAttachments: how many attachments Relay put in the box. If Google's
   *   box holds a different number, nothing is sent ({ refused: 'attachments' }).
   * options.trustedFallback: instead of failing when Google ignores the scripted
   * press, return { needsTrustedInput: true } so Relay can click Send / press Return
   * with real macOS input events.
   */
  async function sendMessage(id, body, options = {}) {
    sendingUntil = Date.now() + 15000;
    try {
      const result = await sendMessageNow(id, body, options);
      if (!result || !result.needsTrustedInput) sendingUntil = 0;
      return result;
    } catch (e) {
      sendingUntil = 0;
      throw e;
    }
  }
  const endSend = () => { sendingUntil = 0; return true; };

  async function sendMessageNow(id, body, options = {}) {
    if (!id) throw new Error('No conversation to send to.');
    body = body || '';
    if (!(await openConversation(id))) {
      throw new Error(
        currentConversationId() === id
          ? 'The conversation opened, but Relay couldn’t confirm its message box (Google may have changed its page). Nothing was sent.'
          : 'Could not open the conversation in Google Messages. Nothing was sent.'
      );
    }
    const input = await waitFor(() => q(document, SEL.composeInput), 5000);
    if (!input) throw new Error('The message box was not found (Google may have changed its page).');
    const visibleEnabled = () => qa(document, SEL.sendButton).find((b) => isEnabled(b) && isVisible(b)) || null;

    // 1. Empty Google's box: whatever someone left there must not go out with this message.
    if (composerFullText(input)) {
      setNativeValue(input, '');
      await waitFor(() => !composerFullText(input), 1000);
      if (composerFullText(input)) throw new Error('Google’s message box has other text in it that Relay couldn’t clear, so nothing was sent.');
    }

    // 2. With the box empty, Send is enabled only if something is attached.
    await waitFor(() => !visibleEnabled(), 400);
    const found = attachmentCount();
    const sendReady = !!visibleEnabled();
    const expected = typeof options.expectedAttachments === 'number' ? options.expectedAttachments : null;
    if (expected !== null) {
      const mismatch =
        expected === 0 ? found > 0 || sendReady : found > 0 ? found !== expected : !sendReady;
      if (mismatch) {
        log('error', `sendMessage: refused, Relay expected ${expected} attachment(s); Google's box shows ${found} (send enabled: ${sendReady})`);
        return { sent: false, refused: 'attachments', expected, found: found || (sendReady ? -1 : 0) };
      }
      if (expected > 0 && found === 0) log('info', 'sendMessage: attachment previews not recognised; going by the Send button');
    }

    // 3. Type the message and check the box holds exactly it.
    if (body) {
      const method = setNativeValue(input, body);
      await waitFor(() => sameBody(composerFullText(input), body), 1000);
      log('debug', `sendMessage: typed via ${method}, composer has ${composerText(input).length} chars`);
      if (!composerFullText(input)) throw new Error('Could not type into the Google Messages message box.');
      if (!sameBody(composerFullText(input), body)) {
        throw new Error('Google’s message box didn’t end up holding exactly your message, so nothing was sent.');
      }
    }
    const hadText = !!body;
    const attachmentsBefore = attachmentCount();
    const tailBefore = tailKey();
    if (!hadText && !attachmentsBefore && !sendReady) {
      throw new Error('Nothing to send: Google Messages has no text or attachment in the message box.');
    }

    // 4. Last check, then press Send.
    const button = (await waitFor(visibleEnabled, 3000)) || null;
    assertShowing(id, 'sending');
    if (body && !sameBody(composerFullText(input), body)) throw new Error('Google’s message box changed before Send, so nothing was sent.');
    if (button) {
      log('debug', 'sendMessage: pressing Send');
      pressButton(button);
    } else {
      log('info', 'sendMessage: Send button stayed disabled, pressing Enter instead');
      pressEnter(input);
    }

    // Success = the composer emptied after holding text, or a new outgoing bubble appeared.
    const sent = await waitFor(
      () =>
        currentConversationId() === id &&
        ((hadText && !composerText(input)) ||
          (attachmentsBefore > 0 && attachmentCount() === 0) ||
          newOutgoingSince(tailBefore)),
      options.trustedFallback ? 2000 : 5000
    );
    if (!sent && options.trustedFallback) {
      log('info', 'sendMessage: Google ignored the scripted press; asking Relay for real input');
      return { sent: false, needsTrustedInput: true, tailBefore, hadText, attachmentsBefore };
    }
    if (!sent) {
      throw new Error(
        button
          ? 'Clicked Send, but Google Messages did not send the message.'
          : 'Google Messages kept the Send button disabled, so the message was not sent.'
      );
    }
    log('info', `sendMessage: sent (${button ? 'button' : 'enter'})`);
    schedule();
    return { sent: true, method: button ? 'button' : 'enter' };
  }

  const decodeBase64 = (b64) => {
    const bin = atob(b64);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    return bytes;
  };

  /** Files sent in pieces by the native side (stageChunk), keyed by staging id. */
  const staged = new Map();
  function stageChunk(stagedId, chunk) {
    if (!staged.has(stagedId)) staged.set(stagedId, []);
    staged.get(stagedId).push(decodeBase64(chunk));
    return true;
  }
  function discardStaged(ids) {
    for (const id of ids || []) staged.delete(id);
    return true;
  }

  function makeDataTransfer(files) {
    const dt = new DataTransfer();
    for (const f of files) {
      const parts = f.stagedId ? staged.get(f.stagedId) || [] : [decodeBase64(f.base64)];
      dt.items.add(new File(parts, f.name, { type: f.type || 'application/octet-stream' }));
    }
    return dt;
  }

  const ATTACHMENT_PREVIEW =
    'img[src^="blob:"], img[src^="data:"], video, mws-image, [data-e2e-attachment], [class*="attachment"], [class*="media-preview"]';

  /** Attachment previews pending in Google's composer (outside the picker menus). */
  function attachmentPreviews() {
    const root = q(document, SEL.composeRoot);
    if (!root) return [];
    const previews = [...root.querySelectorAll(ATTACHMENT_PREVIEW)].filter((el) => {
      if (el.closest('mws-message-compose-picker-buttons, mws-picker-wrapper, mat-menu')) return false;
      // An empty, collapsed container is not an attachment.
      const r = el.getBoundingClientRect();
      return (r.width > 0 && r.height > 0) || !!el.querySelector('img, video');
    });
    // Keep only outermost matches so one preview with nested matches counts once.
    return previews.filter((el) => !previews.some((other) => other !== el && other.contains(el)));
  }
  const attachmentCount = () => attachmentPreviews().length;

  /** Something in the composer that looks like an attachment preview. */
  function attachmentSignature() {
    const root = q(document, SEL.composeRoot);
    if (!root) return '';
    const box = q(document, SEL.composeInput);
    const sendReady = !!enabledSendButton() && !composerText(box);
    return `${attachmentCount()}|${sendReady ? 1 : 0}`;
  }

  /** Remove buttons in Google's composer, one per pending attachment. */
  function attachmentRemoveButtons() {
    const root = q(document, SEL.composeRoot);
    if (!root) return [];
    return [...root.querySelectorAll('button, [role="button"]')].filter((b) => {
      if (b.closest('mws-message-compose-picker-buttons, mws-message-send-button, mws-picker-wrapper, mat-menu')) return false;
      const label = `${b.getAttribute('aria-label') || ''} ${b.getAttribute('data-e2e-remove-attachment') !== null ? 'remove' : ''} ${b.className}`;
      return /remove|delete|cancel|clear|close/i.test(label);
    });
  }

  /**
   * Removes every pending attachment from Google's box in conversation `id`.
   * (Relay removes one file by removing all and attaching the rest again: Google's
   * previews can't be matched to Relay's list reliably, so never by position.)
   */
  async function removeAttachments(id) {
    if (!(await openConversation(id))) return false;
    assertShowing(id, 'removing attachments');
    let buttons = attachmentRemoveButtons();
    if (!buttons.length) {
      log('info', `removeAttachments: no remove button found (${attachmentCount()} previews)`);
      return attachmentCount() === 0;
    }
    // Press one at a time from the end: Google re-renders the list after each.
    for (let round = 0; round < 20 && buttons.length; round++) {
      assertShowing(id, 'removing attachments');
      pressButton(buttons[buttons.length - 1]);
      const before = buttons.length;
      await waitFor(() => attachmentRemoveButtons().length < before, 1000);
      buttons = attachmentRemoveButtons();
    }
    const removed = !!(await waitFor(() => attachmentCount() === 0 && !attachmentRemoveButtons().length, 1500));
    log('info', `removeAttachments: ${removed ? 'all removed' : 'some previews are still there'}`);
    return removed;
  }

  /**
   * Google creates its <input type=file> only when the attach button is clicked and
   * then calls input.click(). Capture that input instead of opening a file dialog.
   */
  function captureFileInput(trigger, timeout = 1500) {
    // The interception itself runs in the page's own world (page-shim.js); we ask
    // for it with a DOM event and look for the input it marks.
    return new Promise((resolve) => {
      let done = false;
      let poll = null;
      const finish = (el) => {
        if (done) return;
        done = true;
        clearInterval(poll);
        document.dispatchEvent(new CustomEvent('relay-capture-stop'));
        resolve(el || null);
      };
      for (const stale of document.querySelectorAll('input[data-relay-orphan]')) stale.remove();
      for (const stale of document.querySelectorAll('input[data-relay-captured]')) stale.removeAttribute('data-relay-captured');
      document.dispatchEvent(new CustomEvent('relay-capture-start'));
      try {
        trigger();
      } catch (_) {}
      poll = setInterval(() => {
        const el = document.querySelector('input[data-relay-captured]');
        if (el) {
          el.removeAttribute('data-relay-captured');
          finish(el);
        }
      }, 30);
      setTimeout(() => finish(q(document, SEL.fileInput)), timeout);
    });
  }

  const ATTACH_LABEL = /attach|file|media|photo|image|gallery|upload|picture/i;

  async function attachFiles(id, files) {
    try {
      return await attachFilesNow(id, files);
    } finally {
      discardStaged((files || []).map((f) => f.stagedId).filter(Boolean));
    }
  }

  async function attachFilesNow(id, files) {
    if (!id || !(await openConversation(id))) throw new Error('Could not open the conversation.');
    assertShowing(id, 'attaching');
    const box = await waitFor(() => q(document, SEL.composeInput), 4000);
    if (!box) throw new Error('The message box was not found (Google may have changed its page).');
    const before = attachmentSignature();
    const attached = (how) => {
      log('info', `attachFiles: via ${how} (previews: ${attachmentCount()}, remove buttons: ${attachmentRemoveButtons().length}, send enabled: ${!!enabledSendButton()})`);
      return true;
    };
    const changed = () => waitFor(() => attachmentSignature() !== before, 2000);
    // A big file can take a while to show up. Once files have been handed to the page, give
    // them time to appear before trying another way, or the same files would be added twice.
    let fed = false;
    let firstFed = 0;
    let lastFed = 0;
    // Wait for a slow file only until 5 s after the last attempt (and 10 s after the first):
    // this holds the lock every other action needs, so it must stay short.
    const arrivedLate = async () => {
      if (!fed) return false;
      const until = Math.min(lastFed + 5000, firstFed + 10000);
      const wait = until - Date.now();
      return wait > 0 ? !!(await waitFor(() => attachmentSignature() !== before, wait)) : attachmentSignature() !== before;
    };
    const markFed = () => {
      fed = true;
      lastFed = Date.now();
      if (!firstFed) firstFed = lastFed;
    };
    const feedInput = (input) => {
      input.files = makeDataTransfer(files).files;
      input.dispatchEvent(new Event('input', { bubbles: true }));
      input.dispatchEvent(new Event('change', { bubbles: true }));
    };

    // 1. A file input that already exists.
    const existing = q(document, SEL.fileInput);
    if (existing) {
      feedInput(existing);
      markFed();
      if (await changed()) return attached('existing file input');
    }

    // 2. Paste into the message box (Google Messages accepts pasted images).
    if (await arrivedLate()) return attached('existing file input (slowly)');
    try {
      markFed();
      box.dispatchEvent(
        new ClipboardEvent('paste', { clipboardData: makeDataTransfer(files), bubbles: true, cancelable: true })
      );
      if (await changed()) return attached('paste');
    } catch (e) {
      log('debug', `attachFiles: paste unavailable (${e.message})`);
    }

    // 3. Drop onto the composer.
    if (await arrivedLate()) return attached('paste (slowly)');
    try {
      markFed();
      const target = q(document, SEL.composeRoot) || box;
      const dt = makeDataTransfer(files);
      for (const type of ['dragenter', 'dragover', 'drop']) {
        target.dispatchEvent(new DragEvent(type, { dataTransfer: dt, bubbles: true, cancelable: true }));
      }
      if (await changed()) return attached('drop');
    } catch (e) {
      log('debug', `attachFiles: drop unavailable (${e.message})`);
    }

    // 4. Click the attach button and capture the file input it creates.
    if (await arrivedLate()) return attached('drop (slowly)');
    const buttons = qa(document, SEL.pickerButton);
    const labels = buttons.map((b) => b.getAttribute('aria-label') || '?');
    const attachButton = buttons.find((b) => ATTACH_LABEL.test(b.getAttribute('aria-label') || ''));
    if (attachButton) {
      const input = await captureFileInput(() => attachButton.click());
      if (input) {
        feedInput(input);
        markFed();
        if (await changed()) return attached('attach button');
      }
    }
    if (await arrivedLate()) return attached('a slow earlier attempt');
    throw new Error(
      `Could not attach the file. Try View ▸ Show Google Messages Web. (compose buttons: ${labels.join(', ') || 'none'})`
    );
  }

  /** Google's suggestions on the new-conversation screen, outermost elements only. */
  function contactSuggestions() {
    // Every kind of row ("Send to <number>" and contact rows), not just the first kind found.
    const all = [...new Set(SEL.contactSuggestion.flatMap((sel) => [...document.querySelectorAll(sel)]))].filter(isVisible);
    return all.filter((el) => !all.some((other) => other !== el && other.contains(el)));
  }
  const suggestionLines = (el) =>
    (el.innerText || el.textContent || '').split('\n').map((l) => normName(l)).filter(Boolean);
  /** Does this suggestion stand for `recipient` (same number, or exactly that name)? */
  function suggestionMatches(el, recipient) {
    const lines = suggestionLines(el);
    if (/^[\d\s()+\-.]+$/.test(recipient.trim())) {
      // A number: some line of the suggestion must be that number ("Send to 555…", or a contact's number).
      return lines.some((l) => samePhoneNumber(l, recipient));
    }
    const want = normName(recipient);
    return lines.some((l) => l === want);
  }

  /**
   * Opens (or creates) the conversation with `recipient`, a phone number or a
   * contact's exact name. Only a suggestion that unmistakably matches is chosen:
   * if none does, or several different ones do, nothing is created.
   */
  async function startConversation(recipient) {
    recipient = (recipient || '').trim();
    if (!recipient) throw new Error('No recipient.');
    const start = q(document, SEL.startChat);
    if (start) start.click();
    else navigate('/web/conversations/new');
    const input = await waitFor(() => !currentConversationId() && q(document, SEL.contactInput), 6000);
    if (!input) throw new Error('Could not open the new conversation screen.');
    input.focus();
    setNativeValue(input, recipient);
    await sleep(700); // let Google's contact search settle

    const pick = () => {
      if (!sameText(input.value, recipient)) return null;
      const matching = contactSuggestions().filter((el) => suggestionMatches(el, recipient));
      return matching.length ? matching : null;
    };
    const matching = (await waitFor(pick, 4000)) || [];
    // Several rows for one number (a "Send to" row and the contact's row) are fine; several names aren't.
    const isNumber = /^[\d\s()+\-.]+$/.test(recipient);
    if (!matching.length) {
      const offered = contactSuggestions().map((el) => suggestionLines(el)[0]).filter(Boolean).slice(0, 5);
      log('info', `startConversation: no suggestion matched (${offered.length} offered)`);
      throw new Error(
        isNumber
          ? `Google Messages didn’t offer “${recipient}” as a recipient, so no conversation was started.`
          : `No contact is named exactly “${recipient}”. Type their full name as it appears in Contacts, or their phone number.`
      );
    }
    if (!isNumber && matching.length > 1) {
      throw new Error(`More than one contact is named “${recipient}”. Type the phone number instead, so the message reaches the right person.`);
    }
    const choice = matching[0];
    const target = choice.matches('button, [role="button"], a') ? choice : choice.querySelector('button, [role="button"], a') || choice;
    // Read the names on the matching rows now: they go away when Google opens the conversation.
    const known = matching.flatMap(suggestionLines);
    // When Google offered only a bare "Send to <number>" row, we clicked a row that carries
    // exactly this number, so a contact name in the header is Google's own name for it. (If
    // Google also listed contacts, the header must be one of those names.)
    const clickedNumberRow =
      isNumber &&
      suggestionMatches(choice, recipient) &&
      matching.every((el) => suggestionLines(el).every((l) => /^(send to\s+)?[\d\s()+\-.]+$/.test(l)));
    target.click();

    const id = await waitFor(currentConversationId, 10000);
    if (!id) throw new Error(`Could not start a conversation with “${recipient}”.`);
    // The conversation Google opened must be the one asked for. With no header to read,
    // fall back to the name in the conversation list; with neither, don't go on.
    await waitFor(() => normName(headerName()) || normName(listNameOf(id)), 4000);
    const header = normName(headerName()) || normName(listNameOf(id));
    if (!header) {
      throw new Error(`Relay couldn’t confirm who Google Messages opened for “${recipient}”, so nothing was sent.`);
    }
    // For a number the header is that number, or a name Google showed on a matching suggestion.
    const headerIsNumber = /^[\d\s()+\-.]+$/.test(header);
    const confirmed = isNumber
      ? headerIsNumber
        ? samePhoneNumber(header, recipient)
        : known.includes(header) || clickedNumberRow
      : header === normName(recipient);
    if (!confirmed) {
      log('error', 'startConversation: the conversation Google opened does not match the recipient');
      throw new Error(`Google Messages opened a different conversation than “${recipient}”, so nothing was sent.`);
    }
    schedule();
    return id;
  }

  // ---------- Deleting a conversation (through Google's own ⋮ menu) ----------
  const conversationItemOf = (id) => {
    const link = findConversationLink(id);
    return link && (link.closest(SEL.conversationItem.join(',')) || link.parentElement);
  };
  const textOfControl = (el) =>
    `${el.getAttribute('aria-label') || ''} ${el.getAttribute('title') || ''} ${el.textContent || ''}`.replace(/\s+/g, ' ').trim();
  const MENU_BUTTON = /more|option|menu|action/i;
  // Google calls it "Move to trash" (its attribute is data-e2e-conversation-delete); items may
  // also carry an icon name in their text, so match anywhere.
  const DELETE_WORD = /delete|trash/i;
  const overlayContainer = () => document.querySelector('.cdk-overlay-container');
  /** Material menus open right now (they live in Google's overlay container). */
  function openMenuPanels() {
    const overlay = overlayContainer();
    if (!overlay) return [];
    const panels = [...overlay.querySelectorAll('.mat-mdc-menu-panel, [role="menu"]')].filter(isVisible);
    return panels.filter((el) => !panels.some((other) => other !== el && other.contains(el)));
  }
  const openDialogs = () => {
    const overlay = overlayContainer();
    return overlay ? [...overlay.querySelectorAll('mat-dialog-container, [role="dialog"], [role="alertdialog"]')].filter(isVisible) : [];
  };

  /** One delete in progress: which conversation, its ⋮ button, and how far it got. */
  let deleteState = null;

  /** The menu our own ⋮ press opened: the one its aria-controls names, else the only one open. */
  function deleteMenuPanel() {
    if (!deleteState || !deleteState.opener) return null;
    const controls = deleteState.opener.getAttribute('aria-controls');
    if (controls) {
      const el = document.getElementById(controls);
      return el && isVisible(el) ? el : null;
    }
    const panels = openMenuPanels();
    return panels.length === 1 ? panels[0] : null;
  }

  const deleteMenuItem = () => {
    const panel = deleteMenuPanel();
    if (!panel) return null;
    return (
      panel.querySelector('[data-e2e-conversation-delete]') ||
      [...panel.querySelectorAll('[role="menuitem"], .mat-mdc-menu-item, button')].find((el) => DELETE_WORD.test(textOfControl(el))) ||
      null
    );
  };
  // The confirmation, if Google asks for one: a button in the dialog that appeared after we chose Delete.
  const deleteConfirmButton = () => {
    const dialogs = openDialogs();
    if (dialogs.length !== 1) return null;
    const usable = [...dialogs[0].querySelectorAll('button')].filter((el) => !/cancel|keep|no\b|close/i.test(textOfControl(el)));
    return usable.find((el) => DELETE_WORD.test(textOfControl(el))) || usable.find((el) => /confirm|yes|ok|move/i.test(textOfControl(el))) || null;
  };

  async function deletePrepare(id) {
    deleteState = null;
    const item = conversationItemOf(id);
    if (!item) throw new Error('That conversation is not in Google’s list.');
    item.scrollIntoView({ block: 'nearest' });
    await sleep(120);
    return center(item);
  }

  /** Finds the item's ⋮ button (after the native hover) and opens its menu. */
  async function deleteOpen(id) {
    deleteState = null;
    const item = conversationItemOf(id);
    if (!item) throw new Error('That conversation is not in Google’s list.');
    // A menu or dialog left open could belong to another conversation: close it first, or stop.
    if (!(await closeStaleMenus()) || openDialogs().length) {
      throw new Error('Another menu or dialog is open in Google Messages. Close it with View ▸ Show Google Messages Web, then try again. Nothing was deleted.');
    }
    const find = () => [...item.querySelectorAll('button, [role="button"]')].find((b) => MENU_BUTTON.test(textOfControl(b))) || null;
    let opener = await waitFor(find, 900);
    if (!opener) {
      hoverOver(item);
      const link = findConversationLink(id);
      if (link) link.dispatchEvent(new FocusEvent('focusin', { bubbles: true, composed: true }));
      opener = await waitFor(find, 900);
    }
    if (!opener) {
      log(
        'error',
        `delete: no menu button on the conversation. buttons: ${[...item.querySelectorAll('button, [role="button"]')].map((b) => `${b.localName}[${textOfControl(b).slice(0, 40)}]`).join(' ; ')} | ${outline(item, 0, 5).join(' / ').slice(0, 900)}`
      );
      return { found: false, opener: null, point: center(item) };
    }
    const rect = opener.getBoundingClientRect();
    log('info', `delete: pressing ${describeNode(opener)} at ${Math.round(rect.left)},${Math.round(rect.top)} ${Math.round(rect.width)}x${Math.round(rect.height)}`);
    deleteState = { id, opener, itemPressed: false };
    pressButton(opener);
    const menuOpen = !!(await waitFor(deleteMenuItem, 1000));
    const expanded = opener.getAttribute('aria-expanded') === 'true';
    log('info', `delete: after the scripted press menuOpen=${menuOpen} aria-expanded=${expanded}`);
    if (expanded && !menuOpen) {
      const overlay = overlayContainer();
      log(
        'info',
        `delete: menu is expanded but has no Delete yet; panels open: ${openMenuPanels().length}; controls: ${overlay ? [...overlay.querySelectorAll('button, [role="menuitem"]')].map((b) => textOfControl(b).slice(0, 30)).join(' | ') : 'none'}`
      );
    }
    // Only a visible, unobstructed ⋮ is ever clicked for real (Google keeps it 0×0 until hovered).
    return { found: true, opener: clickPoint(opener), menuOpen: menuOpen || expanded };
  }

  // Open if Google's menu says so (never click the ⋮ again then: that would close it).
  const deleteMenuOpen = () =>
    !!deleteMenuItem() || (!!deleteState && deleteState.opener.getAttribute('aria-expanded') === 'true');
  /** Focuses the ⋮ button so a real Return key (trusted, so Google honours it) opens its menu. */
  function deleteFocusOpener() {
    if (!deleteState || !deleteState.opener.isConnected) return false;
    deleteState.opener.focus({ preventScroll: true });
    return document.activeElement === deleteState.opener;
  }

  /**
   * Picks Delete in the menu our ⋮ press opened and confirms the dialog that follows.
   * Safe to call again after a native click: it never presses anything belonging to
   * another conversation, and confirms only a dialog that appeared after Delete was chosen.
   */
  async function deleteChoose(id) {
    const st = deleteState;
    if (!st || st.id !== id) throw new Error('Relay lost track of which conversation to delete, so nothing was deleted.');
    const gone = () => !conversationItemOf(id) && !!document.querySelector(SEL.conversationList.join(','));
    // Google redraws its list, so a row can vanish for a moment: it counts as deleted only
    // if it stays away.
    const staysGone = async () => {
      const until = Date.now() + 1300;
      while (Date.now() < until) {
        if (!gone()) return false;
        await sleep(100);
      }
      return gone();
    };
    if (!st.itemPressed) {
      const menuItem = await waitFor(deleteMenuItem, 1500);
      if (!menuItem) {
        const overlay = overlayContainer();
        log(
          'error',
          `delete: no Delete in the menu. opener aria-expanded=${st.opener.getAttribute('aria-expanded')} connected=${st.opener.isConnected} panels=${openMenuPanels().length} | ` +
            `controls: ${overlay ? [...overlay.querySelectorAll('button, [role="menuitem"]')].map((b) => textOfControl(b).slice(0, 30)).join(' | ') : 'none'}`
        );
        throw new Error('Google’s menu has no Delete option for this conversation. Use View ▸ Show Google Messages Web.');
      }
      if (gone()) throw new Error('The conversation left Google’s list before Relay could delete it. Nothing was deleted.');
      st.itemPressed = true;
      pressButton(menuItem);
    }
    // Google may ask to confirm, or may just do it.
    const next = await waitFor(() => (gone() ? 'gone' : deleteConfirmButton()), 2500);
    if (next === 'gone') return (await staysGone()) ? { done: true } : { done: false, unconfirmed: true };
    if (!next) {
      // The scripted press was ignored: hand back the menu item (still ours) for a real click.
      const menuItem = deleteMenuItem();
      const point = menuItem && clickPoint(menuItem);
      return point ? { done: false, stage: 'menu', option: point } : { done: false };
    }
    log('info', 'delete: confirming');
    pressButton(next);
    if (await waitFor(gone, 2500)) return (await staysGone()) ? { done: true } : { done: false, unconfirmed: true };
    const again = deleteConfirmButton();
    const point = again && clickPoint(again);
    if (point) return { done: false, stage: 'confirm', option: point };
    return { done: false, unconfirmed: true };
  }

  async function fetchImage(src) {
    // Only images Google itself shows: never an arbitrary URL fetched with the session's cookies.
    let url;
    try {
      url = new URL(src, location.href);
    } catch (_) {
      throw new Error('Not an image URL');
    }
    const host = url.hostname;
    const okHost =
      url.protocol === 'blob:' ||
      (url.protocol === 'https:' &&
        (host === 'messages.google.com' || host.endsWith('.googleusercontent.com') || host.endsWith('.gstatic.com') || host.endsWith('.google.com')));
    if (!okHost) throw new Error('Refusing to fetch a non-Google image URL');
    const res = await fetch(src, { credentials: 'include' });
    const blob = await res.blob();
    return await new Promise((resolve, reject) => {
      const fr = new FileReader();
      fr.onload = () => resolve(fr.result);
      fr.onerror = () => reject(fr.error);
      fr.readAsDataURL(blob);
    });
  }

  function loadOlder() {
    if (Date.now() < sendingUntil) return false;
    const first = q(document, SEL.messageWrapper);
    let el = first && first.parentElement;
    while (el && el !== document.body) {
      const style = getComputedStyle(el);
      if (/(auto|scroll)/.test(style.overflowY) && el.scrollHeight > el.clientHeight) {
        el.scrollTop = 0;
        el.dispatchEvent(new Event('scroll'));
        return true;
      }
      el = el.parentElement;
    }
    return false;
  }

  /** Leave the open conversation (so Google doesn't mark new messages read). */
  function closeConversation() {
    if (!currentConversationId()) return true;
    navigate('/web/conversations');
    schedule();
    return true;
  }

  window.__relay = {
    version: 2,
    selectors: SEL,
    snapshot,
    flush,
    diagnose,
    openConversation: command('openConversation', ['conversationItem', 'composeInput'], openConversation),
    sendMessage: command('sendMessage', ['composeInput', 'sendButton'], sendMessage),
    sendTarget,
    sendState,
    endSend,
    closeConversation,
    attachFiles: command('attachFiles', ['fileInput'], attachFiles),
    removeAttachments: command('removeAttachments', ['composeRoot'], removeAttachments),
    reactToMessage: command('reactToMessage', ['messageWrapper'], reactToMessage),
    reactPrepare: command('reactPrepare', ['messageWrapper'], reactPrepare),
    reactOpen: command('reactOpen', ['messageWrapper'], reactOpen),
    reactMenuReady,
    reactPick: command('reactPick', ['messageWrapper'], reactPick),
    reactApplied,
    startConversation: command('startConversation', ['startChat', 'contactInput', 'contactSuggestion'], startConversation),
    fetchImage,
    loadOlder,
    setObserveThread,
    stageChunk,
    discardStaged,
    deletePrepare,
    deleteOpen,
    deleteChoose,
    deleteMenuOpen,
    deleteFocusOpener,
  };

  log('info', `bridge loaded on ${location.pathname} (phase=${phase()})`);

  flush();
})();

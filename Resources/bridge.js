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
    avatarImg: ['mws-avatar img', 'img.avatar', 'img'],
    avatar: ['mws-avatar', '.avatar'],
    messageWrapper: ['mws-message-wrapper', '[data-e2e-message-wrapper]'],
    separator: ['mws-tombstone-message-wrapper', 'mws-message-separator', '[data-e2e-tombstone]'],
    messageText: ['.text-msg-content', '[data-e2e-text-message-content]', 'mws-text-message-part', '.text-msg'],
    messageImage: ['mws-image-message-part img', 'mws-media-message-part img', '.image-msg img'],
    messageStatus: ['mws-message-status', '[data-e2e-message-status]', '.msg-status'],
    messageSender: ['[data-e2e-message-sender]', '.sender-name'],
    messageTime: ['[data-e2e-message-timestamp]', 'mws-relative-timestamp'],
    threadHeader: ['mws-conversation-header', '[data-e2e-conversation-header]'],
    threadTitle: ['[data-e2e-conversation-name]', 'h2', '.title', 'h1'],
    composeInput: [
      'mws-message-compose textarea',
      'textarea[data-e2e-message-input-box]',
      'mws-message-compose [contenteditable="true"]',
      'textarea.input',
    ],
    sendButton: [
      'mws-message-send-button button',
      'button[data-e2e-send-text-button]',
      'mws-message-compose button[aria-label^="Send" i]',
    ],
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

  function scrapeConversations() {
    const out = [];
    const seen = new Set();
    for (const item of qa(document, SEL.conversationItem)) {
      const link = item.matches('a[href]') ? item : q(item, SEL.conversationLink);
      const id = idFromHref(link && link.getAttribute('href'));
      if (!id || seen.has(id)) continue;
      seen.add(id);

      const snippet = textOf(q(item, SEL.conversationSnippet));
      const img = q(item, SEL.avatarImg);
      const src = img && img.getAttribute('src');
      const unreadAttr = [item, link].some(
        (el) =>
          el &&
          (el.classList.contains('unread') ||
            el.getAttribute('data-e2e-is-unread') === 'true' ||
            /\bunread\b/i.test(el.getAttribute('aria-label') || ''))
      );

      out.push({
        id,
        name: textOf(q(item, SEL.conversationName)) || 'Unknown',
        snippet: snippet.replace(/\s*\n\s*/g, ' '),
        timestamp: textOf(q(item, SEL.conversationTime)),
        unread: unreadAttr || !!item.querySelector('.unread, [data-e2e-is-unread="true"]'),
        fromMe: /^(you|me)\s*:/i.test(snippet),
        isGroup: qa(item, SEL.avatar).length > 1 || item.querySelector('[data-e2e-is-group="true"]') !== null,
        avatarURL: src && /^https:\/\//.test(src) ? src : null,
      });
    }
    return out;
  }

  function isOutgoing(el) {
    const host = el.closest('[is-outgoing]');
    if (host) return host.getAttribute('is-outgoing') === 'true';
    return el.classList.contains('outgoing') || !!el.querySelector('.outgoing');
  }

  function scrapeThread() {
    const conversationId = currentConversationId();
    const empty = { conversationId, title: null, messages: [], canSend: false, typing: false };
    if (!conversationId) return empty;

    const header = q(document, SEL.threadHeader);
    const title = header ? textOf(q(header, SEL.threadTitle)) || null : null;
    const selector = [...SEL.messageWrapper, ...SEL.separator].join(',');
    const messages = [];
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
        const text = textOf(el);
        if (text) messages.push({ id, kind: 'separator', text, outgoing: false, images: [] });
        continue;
      }

      const parts = qa(el, SEL.messageText).map(textOf).filter(Boolean);
      const images = qa(el, SEL.messageImage)
        .map((img) => img.getAttribute('src'))
        .filter((s) => s && !s.startsWith('data:image/svg'));
      if (!parts.length && !images.length) continue;

      messages.push({
        id,
        kind: 'message',
        text: [...new Set(parts)].join('\n'),
        outgoing: isOutgoing(el),
        sender: textOf(q(el, SEL.messageSender)) || null,
        status: textOf(q(el, SEL.messageStatus)) || null,
        timestamp: textOf(q(el, SEL.messageTime)) || null,
        images,
      });
    }

    const input = q(document, SEL.composeInput);
    return {
      conversationId,
      title,
      messages,
      canSend: !!input && !input.disabled,
      typing: !!q(document, SEL.typing),
    };
  }

  function snapshot() {
    const p = phase();
    const banner = textOf(q(document, SEL.banner)).slice(0, 200);
    return {
      phase: { phase: p, banner },
      conversations: p === 'ready' ? scrapeConversations() : [],
      thread: p === 'ready' ? scrapeThread() : { conversationId: null, title: null, messages: [], canSend: false, typing: false },
    };
  }

  // ---------- Change detection (only post what changed) ----------
  const last = {};
  function flush() {
    const snap = snapshot();
    for (const key of ['phase', 'conversations', 'thread']) {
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
    timer = setTimeout(() => {
      timer = null;
      flush();
    }, 120);
  };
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
  function outline(el, depth = 0, maxDepth = 6, lines = []) {
    if (!el || depth > maxDepth || lines.length > 150) return lines;
    const cls = typeof el.className === 'string' && el.className.trim() ? '.' + el.className.trim().split(/\s+/).join('.') : '';
    const attrs = [...el.attributes]
      .map((a) => a.name)
      .filter((n) => n !== 'class' && n !== 'style' && !n.startsWith('_ng'))
      .map((n) => `[${n}]`)
      .join('');
    lines.push(`${'  '.repeat(depth)}${el.tagName.toLowerCase()}${cls}${attrs}`);
    for (const child of el.children) outline(child, depth + 1, maxDepth, lines);
    return lines;
  }

  function diagnose() {
    const composeRoot =
      document.querySelector('mws-message-compose') ||
      (q(document, SEL.composeInput) || {}).parentElement?.parentElement ||
      document.querySelector('footer, form');
    return JSON.stringify(
      {
        url: location.href,
        phase: phase(),
        currentConversationId: currentConversationId(),
        userAgent: navigator.userAgent,
        counts: {
          conversations: scrapeConversations().length,
          threadMessages: scrapeThread().messages.length,
        },
        selectors: selectorReport(),
        composeOutline: composeRoot ? outline(composeRoot) : 'compose area not found',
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

  function setNativeValue(el, value) {
    if (el.isContentEditable) {
      el.focus();
      document.execCommand('selectAll', false);
      document.execCommand('insertText', false, value);
      return;
    }
    const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, value);
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
  }

  function pressEnter(el) {
    for (const type of ['keydown', 'keypress', 'keyup']) {
      el.dispatchEvent(new KeyboardEvent(type, { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true }));
    }
  }

  async function openConversation(id) {
    if (!id) return false;
    if (currentConversationId() !== id) {
      const link = findConversationLink(id);
      if (link) link.click();
      else navigate(`/web/conversations/${encodeURIComponent(id)}`);
    }
    const ok = await waitFor(() => currentConversationId() === id && q(document, SEL.composeInput), 8000);
    schedule();
    return !!ok;
  }

  async function sendMessage(id, body) {
    if (id && !(await openConversation(id))) {
      throw new Error(
        currentConversationId() === id
          ? 'The conversation opened, but its message box was not found (Google may have changed its page).'
          : 'Could not open the conversation in Google Messages.'
      );
    }
    const input = await waitFor(() => q(document, SEL.composeInput), 5000);
    if (!input) throw new Error('The message box was not found (Google may have changed its page).');
    if (body) {
      input.focus();
      setNativeValue(input, body);
    }
    const button = await waitFor(() => {
      const b = q(document, SEL.sendButton);
      return b && !b.disabled && b.getAttribute('aria-disabled') !== 'true' ? b : null;
    }, 3000);
    if (button) {
      button.click();
    } else {
      log('info', 'sendMessage: no enabled send button found, pressing Enter instead');
      pressEnter(input);
    }
    const cleared = await waitFor(() => !clean(input.value ?? input.textContent), 4000);
    if (!cleared) {
      throw new Error(
        button
          ? 'Clicked Send, but Google Messages kept the text in the message box.'
          : 'The Send button was not found, and pressing Enter did not send the message.'
      );
    }
    log('info', 'sendMessage: sent');
    schedule();
    return true;
  }

  async function attachFiles(id, files) {
    if (id && !(await openConversation(id))) throw new Error('Could not open the conversation.');
    const input = await waitFor(() => q(document, SEL.fileInput), 4000);
    if (!input) throw new Error('Attachments are not available in this conversation.');
    const dt = new DataTransfer();
    for (const f of files) {
      const bin = atob(f.base64);
      const bytes = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
      dt.items.add(new File([bytes], f.name, { type: f.type || 'application/octet-stream' }));
    }
    input.files = dt.files;
    input.dispatchEvent(new Event('change', { bubbles: true }));
    return true;
  }

  async function startConversation(recipient) {
    const start = q(document, SEL.startChat);
    if (start) start.click();
    else navigate('/web/conversations/new');
    const input = await waitFor(() => q(document, SEL.contactInput), 6000);
    if (!input) throw new Error('Could not open the new conversation screen.');
    input.focus();
    setNativeValue(input, recipient);
    await sleep(700); // let Google's contact search settle
    const suggestion = await waitFor(() => q(document, SEL.contactSuggestion), 4000);
    if (suggestion) suggestion.click();
    else pressEnter(input);
    const id = await waitFor(currentConversationId, 10000);
    if (!id) throw new Error(`Could not start a conversation with “${recipient}”.`);
    schedule();
    return id;
  }

  async function fetchImage(src) {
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

  window.__relay = {
    version: 2,
    selectors: SEL,
    snapshot,
    flush,
    diagnose,
    openConversation: command('openConversation', ['conversationItem', 'composeInput'], openConversation),
    sendMessage: command('sendMessage', ['composeInput', 'sendButton'], sendMessage),
    attachFiles: command('attachFiles', ['fileInput'], attachFiles),
    startConversation: command('startConversation', ['startChat', 'contactInput', 'contactSuggestion'], startConversation),
    fetchImage,
    loadOlder,
  };

  log('info', `bridge loaded on ${location.pathname} (phase=${phase()})`);

  flush();
})();

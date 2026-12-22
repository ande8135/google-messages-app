// Exercises Resources/bridge.js against a mock Google Messages page in Chromium.
// Run: node --test tests/
const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { chromium } = require('playwright');

const BRIDGE = fs.readFileSync(path.join(__dirname, '..', 'Resources', 'bridge.js'), 'utf8');
const SHIM = fs.readFileSync(path.join(__dirname, '..', 'Resources', 'page-shim.js'), 'utf8');
const FIXTURE = fs.readFileSync(path.join(__dirname, 'fixtures', 'google-messages.html'), 'utf8');

let browser;
let page;
let events;

before(async () => {
  browser = await chromium.launch();
});
after(async () => browser?.close());

async function load(url = 'https://messages.google.com/web/conversations', init = () => {}) {
  page = await browser.newPage();
  await page.addInitScript(init);
  events = [];
  await page.exposeFunction('__post', (s) => events.push(JSON.parse(s)));
  await page.addInitScript(() => {
    window.webkit = { messageHandlers: { relay: { postMessage: (s) => window.__post(s) } } };
  });
  await page.route('https://lh3.googleusercontent.com/**', (route) => route.abort());
  await page.route('https://messages.google.com/**', (route) =>
    route.fulfill({ contentType: 'text/html; charset=utf-8', body: FIXTURE })
  );
  await page.goto(url);
  await page.addScriptTag({ content: SHIM });
  await page.addScriptTag({ content: BRIDGE });
}

const latest = (type) => [...events].reverse().find((e) => e.type === type)?.payload;
const settle = () => page.waitForTimeout(400);

test('reports ready phase and scrapes the conversation list', async () => {
  await load();
  await settle();
  assert.equal(latest('phase').phase, 'ready');
  const convs = latest('conversations');
  assert.equal(convs.length, 3);
  assert.equal(convs.find((c) => c.id === '404').isGroup, true);
  assert.deepEqual(convs[0], {
    id: '101',
    name: 'Ada Lovelace',
    snippet: 'Lunch tomorrow?',
    timestamp: '2:45 PM',
    unread: true,
    fromMe: false,
    isGroup: false,
    avatarURL: 'https://lh3.googleusercontent.com/101.png',
  });
  assert.equal(convs[1].fromMe, true);
  await page.close();
});

test('opens a conversation and scrapes the thread', async () => {
  await load();
  assert.equal(await page.evaluate(() => window.__relay.openConversation('101')), true);
  await settle();
  const thread = latest('thread');
  assert.equal(thread.conversationId, '101');
  assert.equal(thread.title, 'Ada Lovelace');
  assert.equal(thread.canSend, true);
  assert.deepEqual(thread.messages.map((m) => [m.kind, m.text, m.outgoing]), [
    ['separator', 'Today 2:40 PM', false],
    ['message', 'Hi there', false],
    ['message', 'Hello Ada', true],
    ['message', 'Lunch tomorrow?', false],
  ]);
  assert.equal(thread.messages[2].status, 'Read');
  assert.equal(thread.messages[1].id, 'm1');
  // Times come from the accessibility labels; the day when given.
  assert.deepEqual([thread.messages[1].day, thread.messages[1].time], ['Friday', '1:05 PM']);
  assert.deepEqual([thread.messages[2].day, thread.messages[2].time], ['Today', '2:41 PM']);
  assert.equal(thread.messages[3].time, null);
  // A broken photo (a revoked upload preview) is skipped.
  assert.equal(thread.messages[2].images.length, 1);
  await page.close();
});

test('sends a message through the composer', async () => {
  await load();
  await page.evaluate(() => window.__relay.sendMessage('202', 'Typed from Relay ✨'));
  await settle();
  const thread = latest('thread');
  assert.equal(thread.conversationId, '202');
  const lastMsg = thread.messages.at(-1);
  assert.equal(lastMsg.text, 'Typed from Relay ✨');
  assert.equal(lastMsg.outgoing, true);
  assert.equal(latest('conversations').find((c) => c.id === '202').snippet, 'You: Typed from Relay ✨');
  await page.close();
});

test('detects incoming messages as unread list changes', async () => {
  await load();
  await page.evaluate(() => window.__relay.openConversation('101'));
  await page.evaluate(() => window.simulateIncoming('202', 'Are you there?'));
  await settle();
  const grace = latest('conversations').find((c) => c.id === '202');
  assert.equal(grace.unread, true);
  assert.equal(grace.snippet, 'Are you there?');
  assert.equal(grace.fromMe, false);
  await page.close();
});

test('attaches files by pasting into the composer', async () => {
  await load();
  const b64 = Buffer.from('hello').toString('base64');
  await page.evaluate((b) => window.__relay.attachFiles('101', [{ name: 'a.txt', type: 'text/plain', base64: b }]), b64);
  assert.deepEqual(await page.evaluate(() => window.__attached), ['a.txt:text/plain:5']);
  assert.ok(events.some((e) => e.type === 'log' && /via paste/.test(e.payload.message)));
  await page.evaluate(() => window.__relay.sendMessage('101', ''));
  await settle();
  assert.equal(latest('thread').messages.at(-1).text, '[attachment]');
  await page.close();
});

test('shows emoji that Google draws as pictures', async () => {
  await load();
  await page.evaluate(() => window.__relay.openConversation('202'));
  await settle();
  const texts = latest('thread').messages.filter((m) => m.kind === 'message').map((m) => m.text);
  assert.deepEqual(texts, ['🙃', '😍', 'Mixed 😀 text', 'See you soon']);
  await page.close();
});

test('reacts to a message through Google’s reaction menu', async () => {
  await load();
  assert.equal(await page.evaluate(() => window.__relay.reactToMessage('101', 'm1', '👍')), true);
  await settle();
  const m1 = latest('thread').messages.find((m) => m.id === 'm1');
  assert.deepEqual(m1.reactions.map((r) => r.emoji), ['👍']);
  // Not in the quick row: found through the menu's “more” control.
  assert.equal(await page.evaluate(() => window.__relay.reactToMessage('101', 'm3', '😡')), true);
  await settle();
  assert.deepEqual(latest('thread').messages.find((m) => m.id === 'm3').reactions.map((r) => r.emoji), ['😡']);
  await assert.rejects(page.evaluate(() => window.__relay.reactToMessage('101', 'm1', '🤯')), /only supports these reactions/);
  await page.close();
});

test('removes every pending attachment from the composer', async () => {
  await load();
  const b64 = Buffer.from('hi').toString('base64');
  const files = [{ name: 'a.txt', type: 'text/plain', base64: b64 }, { name: 'b.txt', type: 'text/plain', base64: b64 }];
  await page.evaluate((f) => window.__relay.attachFiles('101', f), files);
  assert.equal((await page.evaluate(() => window.__relay.sendState())).attachments, 2);
  assert.equal(await page.evaluate(() => window.__relay.removeAttachments('101')), true);
  assert.deepEqual(await page.evaluate(() => window.__attached), []);
  assert.equal((await page.evaluate(() => window.__relay.sendState())).attachments, 0);
  await page.close();
});

test('asks for real input when Google ignores the press on an attachment-only send', async () => {
  await load(undefined, () => { window.__fixtureButtonIgnoresClicks = true; });
  const b64 = Buffer.from('hello').toString('base64');
  await page.evaluate((b) => window.__relay.attachFiles('101', [{ name: 'a.txt', type: 'text/plain', base64: b }]), b64);
  const result = await page.evaluate(() => window.__relay.sendMessage('101', '', { trustedFallback: true }));
  assert.equal(result.needsTrustedInput, true);
  assert.equal(result.hadText, false);
  assert.equal(result.attachmentsBefore, 1);
  await page.close();
});

test('refuses to send when the composer is empty', async () => {
  await load();
  await assert.rejects(page.evaluate(() => window.__relay.sendMessage('101', '')), /Nothing to send/);
  await page.close();
});

test('starts a new conversation', async () => {
  await load();
  const id = await page.evaluate(() => window.__relay.startConversation('+1 555 0100'));
  assert.equal(id, '303');
  await page.close();
});

test('only posts when something changed', async () => {
  await load();
  await settle();
  const count = events.length;
  await page.evaluate(() => document.body.setAttribute('data-x', '1'));
  await page.evaluate(() => window.__relay.flush());
  await settle();
  assert.equal(events.length, count);
  await page.close();
});

test('reports auth phase off messages.google.com', async () => {
  page = await browser.newPage();
  events = [];
  await page.exposeFunction('__post', (s) => events.push(JSON.parse(s)));
  await page.addInitScript(() => {
    window.webkit = { messageHandlers: { relay: { postMessage: (s) => window.__post(s) } } };
  });
  await page.route('https://accounts.google.com/**', (r) => r.fulfill({ contentType: 'text/html', body: '<p>sign in</p>' }));
  await page.goto('https://accounts.google.com/signin');
  await page.addScriptTag({ content: BRIDGE });
  await settle();
  assert.equal(latest('phase').phase, 'auth');
  await page.close();
});

test('logs command failures with selector details', async () => {
  await load();
  await page.evaluate(() => document.querySelector('mws-conversations-list').remove());
  await page.evaluate(() => history.pushState({}, '', '/web/conversations/999'));
  const err = await page.evaluate(() => window.__relay.sendMessage('999', 'hi').then(() => null, (e) => e.message));
  assert.match(err, /couldn’t confirm its message box/);
  const failure = events.find((e) => e.type === 'log' && e.payload.level === 'error');
  assert.ok(failure, 'expected an error log event');
  assert.match(failure.payload.message, /sendMessage failed: .*path=\/web\/conversations\/999 .*composeInput=none/);
  await page.close();
});

test('types into the composer when the page has no keyboard focus (execCommand does nothing)', async () => {
  // Relay's hidden WKWebView isn't focused, so execCommand('insertText') is a no-op there.
  await load(undefined, () => {
    document.execCommand = () => false;
  });
  await page.evaluate(() => window.__relay.sendMessage('101', 'Unfocused send'));
  await settle();
  const last = latest('thread').messages.at(-1);
  assert.equal(last.text, 'Unfocused send');
  assert.equal(last.outgoing, true);
  assert.ok(events.some((e) => e.type === 'log' && /typed via dom/.test(e.payload.message)));
  await page.close();
});

test('reports failure instead of success when nothing gets typed', async () => {
  await load(undefined, () => {
    document.execCommand = () => false;
    // Simulate a composer that ignores every way of setting text.
    Object.defineProperty(Node.prototype, 'textContent', { set() {}, get() { return ''; }, configurable: true });
    const appendChild = Node.prototype.appendChild;
    Node.prototype.appendChild = function (child) { return this.isContentEditable ? child : appendChild.call(this, child); };
  });
  const err = await page.evaluate(() => window.__relay.sendMessage('101', 'nope').then(() => null, (e) => e.message));
  assert.match(err || '', /Could not type into/);
  await page.close();
});

test('attaches through the on-demand file input when paste is not supported', async () => {
  await load(undefined, () => {
    window.__fixtureAcceptsPaste = false;
  });
  const b64 = Buffer.from('img').toString('base64');
  await page.evaluate((b) => window.__relay.attachFiles('101', [{ name: 'p.png', type: 'image/png', base64: b }]), b64);
  assert.deepEqual(await page.evaluate(() => window.__attached), ['p.png:image/png:3']);
  assert.ok(events.some((e) => e.type === 'log' && /via attach button/.test(e.payload.message)));
  await page.close();
});

test('deletes a conversation through the ⋮ menu and confirmation', async () => {
  await load();
  await settle();
  assert.equal(latest('conversations').length, 3);
  assert.ok(await page.evaluate(() => window.__relay.deletePrepare('202')));
  const opened = await page.evaluate(() => window.__relay.deleteOpen('202'));
  assert.equal(opened.menuOpen, true);
  const result = await page.evaluate(() => window.__relay.deleteChoose('202'));
  assert.equal(result.done, true);
  await settle();
  assert.deepEqual(latest('conversations').map((c) => c.id).sort(), ['101', '404']);
  await page.close();
});

test('deleting also works when Google does not ask to confirm', async () => {
  await load(undefined, () => {
    window.__fixtureNoConfirm = true;
  });
  await settle();
  await page.evaluate(() => window.__relay.deletePrepare('202'));
  await page.evaluate(() => window.__relay.deleteOpen('202'));
  const result = await page.evaluate(() => window.__relay.deleteChoose('202'));
  assert.equal(result.done, true);
  await page.close();
});

test('attaches a file sent in pieces', async () => {
  await load();
  const whole = Buffer.from('hello, chunked world');
  const pieces = [whole.subarray(0, 9), whole.subarray(9)].map((b) => b.toString('base64'));
  await page.evaluate((ps) => {
    for (const p of ps) window.__relay.stageChunk('s1', p);
  }, pieces);
  await page.evaluate(() => window.__relay.attachFiles('101', [{ name: 'c.txt', type: 'text/plain', stagedId: 's1' }]));
  assert.deepEqual(await page.evaluate(() => window.__attached), ['c.txt:text/plain:20']);
  await page.close();
});

test('diagnose reports selectors and structure without message text', async () => {
  await load();
  await page.evaluate(() => window.__relay.openConversation('101'));
  const report = JSON.parse(await page.evaluate(() => window.__relay.diagnose()));
  assert.equal(report.phase, 'ready');
  assert.equal(report.counts.conversations, 3);
  assert.ok(report.selectors.composeInput.some((s) => s.endsWith('→ 1')));
  assert.ok(report.customElements.includes('mws-message-compose'));
  assert.ok(report.composeOutline.some((l) => l.trim().startsWith('div.input') && l.includes('[contenteditable]')));
  assert.deepEqual(report.composeButtons, ['Emoji', 'Attach files', 'Send SMS', 'Send SMS (disabled)']);
  assert.ok(!JSON.stringify(report).includes('Lunch tomorrow'), 'must not leak message text');
  await page.close();
});

test('finds group chat senders from avatars and accessibility labels', async () => {
  await load();
  await page.evaluate(() => window.__relay.openConversation('404'));
  await settle();
  const msgs = latest('thread').messages.filter((m) => m.kind === 'message');
  assert.deepEqual(
    msgs.map((m) => [m.text, m.sender]),
    [
      ['First from Alice', 'Alice'], // filled backward from the avatar at the end of the run
      ['Second from Alice', 'Alice'],
      ['Mine', null],
      ['Hey all', 'Bob'], // from "Bob said: …"
      ['Bob again', 'Bob'], // filled forward
    ]
  );
  const report = JSON.parse(await page.evaluate(() => window.__relay.diagnose()));
  assert.deepEqual(report.senderSources, { selector: 0, avatar: 1, aria: 1 });
  assert.ok(report.incomingMessageOutline.some((l) => l.includes('img') && l.includes('{alt:5}')));
  assert.ok(!JSON.stringify(report).includes('Second from Alice'), 'must not leak message text');
  await page.close();
});

test('reads reactions on messages', async () => {
  await load();
  await page.evaluate(() => window.__relay.openConversation('101'));
  await settle();
  const msgs = latest('thread').messages;
  assert.deepEqual(msgs.find((m) => m.text === 'Hello Ada').reactions, [
    { emoji: '❤️', count: 2, from: ['Lynn Chaffey', 'Mom'] },
    { emoji: '👍', count: 1, from: ['You'] },
  ]);
  assert.deepEqual(msgs.find((m) => m.text === 'Hi there').reactions, []);
  const report = JSON.parse(await page.evaluate(() => window.__relay.diagnose()));
  assert.deepEqual(report.reactionsFound, ['❤️×2 👍×1']);
  assert.deepEqual(report.reactionLabels, ['❤️', '👍']);
  assert.deepEqual(report.reactionTooltips, ['Xxxx Xxxxxxx, Xxx', 'Xxx']);
  assert.ok(Array.isArray(report.indexedDB) || typeof report.indexedDB === 'string');
  await page.close();
});

test('hands off to real input when Google ignores scripted presses, and a real click sends', async () => {
  await load(undefined, () => {
    window.__fixtureRequiresTrusted = true;
  });
  const result = await page.evaluate(() => window.__relay.sendMessage('101', 'Needs a real click', { trustedFallback: true }));
  assert.equal(result.needsTrustedInput, true);
  assert.equal(result.sent, false);
  assert.ok(events.some((e) => e.type === 'log' && /asking Relay for real input/.test(e.payload.message)));

  // What Relay's native side does: locate Send, click it with a real (trusted) event.
  const target = await page.evaluate(() => window.__relay.sendTarget('101', 'Needs a real click', 0));
  assert.equal(target.ok, true);
  assert.ok(target.button, 'expected the visible Send button position');
  await page.mouse.click(target.button.x, target.button.y);
  const state = await page.evaluate(() => window.__relay.sendState());
  assert.equal(state.composerChars, 0);
  assert.ok(state.tailOutgoing && state.tail !== result.tailBefore);
  await settle();
  assert.equal(latest('thread').messages.at(-1).text, 'Needs a real click');
  await page.close();
});

test('a real Return key sends when the button ignores clicks', async () => {
  await load(undefined, () => {
    window.__fixtureRequiresTrusted = true;
    window.__fixtureButtonIgnoresClicks = true;
  });
  const result = await page.evaluate(() => window.__relay.sendMessage('202', 'Needs Return', { trustedFallback: true }));
  assert.equal(result.needsTrustedInput, true);
  const target = await page.evaluate(() => window.__relay.sendTarget('202', 'Needs Return', 0));
  assert.equal(target.ok, true);
  assert.equal(target.composerFocused, true);
  await page.keyboard.press('Enter');
  await settle();
  assert.equal(latest('thread').messages.at(-1).text, 'Needs Return');
  await page.close();
});

test('without the fallback option a scripted press that is ignored is an error', async () => {
  await load(undefined, () => {
    window.__fixtureRequiresTrusted = true;
  });
  const err = await page.evaluate(() => window.__relay.sendMessage('101', 'x').then(() => null, (e) => e.message));
  assert.match(err || '', /did not send/);
  await page.close();
});

test('keeps the long form of doubled timestamps (FridayFri)', async () => {
  await load();
  await settle();
  const grace = latest('conversations').find((c) => c.id === '202');
  assert.equal(grace.timestamp, 'Friday');
  await page.close();
});

test('detects unread conversations from bold snippets when there is no unread marker', async () => {
  await load(undefined, () => {
    window.__fixtureUnreadByWeight = true;
  });
  await settle();
  const convs = latest('conversations');
  assert.equal(convs.find((c) => c.id === '101').unread, true);
  assert.equal(convs.find((c) => c.id === '202').unread, false);
  const report = JSON.parse(await page.evaluate(() => window.__relay.diagnose()));
  assert.equal(report.unread.source, 'font-weight');
  await page.close();
});

test('closeConversation leaves the open conversation so new messages stay unread', async () => {
  await load();
  await page.evaluate(() => window.__relay.openConversation('202'));
  await page.evaluate(() => window.__relay.closeConversation());
  await page.evaluate(() => window.simulateIncoming('202', 'While you were away'));
  await settle();
  const grace = latest('conversations').find((c) => c.id === '202');
  assert.equal(grace.unread, true);
  assert.equal(latest('thread').conversationId, null);
  await page.close();
});

test('an emoji picture in the message preview is not taken as the contact photo', async () => {
  await load();
  await page.evaluate(() => {
    const item = document.querySelectorAll('mws-conversation-list-item')[0];
    item.querySelector('mws-avatar img').remove();
    item.querySelector('mws-conversation-snippet').insertAdjacentHTML(
      'beforeend',
      '<img src="https://fonts.gstatic.com/s/e/notoemoji/latest/1f602/512.png">'
    );
  });
  await settle();
  assert.equal(latest('conversations')[0].avatarURL, null);
  await page.close();
});

test('thread is not read in the background and comes back when watched again', async () => {
  await load();
  await page.evaluate(() => window.__relay.openConversation('202'));
  await settle();
  await page.evaluate(() => window.__relay.setObserveThread(false));
  events.length = 0;
  await page.evaluate(() => window.simulateIncoming('202', 'Background message'));
  await page.waitForTimeout(1400);
  assert.equal(events.filter((e) => e.type === 'thread').length, 0);
  assert.ok(events.some((e) => e.type === 'conversations'));
  await page.evaluate(() => window.__relay.setObserveThread(true));
  await settle();
  const thread = latest('thread');
  assert.ok(thread.messages.some((m) => m.text === 'Background message'));
  await page.close();
});

test('fetchImage refuses non-Google URLs', async () => {
  await load();
  const err = await page.evaluate(() => window.__relay.fetchImage('https://example.com/a.png').then(() => null, (e) => e.message));
  assert.match(err, /non-Google/);
  await page.close();
});

// ---------- Integration safety: never the wrong conversation, text, attachment or item ----------

const typeIntoGoogleBox = (text) =>
  page.evaluate((t) => {
    const box = document.querySelector('[data-e2e-message-input-box]');
    box.textContent = t;
    box.dispatchEvent(new InputEvent('input', { bubbles: true }));
  }, text);
const lastMessage = async () => {
  await settle();
  return latest('thread').messages.at(-1);
};

test('text left in Google’s box is replaced, never sent along', async () => {
  await load();
  await page.evaluate(() => window.__relay.openConversation('101'));
  await typeIntoGoogleBox('left over from before');
  await page.evaluate(() => window.__relay.sendMessage('101', 'Fresh', { expectedAttachments: 0 }));
  assert.equal((await lastMessage()).text, 'Fresh');
  await page.close();
});

test('an attachment-only send clears stale text first', async () => {
  await load();
  const b64 = Buffer.from('hi').toString('base64');
  await page.evaluate((b) => window.__relay.attachFiles('101', [{ name: 'a.txt', type: 'text/plain', base64: b }]), b64);
  await typeIntoGoogleBox('stale words');
  await page.evaluate(() => window.__relay.sendMessage('101', '', { expectedAttachments: 1 }));
  assert.equal((await lastMessage()).text, '[attachment]');
  await page.close();
});

test('refuses to send when Google’s box holds attachments Relay didn’t add', async () => {
  await load();
  const b64 = Buffer.from('hi').toString('base64');
  await page.evaluate((b) => window.__relay.attachFiles('101', [{ name: 'a.txt', type: 'text/plain', base64: b }]), b64);
  const before = (await page.evaluate(() => window.__relay.sendState())).outgoing;
  const result = await page.evaluate(() => window.__relay.sendMessage('101', 'a quick reply', { expectedAttachments: 0 }));
  assert.equal(result.refused, 'attachments');
  assert.equal(result.found, 1);
  assert.equal((await page.evaluate(() => window.__relay.sendState())).outgoing, before);
  await page.close();
});

test('refuses to send when the attachments Relay added are gone', async () => {
  await load();
  const result = await page.evaluate(() => window.__relay.sendMessage('101', 'with photo', { expectedAttachments: 1 }));
  assert.equal(result.refused, 'attachments');
  assert.equal(result.found, 0);
  await page.close();
});

test('real input is refused once another conversation is on screen', async () => {
  await load(undefined, () => { window.__fixtureRequiresTrusted = true; });
  const result = await page.evaluate(() => window.__relay.sendMessage('101', 'For Ada', { trustedFallback: true, expectedAttachments: 0 }));
  assert.equal(result.needsTrustedInput, true);
  await page.evaluate(() => window.__relay.openConversation('202'));
  const target = await page.evaluate(() => window.__relay.sendTarget('101', 'For Ada', 0));
  assert.equal(target.ok, false);
  assert.equal(target.problem, 'conversation');
  assert.equal(target.button, undefined);
  await page.close();
});

test('real input is refused when the URL changed but the thread on screen did not', async () => {
  await load();
  await page.evaluate(() => window.__relay.openConversation('101'));
  // Google updates the URL before it swaps the thread.
  await page.evaluate(() => history.pushState({}, '', '/web/conversations/202'));
  const target = await page.evaluate(() => window.__relay.sendTarget('202', '', 0));
  assert.equal(target.ok, false);
  assert.equal(target.problem, 'conversation');
  await page.close();
});

test('real input is refused when the text in Google’s box changed', async () => {
  await load(undefined, () => { window.__fixtureRequiresTrusted = true; });
  await page.evaluate(() => window.__relay.sendMessage('101', 'Original', { trustedFallback: true, expectedAttachments: 0 }));
  await typeIntoGoogleBox('Something else');
  const target = await page.evaluate(() => window.__relay.sendTarget('101', 'Original', 0));
  assert.equal(target.ok, false);
  assert.equal(target.problem, 'text');
  await page.close();
});

test('sendState names the conversation on screen', async () => {
  await load();
  await page.evaluate(() => window.__relay.openConversation('404'));
  assert.equal((await page.evaluate(() => window.__relay.sendState())).conversationId, '404');
  await page.close();
});

test('a new conversation by exact contact name', async () => {
  await load();
  const id = await page.evaluate(() => window.__relay.startConversation('dana scully'));
  await settle();
  assert.equal(latest('conversations').find((c) => c.id === id).name, 'Dana Scully');
  await page.close();
});

test('a partial name never picks a contact', async () => {
  await load();
  const err = await page.evaluate(() => window.__relay.startConversation('Chris').then(() => null, (e) => e.message));
  assert.match(err, /No contact is named exactly “Chris”/);
  assert.equal(await page.evaluate(() => location.pathname), '/web/conversations/new');
  await page.close();
});

test('two contacts with the same name are refused', async () => {
  await load();
  const err = await page.evaluate(() => window.__relay.startConversation('Chris Evans').then(() => null, (e) => e.message));
  assert.match(err, /More than one contact is named/);
  await page.close();
});

test('a number reaches that number, even when Google files it under a contact', async () => {
  await load(undefined, () => { window.__fixtureNumberShowsContact = true; });
  const id = await page.evaluate(() => window.__relay.startConversation('+1 (555) 010-0002'));
  await settle();
  assert.equal(latest('conversations').find((c) => c.id === id).name, 'Chris Evans');
  await page.close();
});

test('a reaction menu left open on another message is closed, never used', async () => {
  await load();
  await page.evaluate(() => window.__relay.openConversation('101'));
  // A stale menu on m1 (as if an earlier attempt was interrupted).
  await page.evaluate(() => document.querySelector('[data-react="m1"]').click());
  assert.equal(await page.evaluate(() => document.querySelectorAll('mw-message-reactions-selector').length), 1);
  assert.equal(await page.evaluate(() => window.__relay.reactToMessage('101', 'm3', '👍')), true);
  await settle();
  const msgs = latest('thread').messages;
  assert.deepEqual(msgs.find((m) => m.id === 'm3').reactions.map((r) => r.emoji), ['👍']);
  assert.deepEqual(msgs.find((m) => m.id === 'm1').reactions, []);
  await page.close();
});

test('reacting stops if a stale menu won’t close', async () => {
  await load(undefined, () => { window.__fixtureEscapeIgnored = true; });
  await page.evaluate(() => window.__relay.openConversation('101'));
  await page.evaluate(() => document.querySelector('[data-react="m1"]').click());
  const err = await page.evaluate(() => window.__relay.reactToMessage('101', 'm3', '👍').then(() => null, (e) => e.message));
  assert.match(err, /Another menu is open/);
  await settle();
  assert.deepEqual(latest('thread').messages.find((m) => m.id === 'm1').reactions, []);
  await page.close();
});

test('a menu left open for another conversation is never used to delete', async () => {
  await load(undefined, () => { window.__fixtureEscapeIgnored = true; window.__fixtureNoConfirm = true; });
  await settle();
  // Grace's ⋮ menu is open (its "Move to trash" would delete Grace).
  await page.evaluate(() => document.querySelector('.more[data-id="202"]').click());
  await page.evaluate(() => window.__relay.deletePrepare('101'));
  const err = await page.evaluate(() => window.__relay.deleteOpen('101').then(() => null, (e) => e.message));
  assert.match(err, /Another menu or dialog is open/);
  await settle();
  assert.deepEqual(latest('conversations').map((c) => c.id).sort(), ['101', '202', '404']);
  await page.close();
});

test('a stale menu is closed first, then only the chosen conversation is deleted', async () => {
  await load(undefined, () => { window.__fixtureAriaControls = true; });
  await settle();
  await page.evaluate(() => document.querySelector('.more[data-id="202"]').click());
  await page.evaluate(() => window.__relay.deletePrepare('101'));
  const opened = await page.evaluate(() => window.__relay.deleteOpen('101'));
  assert.equal(opened.found, true);
  assert.equal(opened.menuOpen, true);
  assert.equal((await page.evaluate(() => window.__relay.deleteChoose('101'))).done, true);
  await settle();
  assert.deepEqual(latest('conversations').map((c) => c.id).sort(), ['202', '404']);
  await page.close();
});

test('deleteChoose refuses a conversation it was not started for', async () => {
  await load();
  await settle();
  await page.evaluate(() => window.__relay.deletePrepare('202'));
  await page.evaluate(() => window.__relay.deleteOpen('202'));
  const err = await page.evaluate(() => window.__relay.deleteChoose('101').then(() => null, (e) => e.message));
  assert.match(err, /lost track/);
  await settle();
  assert.equal(latest('conversations').length, 3);
  await page.close();
});

test('the ⋮ button is never handed out for a real click while it is invisible', async () => {
  await load();
  await settle();
  await page.evaluate(() => window.__relay.deletePrepare('202'));
  const opened = await page.evaluate(() => window.__relay.deleteOpen('202'));
  // The fixture's ⋮ is opacity 0 but has a size; a 0×0 one must give no point.
  await page.evaluate(() => { const b = document.querySelector('.more[data-id="404"]'); b.style.cssText = 'width:0;height:0;padding:0;border:0;overflow:hidden'; });
  await page.evaluate(() => window.__relay.deletePrepare('404'));
  const zero = await page.evaluate(() => window.__relay.deleteOpen('404').catch((e) => ({ error: e.message })));
  assert.equal(opened.found, true);
  assert.equal(zero.opener ?? null, null);
  await page.close();
});

test('a group whose header is shortened differently from its list name can still be sent to', async () => {
  await load();
  await page.evaluate(() => window.__relay.openConversation('101'));
  // Google's list says "Alice, Bob" but the header spells the group out differently.
  await page.evaluate(() => {
    window.__renameHeader = () => { const h = document.querySelector('mws-conversation-header h2'); if (h && location.pathname.endsWith('/404') && h.textContent !== 'Bob and Alice') h.textContent = 'Bob and Alice'; };
    new MutationObserver(() => window.__renameHeader()).observe(document.getElementById('main'), { childList: true, subtree: true });
  });
  await page.evaluate(() => window.__relay.sendMessage('404', 'Hello group', { expectedAttachments: 0 }));
  assert.equal((await lastMessage()).text, 'Hello group');
  const target = await page.evaluate(() => window.__relay.sendTarget('404', '', 0));
  assert.equal(target.ok, true);
  await page.close();
});

// ---------- Second review ----------

test('text with different capitals or lost line breaks is not accepted as the message', async () => {
  await load(undefined, () => { window.__fixtureRequiresTrusted = true; });
  await page.evaluate(() => window.__relay.sendMessage('101', 'Meet at 5\nBring the car', { trustedFallback: true, expectedAttachments: 0 }));
  assert.equal((await page.evaluate(() => window.__relay.sendTarget('101', 'Meet at 5\nBring the car', 0))).ok, true);
  await typeIntoGoogleBox('meet at 5\nBring the car');
  assert.equal((await page.evaluate(() => window.__relay.sendTarget('101', 'Meet at 5\nBring the car', 0))).problem, 'text');
  await typeIntoGoogleBox('Meet at 5 Bring the car');
  assert.equal((await page.evaluate(() => window.__relay.sendTarget('101', 'Meet at 5\nBring the car', 0))).problem, 'text');
  await page.close();
});

test('a multi-line message keeps its line breaks', async () => {
  await load(undefined, () => { window.__fixtureRequiresTrusted = true; });
  await page.evaluate(() => window.__relay.sendMessage('101', 'one\ntwo', { trustedFallback: true, expectedAttachments: 0 }));
  assert.equal((await page.evaluate(() => window.__relay.sendTarget('101', 'one\ntwo', 0))).ok, true);
  assert.equal(await page.evaluate(() => document.querySelector('[data-e2e-message-input-box]').innerText.trim()), 'one\ntwo');
  await page.close();
});

test('older messages loading at the top are not mistaken for a send', async () => {
  await load(undefined, () => { window.__fixtureRequiresTrusted = true; });
  const result = await page.evaluate(() => window.__relay.sendMessage('101', 'Not yet sent', { trustedFallback: true, expectedAttachments: 0 }));
  assert.equal(result.needsTrustedInput, true);
  await page.evaluate(() => {
    const first = document.querySelector('mws-message-wrapper');
    const old = document.createElement('mws-message-wrapper');
    old.setAttribute('msg-id', 'older1');
    old.setAttribute('is-outgoing', 'true');
    first.before(old);
  });
  const state = await page.evaluate(() => window.__relay.sendState());
  assert.equal(state.tail, result.tailBefore);
  assert.equal(await page.evaluate(() => window.__relay.loadOlder()), false); // not while sending
  await page.close();
});

test('a delete is not reported when the row comes back', async () => {
  await load(undefined, () => { window.__fixtureDeleteFlicker = true; });
  await settle();
  await page.evaluate(() => window.__relay.deletePrepare('202'));
  await page.evaluate(() => window.__relay.deleteOpen('202'));
  const result = await page.evaluate(() => window.__relay.deleteChoose('202'));
  assert.equal(result.done, false);
  assert.equal(result.unconfirmed, true);
  await page.close();
});

test('a slow attachment is attached once, not once per method', async () => {
  await load(undefined, () => { window.__fixtureSlowPaste = 3000; });
  const b64 = Buffer.from('big').toString('base64');
  await page.evaluate((b) => window.__relay.attachFiles('101', [{ name: 'big.bin', type: 'application/octet-stream', base64: b }]), b64);
  assert.deepEqual(await page.evaluate(() => window.__attached), ['big.bin:application/octet-stream:3']);
  assert.equal((await page.evaluate(() => window.__relay.sendState())).attachments, 1);
  await page.close();
});

test('no conversation list is reported while the page is not ready', async () => {
  await load();
  await settle();
  const before = events.filter((e) => e.type === 'conversations').length;
  await page.evaluate(() => document.body.insertAdjacentHTML('afterbegin', '<mw-authentication></mw-authentication>'));
  await page.evaluate(() => window.__relay.flush());
  await settle();
  const after = events.filter((e) => e.type === 'conversations');
  assert.equal(after.length, before);
  assert.equal(latest('conversations').length, 3);
  await page.close();
});

// ---------- Third review ----------

test('a number saved as a contact works when Google only offers its "Send to" row', async () => {
  await load(undefined, () => { window.__fixtureNumberShowsContact = true; window.__fixtureOnlySendToRow = true; });
  const id = await page.evaluate(() => window.__relay.startConversation('+1 555 010 0002'));
  await settle();
  assert.equal(latest('conversations').find((c) => c.id === id).name, 'Chris Evans');
  await page.close();
});

test('with contact rows listed, a different name in the header is still refused', async () => {
  await load(undefined, () => { window.__fixtureOpensOther = true; });
  const err = await page.evaluate(() => window.__relay.startConversation('+1 555 010 0002').then(() => null, (e) => e.message));
  assert.match(err, /different conversation/);
  await page.close();
});

test('a status change on your last message (no message ids) is not a send', async () => {
  await load(undefined, () => { window.__fixtureRequiresTrusted = true; });
  await page.evaluate(() => window.__relay.openConversation('101'));
  await page.evaluate(() => document.querySelectorAll('mws-message-wrapper').forEach((w) => w.removeAttribute('msg-id')));
  const before = await page.evaluate(() => window.__relay.sendState());
  await page.evaluate(() => {
    const status = document.querySelector('mws-message-wrapper[is-outgoing="true"] mws-message-status');
    if (status) status.textContent = '2:41 PM · Delivered';
    const last = [...document.querySelectorAll('mws-message-wrapper')].at(-1);
    const s = document.createElement('mws-message-status');
    s.textContent = 'Read';
    last.appendChild(s);
  });
  const after = await page.evaluate(() => window.__relay.sendState());
  assert.equal(after.tail, before.tail);
  await page.close();
});

// ---------- Fourth review ----------

test('older messages appearing do not change the newest-message key (no message ids)', async () => {
  await load();
  await page.evaluate(() => window.__relay.openConversation('101'));
  await page.evaluate(() => document.querySelectorAll('mws-message-wrapper').forEach((w) => w.removeAttribute('msg-id')));
  const before = await page.evaluate(() => window.__relay.sendState());
  await page.evaluate(() => {
    const first = document.querySelector('mws-message-wrapper');
    for (let i = 0; i < 3; i++) first.before(first.cloneNode(true));
  });
  assert.equal((await page.evaluate(() => window.__relay.sendState())).tail, before.tail);
  await page.close();
});

test('an attachment whose preview isn’t recognised still counts as files present', async () => {
  await load();
  const b64 = Buffer.from('hi').toString('base64');
  await page.evaluate((b) => window.__relay.attachFiles('101', [{ name: 'a.txt', type: 'text/plain', base64: b }]), b64);
  // Google draws the preview in a way Relay doesn't recognise: no previews counted, Send still on.
  await page.evaluate(() => document.querySelector('.previews').innerHTML = '');
  const state = await page.evaluate(() => window.__relay.sendState());
  assert.equal(state.attachments, 0);
  assert.equal(state.filesPresent, true);
  await page.evaluate(() => window.__relay.removeAttachments('101'));
  await page.close();
});

test('an empty box reports no files present', async () => {
  await load();
  await page.evaluate(() => window.__relay.openConversation('101'));
  assert.equal((await page.evaluate(() => window.__relay.sendState())).filesPresent, false);
  await page.close();
});

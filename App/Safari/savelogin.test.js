// Saving a sign-in from its page (#204): when the panel shows, when the password box is read, and what is sent.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');

const SCRIPT = fs.readFileSync(path.join(__dirname, 'Resources/savelogin.js'), 'utf8');
const BACKGROUND = fs.readFileSync(path.join(__dirname, 'Resources/background.js'), 'utf8');
const VALUE = 'fixture-password-value';
const flush = async () => { for (let i = 0; i < 5; i++) await new Promise(setImmediate); };
const plain = x => JSON.parse(JSON.stringify(x));

function run({ answers = {}, passwords = 1, password = VALUE, top = true, busy = false, left = 0, boxed = true, text = '', path: pathname = '/login' } = {}) {
  const messages = [], hosts = [], listeners = {}, state = { reads: 0, form: true, password };
  let tick;
  const box = (type, extra) => Object.assign({ type, autocomplete: '', disabled: false, getClientRects: () => [1], getBoundingClientRect: () => ({ left, right: left + 200, top: 100, bottom: 130 }) }, extra);
  const user = box('text', { value: 'me@example.com', autocomplete: 'username' });
  const near = { innerText: text, parentElement: null };
  const passes = Array.from({ length: passwords }, () => Object.defineProperty(box('password', { parentElement: near }), 'value', { get() { state.reads++; return state.password; } }));
  const element = () => ({ value: '', textContent: '', hidden: false, disabled: false, on: {}, addEventListener(n, f) { this.on[n] = f; }, focus() { this.focused = true; } });
  const window = {
    addEventListener(n, f) { listeners[n] = f; },
    PistachioSignIn: { busy: () => busy, step: () => state.form ? { kind: 'password', pass: passes[0], user: boxed ? user : null } : { kind: 'none' } },
    PistachioPanel: {
      addStyle() {}, addMark() {},
      host() {
        const els = {};
        const h = { style: {}, removed: false, remove() { this.removed = true; },
                    getBoundingClientRect: () => ({ left: 600, right: 950, top: 16, bottom: 280 }),
                    attachShadow(o) { h.mode = o.mode; return { getElementById: id => els[id] || (els[id] = element()) }; } };
        h.els = els;
        hosts.push(h);
        return h;
      }
    }
  };
  window.top = top ? window : {};
  vm.runInNewContext(SCRIPT, {
    window, location: { host: 'github.com', pathname }, Array, Promise, Date,
    document: { hidden: false, querySelectorAll: () => state.form ? [...(boxed ? [user] : []), ...passes] : [], addEventListener(n, f) { listeners[n] = f; } },
    browser: { runtime: { sendMessage(m) { messages.push({ ...m }); return Promise.resolve(answers[m.op]); } } },
    setInterval(f) { tick = f; }
  });
  const card = () => hosts.filter(h => !h.removed).at(-1);
  return { messages, state, user, pass: passes[0], card, tick: () => tick(), listeners,
           click: (id, isTrusted = true) => card().els[id].on.click({ isTrusted }) };
}
const SAVE = { ok: true, offer: 'save', id: 'GITHUB_LOGIN', username: '' };

test('silent, with the password box unread, unless the app says to offer', async () => {
  const r = run({ answers: { 'login-offer': { ok: true } } });
  await flush(); r.tick(); await flush();
  assert.equal(r.card(), undefined);
  assert.equal(r.state.reads, 0);
  assert.deepEqual(plain(r.messages), [{ op: 'login-offer' }], 'one question per form, with nothing from the page in it');
});

test('never in a frame, on a form with several password boxes, or during an agent\'s sign-in', async () => {
  for (const options of [{ top: false }, { passwords: 2 }, { busy: true }]) {
    const r = run({ answers: { 'login-offer': SAVE }, ...options });
    await flush();
    assert.equal(r.messages.length, 0, JSON.stringify(options));
  }
});

test('Save reads the password box once and sends it; a page\'s own click does nothing', async () => {
  const r = run({ answers: { 'login-offer': SAVE, 'login-save': { ok: true, id: 'GITHUB_LOGIN' } } });
  await flush();
  r.tick();
  assert.equal(r.card().mode, 'closed');
  assert.equal(r.card().els['lk-user'].value, 'me@example.com');
  assert.equal(r.state.reads, 0, 'showing the panel reads nothing');
  r.click('lk-save', false);
  assert.equal(r.state.reads, 0);
  r.click('lk-save');
  await flush();
  assert.equal(r.state.reads, 1);
  assert.deepEqual(plain(r.messages.at(-1)), { op: 'login-save', id: 'GITHUB_LOGIN', username: 'me@example.com', password: VALUE, update: false, whole: true });
  assert.equal(r.card().els['lk-heading'].textContent, 'Saved to Pistachio');
  assert.ok(!JSON.stringify(Object.values(r.card().els)).includes(VALUE));
});

test('a refusal can be tried again', async () => {
  const r = run({ answers: { 'login-offer': SAVE, 'login-save': { ok: false, error: 'change to GITHUB_LOGIN was not approved' } } });
  await flush();
  r.click('lk-save');
  await flush();
  assert.match(r.card().els['lk-status'].textContent, /not approved/);
  assert.equal(r.card().els['lk-save'].disabled, false);
});

test('Save before filling: sent once, as Passwords fills the form and before the page goes', async () => {
  const r = run({ password: '', answers: { 'login-offer': SAVE, 'login-save': { ok: true, id: 'GITHUB_LOGIN' } } });
  r.user.value = '';
  await flush();
  r.state.password = VALUE;
  r.listeners.input({ target: r.pass });
  assert.equal(r.messages.length, 1, 'nothing is sent unless Save was pressed');
  r.state.password = '';
  r.click('lk-save');
  assert.match(r.card().els['lk-status'].textContent, /Ready/);
  r.state.password = VALUE;
  r.listeners.input({ target: r.pass });
  assert.equal(r.messages.length, 1, 'waits for the user name when the password is filled first');
  r.user.value = 'me@example.com';
  r.listeners.input({ target: r.user });
  assert.deepEqual(plain(r.messages.at(-1)), { op: 'login-save', id: 'GITHUB_LOGIN', username: 'me@example.com', password: VALUE, update: false, whole: true });
  r.listeners.submit({}); r.listeners.pagehide({});
  assert.equal(r.messages.length, 2, 'once');
});

test('Save before typing: waits for you to finish', async () => {
  for (const finish of [r => r.listeners.submit({}), r => r.listeners.pagehide({}),
                        r => r.listeners.keydown({ key: 'Enter', target: r.pass }),
                        r => r.listeners.click({ target: { closest: () => ({ textContent: ' Sign in ' }) } })]) {
    const r = run({ password: '', answers: { 'login-offer': SAVE, 'login-save': { ok: true, id: 'GITHUB_LOGIN' } } });
    await flush();
    r.click('lk-save');
    for (let i = 1; i <= VALUE.length; i++) { r.state.password = VALUE.slice(0, i); r.listeners.input({ target: r.pass }); }
    r.listeners.click({ target: { closest: () => ({ textContent: 'Show password' }) } });
    assert.equal(r.messages.length, 1);
    finish(r);
    assert.equal(r.messages.at(-1).password, VALUE);
    assert.equal(r.messages.length, 2);
  }
  const pasted = run({ password: '', answers: { 'login-offer': SAVE, 'login-save': { ok: true, id: 'GITHUB_LOGIN' } } });
  pasted.user.value = '';
  await flush();
  pasted.click('lk-save');
  pasted.state.password = VALUE;
  pasted.listeners.input({ target: pasted.pass });
  for (const typed of ['m', 'me']) { pasted.user.value = typed; pasted.listeners.input({ target: pasted.user }); }
  assert.equal(pasted.messages.length, 1, 'a user name being typed isn\'t finished either');
  pasted.listeners.submit({});
  assert.equal(pasted.messages.at(-1).username, 'me');

  const no = run({ password: '', answers: { 'login-offer': SAVE } });
  await flush();
  no.click('lk-save'); no.click('lk-no');
  no.state.password = VALUE;
  no.listeners.input({ target: no.pass }); no.listeners.submit({});
  assert.deepEqual(no.messages.map(m => m.op), ['login-offer', 'login-decline'], 'Not now ends the wait');
});

test('a remembered account: its address is filled in when shown in full, and asked for when masked', async () => {
  const answers = { 'login-offer': SAVE, 'login-save': { ok: true, id: 'GITHUB_LOGIN' } };
  const full = run({ answers, boxed: false, text: 'Welcome back\nMe\nme@example.com\nPassword\nhelp@github.com' });
  await flush();
  assert.equal(full.card().els['lk-user'].value, 'me@example.com');
  full.click('lk-save');
  await flush();
  assert.equal(full.messages.at(-1).username, 'me@example.com');
  assert.equal(full.messages.at(-1).whole, true, 'the sign-in page itself is kept');

  const masked = run({ answers, boxed: false, text: 'Welcome back\nm*****@example.com' });
  await flush();
  const user = masked.card().els['lk-user'];
  assert.deepEqual([user.value, user.placeholder], ['', 'm*****@example.com']);
  assert.match(masked.card().els['lk-status'].textContent, /hides part of your user name/);
  masked.click('lk-save');
  assert.equal(masked.state.reads, 0, 'no password is read without a user name');
  assert.equal(user.focused, true);
  user.value = 'me@example.com'; user.on.input(); masked.tick();
  masked.click('lk-save');
  await flush();
  assert.equal(masked.messages.at(-1).username, 'me@example.com');

  const two = run({ answers, boxed: false, text: 'a@example.com b@example.com' });
  await flush();
  assert.equal(two.card().els['lk-user'].value, '', 'no guess between two');

  const second = run({ answers, boxed: false, text: 'me@example.com', path: '/challenge/pwd' });
  await flush();
  second.click('lk-save');
  await flush();
  assert.equal(second.messages.at(-1).whole, false, 'a later page of a sign-in can\'t be opened by itself');
});

test('the panel moves to the bottom when it would cover the form', async () => {
  for (const [left, top, bottom] of [[0, '16px', undefined], [550, 'auto', '16px']]) {
    const r = run({ left, answers: { 'login-offer': SAVE } });
    await flush();
    assert.deepEqual([r.card().style.top, r.card().style.bottom, r.card().style.visibility], [top, bottom, 'visible']);
  }
});

test('Not now and Never close it for this page; the form leaving closes it too', async () => {
  for (const [id, never] of [['lk-no', false], ['lk-never', true]]) {
    const r = run({ answers: { 'login-offer': SAVE } });
    await flush();
    r.click(id);
    assert.equal(r.card(), undefined);
    assert.deepEqual(plain(r.messages.at(-1)), { op: 'login-decline', never });
    r.state.form = false; r.tick(); r.state.form = true; r.tick();
    await flush();
    assert.equal(r.card(), undefined);
  }
  const r = run({ answers: { 'login-offer': SAVE } });
  await flush();
  r.state.form = false;
  r.tick();
  assert.equal(r.card(), undefined);
});

test('an update names the saved login and keeps its name', async () => {
  const r = run({ answers: { 'login-offer': { ok: true, offer: 'update', id: 'GH', username: 'me@example.com' }, 'login-save': { ok: true, id: 'GH' } } });
  await flush();
  assert.equal(r.card().els['lk-name-row'].hidden, true);
  assert.match(r.card().els['lk-what'].textContent, /refused the password saved as GH \(me@example.com\)/);
  r.click('lk-save');
  await flush();
  assert.equal(r.messages.at(-1).update, true);
  assert.equal(r.messages.at(-1).id, 'GH');
});

test('the background passes it on from the page itself over https, with the address it sees and no query', async () => {
  let incoming;
  const native = [];
  const listen = { addListener() {} };
  vm.runInNewContext(BACKGROUND, { URL, Promise, Object, Map, browser: {
    runtime: { onMessage: { addListener(f) { incoming = f; } }, onInstalled: listen, onStartup: listen,
               sendNativeMessage(app, m) { native.push(m); return Promise.resolve({ ok: true }); }, connectNative: () => ({ onMessage: listen, postMessage() {} }) },
    tabs: { query: () => Promise.resolve([]), onRemoved: listen }, action: { setBadgeText() {}, setTitle() {} }
  } });
  await flush();
  native.length = 0;
  const tab = { id: 1, url: 'https://github.com/login?return_to=secret#x' };
  const save = { op: 'login-save', id: 'GH', username: 'me', password: VALUE, whole: true, url: 'https://evil.example', page: 'https://evil.example' };
  await incoming(save, { tab, frameId: 0 });
  await incoming({ ...save, whole: false }, { tab, frameId: 0 });
  assert.deepEqual(native.map(m => [m.url, m.page]), [['https://github.com/login', 'https://github.com'], ['https://github.com/', 'https://github.com']]);
  assert.equal(incoming(save, { tab, frameId: 3 }), undefined);
  assert.equal(incoming(save, { tab: { ...tab, incognito: true }, frameId: 0 }), undefined);
  assert.equal(incoming(save, { tab: { id: 1, url: 'http://github.com/login' }, frameId: 0 }), undefined);
  assert.equal(incoming({ op: 'login-other' }, { tab, frameId: 0 }), undefined);
  assert.equal(native.length, 2);
});

// Agent sign-in (#202) in the extension: the page script's step classification and flow, and the background script's
// choice of tab and its checks. Small DOM fixtures; no real browser, pages or credentials.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');

const PAGE = fs.readFileSync(path.join(__dirname, 'Resources/signin.js'), 'utf8');
const BACKGROUND = fs.readFileSync(path.join(__dirname, 'Resources/background.js'), 'utf8');
const VALUE = 'fixture-password-value';

// A page: inputs in document order, plus links, frames and error boxes.
function page({ inputs = [], links = [], frames = [], errors = [] } = {}) {
  const form = { submitted: 0, requestSubmit() { this.submitted++; }, querySelector() { return null; } };
  const els = inputs.map((p, i) => {
    const el = Object.assign({
      type: 'text', name: '', id: '', autocomplete: '', placeholder: '', disabled: false, readOnly: false, shown: true,
      form, set: [], style: {}, events: [],
      getClientRects() { return { length: this.shown ? 1 : 0 }; }, getAttribute() { return null; },
      compareDocumentPosition(other) { return els.indexOf(other) < i ? 2 : 4; },
      dispatchEvent(e) { this.events.push(e.type); }
    }, p);
    // A password box's value is never read.
    if (el.type === 'password') Object.defineProperty(el, 'value', { get() { throw new Error('read a password field'); } });
    return el;
  });
  const shownBox = list => list.map(x => Object.assign({ getClientRects() { return { length: x.shown === false ? 0 : 1 }; }, getAttribute: () => x.href || null }, x));
  const doc = {
    form, inputs: els, referrer: 'https://github.com/',
    querySelectorAll(selector) {
      if (selector === 'input') return els;
      if (selector === 'iframe') return shownBox(frames);
      if (selector === 'a, button') return shownBox(links);
      return shownBox(errors);
    },
    querySelector() { return null; },
    contains() { return true; },
    body: {
      children: [],
      appendChild(c) { this.children.push(c); c.parentNode = this; },
      removeChild(c) { this.children.splice(this.children.indexOf(c), 1); c.parentNode = null; }
    },
    createElement(tag) {
      return {
        tag, attrs: {}, children: [], textContent: '',
        setAttribute(k, v) { this.attrs[k] = v; },
        appendChild(c) { this.children.push(c); },
        attachShadow(o) { this.shadow = { mode: o.mode, children: [], appendChild(c) { this.children.push(c); } }; return this.shadow; }
      };
    }
  };
  return doc;
}

function runPage(doc, { top = true, messages = [], answer = () => undefined, url = 'https://github.com/login', loaded = 0, fetch } = {}) {
  let listener;
  const timers = [];
  const window = { addEventListener() {} };
  window.top = top ? window : {};
  class HTMLInputElement {}
  Object.defineProperty(HTMLInputElement.prototype, 'value', { set(v) { this.set.push(v); } });
  const browser = {
    runtime: {
      sendMessage(m) { messages.push(m); return Promise.resolve(answer(m)); },
      onMessage: { addListener(fn) { listener = fn; } }
    }
  };
  const context = { window, document: doc, location: new URL(url), URL, browser, HTMLInputElement, Event: class { constructor(type) { this.type = type; } },
                    setInterval: fn => { timers.push(fn); return timers.length; }, clearInterval(n) { timers[n - 1] = null; },
                    performance: { timeOrigin: loaded }, Promise, Object, Array, fetch: fetch || (() => Promise.reject(new Error('offline'))) };
  vm.runInNewContext(PAGE, context);
  const tick = () => timers.slice().forEach(fn => fn && fn());
  const go = to => { context.location = new URL(to); };
  return { go, api: window.PistachioSignIn, listener: () => listener, messages, tick };
}

const plain = x => JSON.parse(JSON.stringify(x));
const lastReport = r => r.messages.filter(m => m.op === 'sign-in-report').at(-1);
const flush = async () => { for (let i = 0; i < 10; i++) await new Promise(setImmediate); };

test('steps: a password with its user name box, a user name alone, a code, a check, nothing', () => {
  const { api } = runPage(page());
  const login = page({ inputs: [{ type: 'search', name: 'q' }, { type: 'email', autocomplete: 'username' }, { type: 'password' }] });
  const s = api.step(login);
  assert.equal(s.kind, 'password');
  assert.equal(s.user, login.inputs[1]);
  assert.equal(api.step(page({ inputs: [{ type: 'text', name: 'login' }, { type: 'password', shown: false }] })).kind, 'username', 'hidden password boxes are ignored');
  assert.equal(api.step(page({ inputs: [{ type: 'text', autocomplete: 'one-time-code' }] })).kind, 'code');
  assert.equal(api.step(page({ inputs: [{ type: 'tel', name: 'otp' }] })).kind, 'code');
  assert.equal(api.step(page({ frames: [{ src: 'https://www.google.com/recaptcha/api2/anchor' }] })).kind, 'captcha');
  assert.equal(api.step(page({ inputs: [{ type: 'search', name: 'q' }] })).kind, 'none', 'a search box is not a sign-in');
});

test('signed-in signs and the site\'s error text', () => {
  const { api } = runPage(page());
  assert.equal(api.signedIn(page({ links: [{ textContent: 'Sign out' }] })), true);
  assert.equal(api.signedIn(page({ links: [{ textContent: 'Docs', href: '/logout' }] })), true);
  assert.equal(api.signedIn(page({ links: [{ textContent: 'Sign in' }] })), false);
  assert.equal(api.rejection(page({ errors: [{ textContent: 'hidden', shown: false }, { textContent: '  Incorrect username\n or password. ' }] })),
               'Incorrect username or password.');
  assert.equal(api.rejection(page()), null);
});

test('frames never sign in', () => {
  const r = runPage(page(), { top: false });
  assert.equal(r.api, undefined);
  assert.equal(r.messages.length, 0);
});

test('a run fills the user name and password from the app, marks them, reports, then submits', async () => {
  const doc = page({ inputs: [{ type: 'email', autocomplete: 'username' }, { type: 'password' }] });
  const r = runPage(doc, { answer: m => m.op === 'sign-in-fill' ? { ok: true, value: m.field === 'password' ? VALUE : 'me@example.com' }
                                     : m.op === 'sign-in-report' ? { ok: true, status: 'in_progress' } : null });
  await flush();
  assert.deepEqual(r.messages.map(m => m.op), ['sign-in-here', 'sign-in-poke', 'autofill'],
                   'a sign-in form pokes the background and asks for a fill grant');
  r.listener()({ op: 'sign-in-run', id: 'abc', submit: true });
  await flush();
  const ops = r.messages.slice(3).map(m => m.op + (m.field ? ':' + m.field : '') + (m.status ? ':' + m.status : ''));
  assert.deepEqual(ops, ['sign-in-fill:username', 'sign-in-fill:password', 'sign-in-report:in_progress']);
  assert.ok(r.messages.slice(3).every(m => m.id === 'abc'));
  assert.deepEqual(doc.inputs[0].set, ['me@example.com']);
  assert.deepEqual(doc.inputs[1].set, [VALUE]);
  assert.ok(doc.inputs[1].events.includes('input') && doc.inputs[1].style.outline);
  assert.equal(doc.form.submitted, 1);
  assert.ok(!JSON.stringify(r.messages).includes(VALUE), 'no value goes back');
});

test('without submit the person submits; a code page needs them; a refused fill stops', async () => {
  const quiet = page({ inputs: [{ type: 'password' }] });
  let r = runPage(quiet, { answer: m => m.op === 'sign-in-fill' ? { ok: true, value: VALUE } : null });
  r.listener()({ op: 'sign-in-run', id: 'a', submit: false });
  await flush();
  assert.equal(lastReport(r).reason, 'submit');
  assert.equal(quiet.form.submitted, 0);

  r = runPage(page({ inputs: [{ type: 'text', autocomplete: 'one-time-code' }] }));
  r.listener()({ op: 'sign-in-run', id: 'b' });
  await flush();
  assert.equal(lastReport(r).status, 'needs_you');
  assert.equal(lastReport(r).reason, 'code');

  const refused = page({ inputs: [{ type: 'password' }] });
  r = runPage(refused, { answer: m => m.op === 'sign-in-fill' ? { ok: false, error: 'ended' } : null });
  r.listener()({ op: 'sign-in-run', id: 'c' });
  await flush();
  assert.equal(r.messages.filter(m => m.op === 'sign-in-report').length, 0);
  assert.equal(refused.form.submitted, 0);
});

test('a page loaded during a sign-in carries on; with no form after a step it is signed in', async () => {
  const r = runPage(page({ links: [{ textContent: 'Dashboard' }] }), { answer: m => m.op === 'sign-in-here' ? { id: 'z', submit: true, steps: 2 } : { ok: true } });
  await flush();
  assert.equal(lastReport(r), undefined, 'one empty look is not signed in');
  for (let i = 0; i < 10; i++) r.tick();
  await flush();
  assert.equal(r.messages.at(-1).op, 'sign-in-report');
  assert.equal(r.messages.at(-1).status, 'signed_in');
  const before = runPage(page({ links: [{ textContent: 'Log out' }] }));
  before.listener()({ op: 'sign-in-run', id: 'y' });
  await flush();
  assert.equal(before.messages.at(-1).status, 'already_signed_in');
});

test('at a code step the page points at it without filling it, keeps watching, and says signed_in when it moves on', async () => {
  const doc = page({ inputs: [{ type: 'text', autocomplete: 'one-time-code' }] });
  const r = runPage(doc, { answer: m => m.op === 'sign-in-report' ? { ok: true, status: m.status, waiting: m.status === 'needs_you' } : null });
  r.listener()({ op: 'sign-in-run', id: 'w' });
  await flush();
  assert.equal(lastReport(r).status, 'needs_you');
  assert.equal(lastReport(r).reason, 'code');
  assert.equal(doc.body.children.length, 1, 'a banner of its own');
  const banner = doc.body.children[0];
  assert.equal(banner.shadow.mode, 'closed');
  assert.match(banner.shadow.children[0].textContent, /Passwords can fill this code/);
  assert.equal(banner.shadow.children[0].attrs.role, 'status');
  assert.deepEqual(doc.inputs[0].set, [], 'the code is never filled');
  r.tick();
  await flush();
  assert.equal(r.messages.filter(m => m.op === 'sign-in-report').length, 1, 'still on the code page: nothing new');
  const code = doc.inputs.splice(0);
  r.tick();
  doc.inputs.push(...code);   // empty for a moment, then the code is asked for again
  r.tick();
  await flush();
  assert.equal(lastReport(r).status, 'needs_you');
  doc.inputs.splice(0);   // the person entered the code and the page moved on
  for (let i = 0; i < 3; i++) r.tick();
  await flush();
  assert.equal(lastReport(r).status, 'signed_in');
  assert.equal(doc.body.children.length, 0, 'the banner goes');
});

test('when the app has stopped waiting, the page stops too', async () => {
  const doc = page({ frames: [{ src: 'https://challenges.cloudflare.com/turnstile' }] });
  const r = runPage(doc, { answer: m => m.op === 'sign-in-report' ? { ok: true, status: 'needs_you', waiting: false } : null });
  r.listener()({ op: 'sign-in-run', id: 'v' });
  await flush();
  assert.equal(lastReport(r).reason, 'captcha');
  assert.equal(doc.body.children.length, 0);
  r.tick();
  await flush();
  assert.equal(r.messages.filter(m => m.op === 'sign-in-report').length, 1);
});

const login = () => page({ inputs: [{ type: 'email', autocomplete: 'username' }, { type: 'password' }] });
const appears = (doc, from) => doc.inputs.push(...from.inputs);
const count = (r, op) => r.messages.filter(m => m.op === op).length;

test('a form drawn after the page loads wakes the background and asks for a fill grant, once each', async () => {
  const doc = page(), late = login();
  const r = runPage(doc, { answer: m => m.op === 'autofill' ? { ok: true, username: 'me@example.com', password: VALUE } : null });
  await flush();
  r.tick();
  await flush();
  assert.deepEqual([count(r, 'sign-in-poke'), count(r, 'autofill')], [0, 0], 'nothing while there is no form');
  appears(doc, late);
  doc.hidden = true;
  r.tick();
  await flush();
  assert.equal(count(r, 'sign-in-poke'), 0, 'a hidden page waits');
  doc.hidden = false;
  for (let i = 0; i < 5; i++) { r.tick(); await flush(); }
  assert.deepEqual([count(r, 'sign-in-poke'), count(r, 'autofill')], [1, 1], 'not again while the form stays');
  assert.deepEqual(late.inputs[1].set, [VALUE]);
  assert.equal(late.form.submitted, 0);
  doc.inputs.splice(0);
  r.tick();
  appears(doc, login());
  r.tick();
  await flush();
  assert.deepEqual([count(r, 'sign-in-poke'), count(r, 'autofill')], [2, 1], 'a form that comes back wakes, but fills only once per page');
});

const signingIn = m => m.op === 'sign-in-here' ? { id: 'z', submit: true, steps: 1 }
  : m.op === 'sign-in-fill' ? { ok: true, value: VALUE }
  : m.op === 'sign-in-report' ? { ok: true, status: m.status, waiting: m.status === 'needs_you' } : null;

test('a sign-in page that draws its form late is filled, and is never called signed in while it is empty', async () => {
  let doc = page(), r = runPage(doc, { answer: signingIn });
  await flush();
  for (let i = 0; i < 5; i++) r.tick();
  await flush();
  assert.equal(lastReport(r), undefined, 'still drawing');
  let late = login();
  appears(doc, late);
  r.tick();
  await flush();
  assert.equal(late.form.submitted, 1);
  assert.equal(count(r, 'autofill'), 0);

  doc = page();
  r = runPage(doc, { answer: signingIn });
  await flush();
  for (let i = 0; i < 30; i++) { r.tick(); await flush(); }
  assert.deepEqual(r.messages.filter(m => m.op === 'sign-in-report').map(m => [m.status, m.reason]), [['needs_you', 'unknown_step']]);
  late = login();
  appears(doc, late);
  r.tick();
  await flush();
  assert.equal(late.form.submitted, 1, 'even after it asked the person');
  assert.equal(doc.body.children.length, 0, 'the banner goes');
});

test('an empty moment between steps is not signed in', async () => {
  const doc = login(), r = runPage(doc, { answer: m => m.op === 'sign-in-here' ? null : signingIn(m) });
  r.listener()({ op: 'sign-in-run', id: 'q', submit: true });
  await flush();
  doc.inputs.splice(0);
  r.tick();
  r.tick();
  appears(doc, page({ inputs: [{ type: 'text', autocomplete: 'one-time-code' }] }));
  r.tick();
  await flush();
  assert.equal(lastReport(r).reason, 'code');
  assert.ok(!r.messages.some(m => m.status === 'signed_in'));
});

function runBackground({ tabs = [], claim = { ok: true, assigned: true }, next = [], seen = { form: true, signedIn: false } } = {}) {
  let incoming, port;
  const native = [], toTabs = [], created = [], updated = [], focused = [];
  const browser = {
    runtime: {
      onMessage: { addListener(fn) { incoming = fn; } }, onInstalled: { addListener() {} }, onStartup: { addListener() {} },
      sendNativeMessage(app, m) {
        native.push(m);
        if (m.op === 'sign-in-claim') return Promise.resolve(claim);
        if (m.op === 'sign-in-report') return Promise.resolve({ ok: true, status: m.status, waiting: m.status === 'needs_you' && m.reason !== 'unknown_step' });
        if (m.op === 'fill') return Promise.resolve({ ok: true, value: VALUE });
        return Promise.resolve({ ok: true, pending: next.splice(0) });
      },
      connectNative() {
        port = { listeners: [], posted: [], onMessage: { addListener(fn) { port.listeners.push(fn); } }, postMessage(m) { port.posted.push(m); } };
        return port;
      }
    },
    tabs: {
      query: () => Promise.resolve(tabs),
      sendMessage(id, m) { toTabs.push({ id, m }); return Promise.resolve(m.op === 'sign-in-probe' ? seen : true); },
      create(o) { created.push(o); return Promise.resolve({ id: 99 }); },
      update(id, o) { updated.push([id, o]); return Promise.resolve({ id, windowId: 7 }); },
      onRemoved: { addListener() {} }
    },
    windows: { update(id, o) { focused.push([id, o]); return Promise.resolve({}); } },
    action: { setBadgeText() {}, setTitle() {} }
  };
  vm.runInNewContext(BACKGROUND, { browser, URL, Promise, Object, Map });
  return { send: (m, tab, frameId = 0) => incoming(m, { tab, frameId }), native, toTabs, created, updated, focused, port: () => port };
}

const OFFER = { id: 'abc', host: 'github.com', url: 'https://github.com/login', submit: true };

test('the background listens on its port and asks for sign-ins when a sign-in form pokes it', async () => {
  const b = runBackground();
  assert.deepEqual(plain(b.port().posted), [{ op: 'sign-in-listen' }]);
  await flush();
  b.native.length = 0;
  b.send({ op: 'sign-in-poke' }, { id: 3, url: 'https://github.com/login' });
  await flush();
  assert.deepEqual(plain(b.native), [{ op: 'sign-in-next', wait: 0 }]);
});

test('offers: the best tab is claimed with what it shows, then told to run; other tabs and frames are refused', async () => {
  const b = runBackground({ tabs: [
    { id: 1, url: 'https://github.com.evil.example/login', active: true },
    { id: 2, url: 'https://github.com/login', active: false, lastAccessed: 50 },
    { id: 3, url: 'https://gist.github.com/', active: true, lastAccessed: 10 },
    { id: 4, url: 'http://github.com/', active: true }
  ] });
  b.port().listeners[0]({ ok: true, pending: [OFFER] });
  await flush();
  const claim = b.native.find(m => m.op === 'sign-in-claim');
  assert.equal(claim.id, 'abc');
  assert.deepEqual(plain(claim.tab), { active: true, form: true, signedIn: false, lastUsed: 0.01 }, 'the active tab on the site (a subdomain), not http or a look-alike');
  assert.deepEqual(b.toTabs.map(t => [t.id, t.m.op]), [[3, 'sign-in-probe'], [3, 'sign-in-run']]);

  const tab = { id: 3, url: 'https://gist.github.com/x' };
  assert.equal((await b.send({ op: 'sign-in-fill', id: 'abc', field: 'password' }, { id: 2, url: 'https://github.com/login' })).ok, false, 'another tab can\'t fill for it');
  assert.equal(b.send({ op: 'sign-in-fill', id: 'abc', field: 'password' }, tab, 1), undefined, 'nor a frame');
  assert.equal((await b.send({ op: 'sign-in-fill', id: 'other', field: 'password' }, tab)).ok, false, 'nor for another sign-in');
  assert.equal((await b.send({ op: 'sign-in-fill', id: 'abc', field: 'password' }, tab)).value, VALUE);
  assert.deepEqual(plain(b.native.at(-1)), { op: 'fill', signIn: 'abc', field: 'password', page: 'https://gist.github.com' }, 'the origin comes from the browser');
  await b.send({ op: 'sign-in-report', id: 'abc', status: 'signed_in' }, tab);
  assert.equal((await b.send({ op: 'sign-in-fill', id: 'abc', field: 'password' }, tab)).ok, false, 'over once it has ended');
});

test('with no tab on the site the background opens the sign-in page, which picks the sign-in up', async () => {
  const b = runBackground({ tabs: [{ id: 5, url: 'https://example.com/', active: true }], next: [OFFER],
                            claim: { ok: true, assigned: true, open: 'https://github.com/login' } });
  await flush();
  const claim = b.native.find(m => m.op === 'sign-in-claim');
  assert.equal(claim.tab, null, 'no tab on the site');
  assert.deepEqual(plain(b.created), [{ url: 'https://github.com/login', active: true }]);
  assert.deepEqual(plain(await b.send({ op: 'sign-in-here' }, { id: 99, url: 'https://github.com/login' })), { id: 'abc', submit: true, steps: 1, opened: 'https://github.com/login' });
  assert.equal(await b.send({ op: 'sign-in-here' }, { id: 5, url: 'https://example.com/' }), null);
});

test('a tab on the site with no form is left alone, and the sign-in page is opened', async () => {
  const b = runBackground({ tabs: [{ id: 5, url: 'https://github.com/', active: true }], next: [OFFER], seen: { form: false, signedIn: false },
                            claim: { ok: true, assigned: true, open: 'https://github.com/login' } });
  await flush();
  const { form, signedIn } = b.native.find(m => m.op === 'sign-in-claim').tab;
  assert.deepEqual([form, signedIn], [false, false]);
  assert.deepEqual(plain(b.created), [{ url: 'https://github.com/login', active: true }]);
  assert.ok(!b.toTabs.some(t => t.m.op === 'sign-in-run'), 'the open tab is not told to sign in');
  assert.equal(await b.send({ op: 'sign-in-here' }, { id: 5, url: 'https://github.com/' }), null);
  assert.equal((await b.send({ op: 'sign-in-here' }, { id: 99, url: 'https://github.com/login' })).id, 'abc');
});

test('a browser not chosen does nothing; too many pages in one sign-in hand it to the person', async () => {
  const notMine = runBackground({ tabs: [{ id: 2, url: 'https://github.com/login', active: true }], next: [OFFER], claim: { ok: true, assigned: false } });
  await flush();
  assert.deepEqual(notMine.toTabs.map(t => t.m.op), ['sign-in-probe']);

  const b = runBackground({ tabs: [{ id: 2, url: 'https://github.com/login', active: true }], next: [OFFER] });
  await flush();
  const tab = { id: 2, url: 'https://github.com/login' };
  for (let step = 2; step <= 5; step++) assert.equal((await b.send({ op: 'sign-in-here' }, tab)).steps, step);
  assert.equal(await b.send({ op: 'sign-in-here' }, tab), null);
  assert.deepEqual(plain(b.native.at(-1)), { op: 'sign-in-report', id: 'abc', status: 'needs_you', reason: 'unknown_step' });
});

test('waiting for the person: pages don\'t count against the limit, and the notification brings the tab forward', async () => {
  const b = runBackground({ tabs: [{ id: 2, url: 'https://github.com/login', active: true }], next: [OFFER] });
  await flush();
  const tab = { id: 2, url: 'https://github.com/login' };
  const answer = await b.send({ op: 'sign-in-report', id: 'abc', status: 'needs_you', reason: 'code' }, tab);
  assert.equal(answer.waiting, true);
  for (let i = 0; i < 8; i++) assert.equal((await b.send({ op: 'sign-in-here' }, tab)).steps, 1, 'the person\'s pages are theirs');
  b.port().listeners[0]({ ok: true, pending: [], focus: ['other'] });
  await flush();
  assert.deepEqual(b.updated, [], 'only this browser\'s own sign-in');
  b.port().listeners[0]({ ok: true, pending: [], focus: ['abc'] });
  await flush();
  assert.deepEqual(plain(b.updated), [[2, { active: true }]]);
  assert.deepEqual(plain(b.focused), [[7, { focused: true }]]);
  await b.send({ op: 'sign-in-report', id: 'abc', status: 'signed_in' }, tab);
  assert.equal(await b.send({ op: 'sign-in-here' }, tab), null, 'over once it has ended');
});

test('a fill grant fills the user name and password on load and never submits; without one nothing changes', async () => {
  const doc = page({ inputs: [{ type: 'email', autocomplete: 'username' }, { type: 'password' }] });
  const r = runPage(doc, { answer: m => m.op === 'autofill' ? { ok: true, username: 'me@example.com', password: VALUE } : null });
  await flush();
  assert.deepEqual(doc.inputs[0].set, ['me@example.com']);
  assert.deepEqual(doc.inputs[1].set, [VALUE]);
  assert.ok(doc.inputs[1].style.outline, 'filled boxes are marked');
  assert.equal(doc.form.submitted, 0, 'the person submits');
  assert.deepEqual(plain(r.messages.find(m => m.op === 'autofill')), { op: 'autofill' }, 'it asks with nothing but the op');

  const none = page({ inputs: [{ type: 'email', autocomplete: 'username' }, { type: 'password' }] });
  runPage(none, { answer: m => m.op === 'autofill' ? { ok: false } : null });
  await flush();
  assert.deepEqual([none.inputs[0].set, none.inputs[1].set], [[], []]);
});

test('a sign-in form already started on, or with no password box, is left alone', async () => {
  const typed = page({ inputs: [{ type: 'email', autocomplete: 'username', value: 'someone@example.com' }, { type: 'password' }] });
  let r = runPage(typed, { answer: m => m.op === 'autofill' ? { ok: true, username: 'me@example.com', password: VALUE } : null });
  await flush();
  assert.ok(!r.messages.some(m => m.op === 'autofill'));
  assert.deepEqual(typed.inputs[1].set, []);

  const focused = page({ inputs: [{ type: 'email', autocomplete: 'username' }, { type: 'password' }] });
  focused.activeElement = focused.inputs[1];
  r = runPage(focused, { answer: m => m.op === 'autofill' ? { ok: true, username: 'me@example.com', password: VALUE } : null });
  await flush();
  assert.deepEqual(focused.inputs[1].set, [], 'a focused password box is the person typing');

  const userOnly = page({ inputs: [{ type: 'email', autocomplete: 'username' }] });
  r = runPage(userOnly, { answer: m => m.op === 'autofill' ? { ok: true, username: 'me@example.com', password: VALUE } : null });
  await flush();
  assert.ok(!r.messages.some(m => m.op === 'autofill'), 'a user-name-only step never asks for a password');
});

test('the background passes autofill on with the page\'s origin, only from the page itself over https', async () => {
  const b = runBackground();
  await flush();
  b.native.length = 0;
  await b.send({ op: 'autofill' }, { id: 5, url: 'https://github.com/login' });
  assert.deepEqual(plain(b.native), [{ op: 'autofill', page: 'https://github.com' }]);
  assert.equal(b.send({ op: 'autofill' }, { id: 5, url: 'https://github.com/login' }, 1), undefined, 'not a frame');
  assert.equal(b.send({ op: 'autofill' }, { id: 6, url: 'http://github.com/login' }), undefined, 'not http');
  assert.equal(b.native.length, 1);
});

test('sent away from the sign-in page it opened, with no way to sign in there, is already signed in', async () => {
  const outcome = async (url, setup = {}, opened = 'https://github.com/login') => {
    const doc = page(setup);
    if (setup.bodyClass) doc.body.className = setup.bodyClass;
    const r = runPage(doc, { url, answer: m => m.op === 'sign-in-here' ? { id: 'z', submit: true, steps: 1, opened } : signingIn(m) });
    await flush();
    for (let i = 0; i < 30; i++) { r.tick(); await flush(); }
    return lastReport(r).status;
  };
  assert.equal(await outcome('https://github.com/'), 'already_signed_in');
  assert.equal(await outcome('https://github.com/', { links: [{ textContent: 'Sign in' }] }), 'needs_you', 'it offers a sign-in');
  assert.equal(await outcome('https://github.com/login'), 'needs_you', 'still the sign-in page');
  assert.equal(await outcome('https://elsewhere.example/'), 'needs_you', 'another site');
  assert.equal(await outcome('https://github.com/home', {}, 'https://github.com/'), 'needs_you', 'only the front page was opened');
  assert.equal(await outcome('https://github.com/', {}, null), 'needs_you', 'a tab it did not open');
  assert.equal(await outcome('https://github.com/login', { bodyClass: 'logged-in env-production' }), 'already_signed_in');
  assert.equal(await outcome('https://github.com/login', { bodyClass: 'logged-out env-production' }), 'needs_you');
});

test('a slow redirect from the sign-in page doesn\'t call on the person', async () => {
  const doc = page(), r = runPage(doc, { answer: m => m.op === 'sign-in-here' ? { id: 'z', submit: true, steps: 1, opened: 'https://github.com/login' } : signingIn(m) });
  await flush();
  for (let i = 0; i < 24; i++) { r.tick(); await flush(); }
  assert.equal(lastReport(r), undefined, 'still waiting for the site to send a signed-in visitor on');
  doc.body.className = 'logged-in';
  r.tick();
  await flush();
  assert.equal(lastReport(r).status, 'already_signed_in');
});

// A page on a site you're signing in to yourself: what it reports after `ticks` seconds.
const watching = async (doc, { told = false, w = {}, loaded = 6000, ticks = 8, url, change, fetch } = {}) => {
  const followed = Object.assign({ id: 'w', from: 'https://github.com/login', since: 5000, seen: false }, w);
  const r = runPage(doc, { url, loaded, fetch, answer: m => m.op === 'sign-in-here' && !told ? { watch: followed } : null });
  await flush();
  if (told) r.listener()(Object.assign({ op: 'sign-in-watch' }, followed));
  for (let i = 0; i < ticks; i++) { r.tick(); await flush(); }
  if (change) { change(r); for (let i = 0; i < ticks; i++) { r.tick(); await flush(); } }
  assert.ok(!r.messages.some(m => m.op === 'sign-in-fill'), 'nothing is filled');
  return lastReport(r);
};

test('signing in yourself, however you do it, is noticed on the page the site sends you to', async () => {
  const seen = { seen: true };
  assert.equal(await watching(login()), undefined, 'the form is still there');
  assert.equal((await watching(page(), { url: 'https://github.com/dashboard', w: seen })).status, 'signed_in', 'back from Google');
  assert.equal((await watching(page(), { url: 'https://github.com/', w: seen })).status, 'signed_in');
  assert.equal((await watching(page({ links: [{ textContent: 'Sign out' }] }), { url: 'https://github.com/login', w: seen })).status, 'signed_in');
  const doc = login();
  assert.equal((await watching(doc, { change: r => { doc.inputs.splice(0); r.go('https://github.com/home'); } })).status, 'signed_in', 'with no page load');
  assert.equal(doc.form.submitted, 0);
});

test('pages that do not show you are signed in are never taken for it', async () => {
  const seen = { seen: true };
  for (const url of ['/password/new', '/users/sign_up', '/check-your-email', '/auth/callback', '/verify', '/login'])
    assert.equal(await watching(page(), { url: 'https://github.com' + url, w: seen }), undefined, url);
  assert.equal(await watching(page({ links: [{ textContent: 'Sign in' }] }), { url: 'https://github.com/pricing', w: seen }), undefined);
  assert.equal(await watching(page({ inputs: [{ type: 'text', autocomplete: 'one-time-code' }] }), { url: 'https://github.com/two', w: seen }), undefined);
  const doc = login();
  assert.equal(await watching(doc, { change: () => doc.inputs.splice(0) }), undefined, 'the form gone from the same page, as for an emailed link');
  assert.equal(await watching(page(), { told: true, loaded: 0, url: 'https://github.com/about' }), undefined, 'a page open from before');
});

test('a page open from before with a sign-out link is already signed in only if the site still says so', async () => {
  const asked = [];
  const site = to => (url, o) => { asked.push([url, o.credentials]); return Promise.resolve({ ok: true, url: to }); };
  const old = () => page({ links: [{ textContent: 'Sign out' }] });
  const before = { told: true, loaded: 0, url: 'https://github.com/' };
  assert.equal((await watching(old(), Object.assign({ fetch: site('https://github.com/dashboard') }, before))).status, 'already_signed_in');
  assert.deepEqual(asked, [['https://github.com/login', 'include']], 'asked once, with its cookies');
  assert.equal(await watching(old(), Object.assign({ fetch: site('https://github.com/login') }, before)), undefined, 'signed out since: its sign-in page shows');
  assert.equal(await watching(old(), Object.assign({ fetch: site('https://github.com/login/verify') }, before)), undefined);
  assert.equal(await watching(old(), Object.assign({ fetch: site('https://elsewhere.com/') }, before)), undefined);
  assert.equal(await watching(old(), before), undefined, 'no answer from the site');
  assert.equal(asked.length, 4);
});

test('the background follows your own sign-in on the site only, and nothing is claimed, opened or filled', async () => {
  const b = runBackground({ tabs: [{ id: 3, url: 'https://example.com/' }, { id: 4, url: 'https://accounts.google.com/' }, { id: 5, url: 'http://example.com/' }],
                            next: [{ id: 'w', host: 'accounts.example.com', url: 'https://accounts.example.com/login', submit: false, watch: true, age: 1 }] });
  await flush();
  assert.deepEqual(b.toTabs.map(t => [t.id, t.m.op]), [[3, 'sign-in-watch']]);
  assert.ok(!b.native.some(m => m.op === 'sign-in-claim'));
  assert.deepEqual(plain(b.created), []);
  const form = { id: 8, url: 'https://accounts.example.com/signin?next=secret' }, google = { id: 8, url: 'https://accounts.google.com/o/oauth2' };
  assert.equal((await b.send({ op: 'sign-in-here' }, form)).watch.seen, false);
  assert.equal((await b.send({ op: 'sign-in-watching', id: 'w' }, form)).ok, true);
  assert.equal(await b.send({ op: 'sign-in-here' }, google), null, 'Google is not told');
  assert.equal((await b.send({ op: 'sign-in-report', watch: true, id: 'w', status: 'signed_in' }, google)).ok, false, 'nor believed');
  const home = { id: 8, url: 'https://example.com/home' };
  const { from, seen } = (await b.send({ op: 'sign-in-here' }, home)).watch;
  assert.deepEqual([from, seen], ['https://accounts.example.com/signin', true]);
  assert.equal((await b.send({ op: 'sign-in-fill', id: 'w', field: 'password' }, form)).ok, false);
  await b.send({ op: 'sign-in-report', watch: true, id: 'w', status: 'signed_in' }, home);
  assert.deepEqual(plain(b.native.at(-1)), { op: 'sign-in-report', id: 'w', status: 'signed_in' });
  assert.equal(await b.send({ op: 'sign-in-here' }, home), null, 'over once it has ended');
});

test('a page opened directly wakes the background once even with no sign-in step; one reached by a link does not', async () => {
  const pokes = async (setup, referrer, top = true) => {
    const doc = page(setup);
    doc.referrer = referrer;
    const r = runPage(doc, { top, answer: () => null });
    await flush();
    r.tick();
    await flush();
    return r.messages.filter(m => m.op === 'sign-in-poke').length;
  };
  assert.equal(await pokes({}, ''), 1);
  assert.equal(await pokes({}, 'https://github.com/'), 0);
  assert.equal(await pokes({}, '', false), 0, 'never a frame');
  assert.equal(await pokes({ inputs: [{ type: 'password' }] }, ''), 1, 'a sign-in form pokes once, not twice');
});

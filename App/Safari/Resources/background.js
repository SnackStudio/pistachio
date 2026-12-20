// Passes the content script's requests to Pistachio's native side, adding the page's origin as Safari reports it.
// Nothing here keeps a value: it goes straight through to the app, which asks before saving or filling, and decides
// which sites an item may be filled on from the origin given here, not from anything the page says. It also keeps the
// toolbar badge (how many keys the page shows) and the "Save Selection to Pistachio" menu item.
var APP = "io.snackstud.latchkey";
var selectionErrors = new Map();
var SELECTION_ERROR = "Couldn’t open Save to Pistachio. Reload this page, allow Pistachio access to this site, then select the text and try again.";
function selectionState(tabId, error) {
  if (error) selectionErrors.set(tabId, error); else selectionErrors.delete(tabId);
  // Only static recovery text is retained; never retain or log the selected value.
  try {
    browser.action.setBadgeText({ tabId: tabId, text: error ? "!" : "" });
    browser.action.setTitle({ tabId: tabId, title: error || "Pistachio" });
  } catch (_) {}
}

// First, so nothing below can stop saving from working.
browser.runtime.onMessage.addListener(function (message, sender) {
  if (message.op === "selection-status") return Promise.resolve({ error: selectionErrors.get(message.tabId) || "" });
  if (!sender.tab || !sender.tab.url) return undefined;
  if (message.op === "count") {
    var n = Math.max(0, Math.min(99, message.count | 0));
    try {
      browser.action.setBadgeText({ tabId: sender.tab.id, text: n ? String(n) : "" });
      if (browser.action.setBadgeBackgroundColor) browser.action.setBadgeBackgroundColor({ tabId: sender.tab.id, color: "#0a63d1" });
    } catch (e) {}
    return undefined;
  }
  if (message.op && message.op.indexOf("sign-in") === 0) return signInMessage(message, sender);
  if (message.op && message.op.indexOf("login-") === 0) return loginMessage(message, sender);
  if (["places", "save", "fillable", "fill", "autofill"].indexOf(message.op) < 0) return undefined;
  // Filling only ever goes to the page itself, never a frame inside it, and only over https.
  if (["fillable", "fill", "autofill"].indexOf(message.op) >= 0 && sender.frameId > 0) return undefined;
  if (message.op === "autofill" && sender.tab.url.indexOf("https://") !== 0) return undefined;
  // An agent's sign-in in this tab fills its own way.
  if (message.op === "autofill" && signIns.get(sender.tab.id)) return Promise.resolve({ ok: false });
  var origin;
  try { origin = new URL(sender.tab.url).origin; } catch (e) { return undefined; }
  return Promise.resolve(browser.runtime.sendNativeMessage(APP, Object.assign({}, message, { page: origin })))
    .catch(function () { return { ok: false, error: "Couldn't reach Pistachio. Open the app and try again." }; });
});

// Saving the sign-in on a page (savelogin.js): only the page itself, over https, never in a private window or while an
// agent's sign-in uses the tab. The address kept is the page's own, without its query.
function loginMessage(message, sender) {
  if (["login-offer", "login-decline", "login-save"].indexOf(message.op) < 0) return undefined;
  if (sender.frameId > 0 || sender.tab.incognito || signIns.get(sender.tab.id)) return undefined;
  var u;
  try { u = new URL(sender.tab.url); } catch (e) { return undefined; }
  if (u.protocol !== "https:") return undefined;
  var out = { op: message.op, page: u.origin };
  if (message.op === "login-decline") out.never = message.never === true;
  if (message.op === "login-save") {
    out.id = message.id; out.username = message.username; out.password = message.password; out.update = message.update === true;
    // A password page reached from a user name page can't be opened by itself, so a sign-in there starts at the site.
    out.url = u.origin + (message.whole ? u.pathname : "/");
  }
  return Promise.resolve(browser.runtime.sendNativeMessage(APP, out))
    .catch(function () { return { ok: false, error: "Couldn't reach Pistachio. Open the app and try again." }; });
}

var menus = browser.menus || browser.contextMenus;
function setupMenu() {
  if (!menus) return;
  try {
    Promise.resolve(menus.removeAll()).catch(function () {}).then(function () {
      try { menus.create({ id: "lk-save-selection", title: "Save Selection to Pistachio", contexts: ["selection"] }); } catch (e) {}
    });
  } catch (e) {}
}
if (menus) {
  browser.runtime.onInstalled.addListener(setupMenu);
  if (browser.runtime.onStartup) browser.runtime.onStartup.addListener(setupMenu);
  setupMenu();
  menus.onClicked.addListener(function (info, tab) {
    if (info.menuItemId === "lk-save-selection" && tab && tab.id != null) {
      if (info.frameId > 0 || typeof info.selectionText !== "string" || !info.selectionText.trim() || info.selectionText.length > 16 * 1024) {
        selectionState(tab.id, "Select up to 16 KiB of text in the main page, then try Save Selection again.");
        return;
      }
      var message = { op: "save-selection", selectionText: info.selectionText };
      function send() { return browser.tabs.sendMessage(tab.id, message, { frameId: 0 }); }
      Promise.resolve().then(send).catch(function () {
        // Existing tabs may have no listener after installation/reload. activeTab was granted by this menu click.
        if (!browser.scripting || typeof PistachioBrowserConfig === "undefined") throw new Error("Reload required");
        return browser.scripting.executeScript({
          target: { tabId: tab.id, frameIds: [0] },
          files: ["browser-config.js", "browser-api.js", "detector.js", "content.js"]
        }).then(send);
      }).then(function (opened) {
        selectionState(tab.id, opened ? "" : SELECTION_ERROR);
      }).catch(function () { selectionState(tab.id, SELECTION_ERROR); });
    }
  });
}

// ---- Agent sign-in (SnackStudio/pistachio#202)
// An agent asks Pistachio to sign in to a site; the person approves in the app. This script hears of it (the app
// wakes it in Safari, a waiting native helper in Chrome and Firefox), says which of its tabs is on the site, and if it
// is the browser chosen, tells that tab's page script to fill and submit the form. The page script fetches each value
// from the app for this one sign-in; nothing here holds a value. Only the tab given the sign-in can fill for it. When a
// step needs the person, the app notifies them; clicking the notification brings this tab forward (`focus`).
var signIns = new Map();   // tab id → { id, submit, steps, waiting, opened }
var MAX_STEPS = 5;
var polling = false;

function native(message) {
  return Promise.resolve().then(function () { return browser.runtime.sendNativeMessage(APP, message); })
    .catch(function () { return { ok: false }; });
}

function onSite(url, host) {
  try {
    var u = new URL(url);
    return u.protocol === "https:" && (u.hostname === host || u.hostname.slice(-host.length - 1) === "." + host);
  } catch (e) { return false; }
}

// The tab to sign in in: the active one in the front window first, then the one used most recently.
function bestTab(tabs, host) {
  return tabs.filter(function (t) { return t.id != null && t.url && onSite(t.url, host); }).sort(function (a, b) {
    return (!!b.active - !!a.active) || ((b.lastAccessed || 0) - (a.lastAccessed || 0));
  })[0] || null;
}

function probe(tab) {
  return Promise.resolve().then(function () {
    return browser.tabs.sendMessage(tab.id, { op: "sign-in-probe" }, { frameId: 0 });
  }).catch(function () { return null; }).then(function (seen) {
    return { active: !!tab.active, form: !!(seen && seen.form), signedIn: !!(seen && seen.signedIn), lastUsed: (tab.lastAccessed || 0) / 1000 };
  });
}

function take(offer) {
  return Promise.resolve(browser.tabs.query({})).catch(function () { return []; }).then(function (tabs) {
    var tab = bestTab(tabs || [], offer.host);
    return (tab ? probe(tab) : Promise.resolve(null)).then(function (seen) {
      return native({ op: "sign-in-claim", id: offer.id, tab: seen }).then(function (answer) {
        if (!answer || !answer.ok || !answer.assigned) return;
        if (answer.open) {
          // No tab on the site, or one with no form to fill: open the sign-in page, which picks the sign-in up when it loads.
          return Promise.resolve(browser.tabs.create({ url: answer.open, active: true })).then(function (made) {
            if (made && made.id != null) signIns.set(made.id, { id: offer.id, submit: offer.submit, steps: 0, opened: answer.open });
          });
        }
        if (!tab) return;
        signIns.set(tab.id, { id: offer.id, submit: offer.submit, steps: 1 });
        return browser.tabs.sendMessage(tab.id, { op: "sign-in-run", id: offer.id, submit: offer.submit }, { frameId: 0 });
      });
    });
  }).catch(function () {});
}

function takeAll(pending) {
  (pending || []).forEach(function (offer) {
    if (offer && offer.id && offer.host) (offer.watch ? watch : take)(offer);
  });
}

// Sign-ins you do yourself because Pistachio has no login for the site: with a password, Google, a passkey, anything.
// Nothing is filled. Pages on the site say when you're signed in; pages elsewhere (Google's, say) are never asked.
var watches = new Map();   // sign-in id → { host, url, since, forms: tab id → the sign-in page it showed }

function watch(offer) {
  var w = watches.get(offer.id);
  if (!w) { w = { host: offer.host, forms: new Map() }; watches.set(offer.id, w); }
  w.url = offer.url;
  w.since = Date.now() - (offer.age || 0) * 1000;
  Promise.resolve(browser.tabs.query({})).then(function (tabs) {
    (tabs || []).forEach(function (t) {
      var message = t.id != null && t.url && watchFor(t.id, t.url);
      if (message) Promise.resolve(browser.tabs.sendMessage(t.id, Object.assign({ op: "sign-in-watch" }, message), { frameId: 0 })).catch(function () {});
    });
  }).catch(function () {});
}

// What a page in this tab needs to follow such a sign-in, or null.
function watchFor(tabId, url) {
  var found = null;
  watches.forEach(function (w, id) {
    if (Date.now() - w.since > 3600000) watches.delete(id);
    else if (!found && onWatched(url, w.host)) found = { id: id, from: w.forms.get(tabId) || w.url, since: w.since, seen: w.forms.has(tabId) };
  });
  return found;
}

// On the site, or, for a sign-in at accounts.example.com and the like, on example.com, where it sends you afterwards.
function onWatched(url, host) {
  var parent = /^(?:accounts?|auth|id|login|secure|signin|sso|www)\.([^.]+\..+)$/.exec(host);
  return onSite(url, host) || (parent !== null && onSite(url, parent[1]));
}

// The person clicked Pistachio's notification for a sign-in waiting on them: bring its tab and window forward.
function show(ids) {
  (ids || []).forEach(function (id) {
    signIns.forEach(function (entry, tabId) {
      if (entry.id !== id) return;
      Promise.resolve().then(function () { return browser.tabs.update(tabId, { active: true }); }).then(function (tab) {
        if (tab && tab.windowId != null && browser.windows && browser.windows.update) return browser.windows.update(tab.windowId, { focused: true });
      }).catch(function () {});
    });
  });
}

function poll() {
  if (polling) return;
  polling = true;
  native({ op: "sign-in-next", wait: 0 }).then(function (answer) {
    polling = false;
    if (answer && answer.ok) { takeAll(answer.pending); show(answer.focus); }
  });
}

function signInMessage(message, sender) {
  var tabId = sender.tab.id, mine = signIns.get(tabId);
  if (sender.frameId > 0) return undefined;
  if (message.op === "sign-in-poke") { poll(); return undefined; }
  if (message.op === "sign-in-watching" || (message.op === "sign-in-report" && message.watch)) {
    var w = watches.get(message.id);
    if (!w || !onWatched(sender.tab.url, w.host)) return Promise.resolve({ ok: false });
    if (message.op === "sign-in-watching") { w.forms.set(tabId, sender.tab.url.split(/[?#]/)[0]); return Promise.resolve({ ok: true }); }
    watches.delete(message.id);
    return native({ op: "sign-in-report", id: message.id, status: message.status === "already_signed_in" ? "already_signed_in" : "signed_in" });
  }
  if (message.op === "sign-in-here") {
    var following = !mine && watchFor(tabId, sender.tab.url);
    if (following) return Promise.resolve({ watch: following });
    // A page in a tab with a sign-in under way, after a step loaded it: carry on, up to MAX_STEPS pages.
    if (!mine) return Promise.resolve(null);
    // Pages the person goes through at a step of their own (a code page, a check) don't count against the limit.
    if (!mine.waiting) mine.steps += 1;
    if (mine.steps > MAX_STEPS) {
      signIns.delete(tabId);
      return native({ op: "sign-in-report", id: mine.id, status: "needs_you", reason: "unknown_step" }).then(function () { return null; });
    }
    return Promise.resolve({ id: mine.id, submit: mine.submit, steps: mine.steps, opened: mine.opened });
  }
  if (!mine || message.id !== mine.id) return Promise.resolve({ ok: false, error: "This tab isn't signing in." });
  var origin;
  try { origin = new URL(sender.tab.url).origin; } catch (e) { return undefined; }
  if (message.op === "sign-in-fill") {
    return native({ op: "fill", signIn: mine.id, field: message.field, page: origin });
  }
  if (message.op === "sign-in-report") {
    return native({ op: "sign-in-report", id: mine.id, status: message.status, stage: message.stage, reason: message.reason, detail: message.detail })
      .then(function (answer) {
        if (!answer || !answer.ok || (answer.status !== "in_progress" && !answer.waiting)) signIns.delete(tabId);
        else mine.waiting = !!answer.waiting;
        return answer;
      });
  }
  return undefined;
}

if (browser.tabs && browser.tabs.onRemoved) browser.tabs.onRemoved.addListener(function (tabId) { signIns.delete(tabId); });

// The wake-up channel: Safari delivers the app's message on this port; in Chrome and Firefox the native helper on it
// waits for sign-ins and sends them. Reopened when the browser starts the extension again.
function listen() {
  if (!browser.runtime.connectNative) return;
  try {
    var port = browser.runtime.connectNative(APP);
    port.onMessage.addListener(function (message) {
      if (message && (message.pending || message.focus)) { takeAll(message.pending); show(message.focus); } else poll();
    });
    port.postMessage({ op: "sign-in-listen" });
  } catch (e) {}
}
listen();
poll();

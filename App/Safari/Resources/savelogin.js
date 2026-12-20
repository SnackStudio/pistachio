// Saving a sign-in from its own page (SnackStudio/pistachio#204). On a sign-in form, this asks the app whether to offer:
// it says yes only where an agent lately needed a login Pistachio didn't have (or the site refused the saved one), and on
// sites you listed in Settings. Everywhere else nothing shows. The password box is read only after you press Save: at once
// if it's filled in, else when it is, since Passwords can fill a form and submit it in one go. Its value goes straight to
// the app, which asks you before keeping it, and nothing is held here. Codes and passkeys are never offered.
(function () {
  "use strict";
  var S = window.PistachioSignIn, P = window.PistachioPanel;
  if (window.top !== window || !S || !P || typeof browser === "undefined" || !browser.runtime) return;

  var UNREACHABLE = "Couldn't reach Pistachio. Open the app and try again.";
  var ADDRESS = /[^\s@<>()",;:]+@[^\s@<>()",;:]+\.[a-z]{2,}/ig;
  var MASKED = /[*\u2022\u25cf\u2026]|\.{3}/;
  var DESK = /^(support|help|info|contact|privacy|security|no-?reply)@/i;
  var SUBMITS = /^\s*(sign|log)[\s-]?in\b|^\s*(continue|next|submit)\b/i;
  var SIGN_IN_PAGE = /\/(log|sign)[-_]?in\/?$/i;
  var card = null;       // { host, sync }
  var done = false;      // saved or turned down on this page
  var asking = false, lastAsked = 0, seen = false;

  // The page's one sign-in password box, with its user name box. None on a form that sets or changes a password, which has several.
  function form() {
    if (S.busy()) return null;
    var s = S.step(document);
    if (s.kind !== "password") return null;
    var boxes = Array.from(document.querySelectorAll("input")).filter(function (el) {
      return el.type === "password" && !el.disabled && el.getClientRects().length > 0;
    });
    return boxes.length === 1 ? s : null;
  }

  // The user name on the page: its box, or the one a second sign-in page keeps for password managers.
  function usernameOn(s) {
    if (s.user) return s.user.value || "";
    var kept = Array.from(document.querySelectorAll("input")).filter(function (el) {
      return el.type !== "password" && /username|email/.test(el.autocomplete || "") && el.value;
    })[0];
    return kept ? kept.value : "";
  }

  // The account a page with only a password box says it's for: the address written nearest the box, when there's just one.
  // Sites that remember you may mask it (z***@example.com); then it's only a hint.
  function accountBy(pass) {
    for (var el = pass.parentElement; el && el !== document.body; el = el.parentElement) {
      var found = ((el.innerText || "").match(ADDRESS) || []).filter(function (a) { return !DESK.test(a); });
      var one = found.filter(function (a, i) { return found.indexOf(a) === i; });
      if (one.length) return one.length === 1 ? { text: one[0], masked: MASKED.test(one[0]) } : null;
    }
    return null;
  }

  function ask() {
    if (card || done || asking || !form()) return;
    asking = true;
    lastAsked = Date.now();
    Promise.resolve(browser.runtime.sendMessage({ op: "login-offer" })).then(function (res) {
      asking = false;
      if (res && res.ok && res.offer && !card && !done && form()) open(res);
    }).catch(function () { asking = false; });
  }

  function close() { if (card) { card.host.remove(); card = null; } }

  function open(offer) {
    var update = offer.offer === "update";
    var h = P.host(2147483647), root = h.attachShadow({ mode: "closed" });
    root.innerHTML =
      '<div class="b save" role="region" aria-label="Save this sign-in to Pistachio">' +
      '<div class="hd"><span class="mk" id="lk-mark" aria-hidden="true"></span><div><b class="t" id="lk-heading"></b>' +
      '<p class="m" id="lk-source"></p></div></div>' +
      '<div id="lk-form"><p class="m" id="lk-what"></p>' +
      '<div class="row" id="lk-user-row"><label for="lk-user">User name</label><input id="lk-user" autocomplete="off" autocapitalize="off" spellcheck="false"></div>' +
      '<div class="row" id="lk-name-row"><label for="lk-name">Save as</label><input id="lk-name" autocomplete="off" autocapitalize="off" spellcheck="false"></div>' +
      '<div class="r"><button type="button" class="x" id="lk-never">Never here</button><button type="button" class="x" id="lk-no">Not now</button>' +
      '<button type="button" class="x go" id="lk-save"></button></div></div>' +
      '<p class="s m" id="lk-status" aria-live="polite"></p>' +
      '<div class="r" id="lk-next" hidden><button type="button" class="x go" id="lk-done">Done</button></div></div>';
    P.addStyle(root, ".save .row{grid-template-columns:74px 1fr}");
    P.addMark(root.getElementById("lk-mark"));
    function at(id) { return root.getElementById(id); }
    var user = at("lk-user"), name = at("lk-name"), status = at("lk-status"), save = at("lk-save"), edited = false;
    at("lk-heading").textContent = update ? "Update this sign-in?" : "Save this sign-in?";
    at("lk-source").textContent = location.host;
    at("lk-what").textContent = (update
      ? "The site refused the password saved as " + offer.id + (offer.username ? " (" + offer.username + ")" : "") + ". "
      : "Agents can then sign in here when you approve. ") + "Press " + (update ? "Update" : "Save") + ", then sign in as usual.";
    save.textContent = update ? "Update" : "Save";
    name.value = offer.id;
    at("lk-user-row").hidden = at("lk-name-row").hidden = update;
    user.addEventListener("input", function () { edited = true; });
    function sync() {
      var s = form();
      if (!s || edited) return;
      var account = s.user || usernameOn(s) ? null : accountBy(s.pass);
      user.value = account && !account.masked ? account.text : usernameOn(s);
      user.placeholder = account && account.masked ? account.text : "";
    }
    sync();
    if (!update && user.placeholder) status.textContent = "This page hides part of your user name. Type all of it above.";
    function trusted(id, act) { at(id).addEventListener("click", function (e) { if (e.isTrusted) act(); }); }
    function decline(never) {
      done = true;
      close();
      Promise.resolve(browser.runtime.sendMessage({ op: "login-decline", never: never })).catch(function () {});
    }
    trusted("lk-no", function () { decline(false); });
    trusted("lk-never", function () { decline(true); });
    trusted("lk-done", close);
    trusted("lk-save", function () {
      var s = form();
      if (!s) { status.textContent = "The password box left the page."; return; }
      if (needsName(s) && !s.user) { askName(); return; }
      var password = s.pass.value;
      if (password) { send(s, password); return; }
      save.disabled = true;
      card.waiting = { pass: 0, user: s.user ? s.user.value.length : 0 };
      status.textContent = "Ready. Now fill in the page's form. Pistachio asks you to approve when you sign in.";
    });
    function needsName(s) { return !update && !(edited ? user.value : usernameOn(s) || user.value).trim(); }
    function askName() {
      card.waiting = null;
      save.disabled = false;
      status.textContent = "Type the user name you sign in with, then press Save.";
      user.focus();
    }
    // After Save on an empty form: a box changed, or the page is about to go (no box).
    function filled(box) {
      var s = form();
      if (!s) return;
      var password = s.pass.value, before = card.waiting;
      var now = card.waiting = { pass: password.length, user: s.user ? s.user.value.length : 0 };
      // One character at a time is typing, which isn't finished until you submit.
      if (!password || (box && (box === s.pass ? now.pass - before.pass : now.user - before.user) < 2)) return;
      if (!needsName(s)) send(s, password); else if (!box) askName();
    }
    function send(s, password) {
      sync();
      card.waiting = null;
      save.disabled = true;
      card.saving = true;
      status.textContent = "Approve it in Pistachio, then sign in.";
      var message = { op: "login-save", id: name.value.trim(), username: update ? usernameOn(s) : user.value, password: password,
                      update: update,
                      // A password page that follows a user name page keeps the name in a box; a remembered account's page doesn't.
                      whole: !!s.user || (!usernameOn(s) && SIGN_IN_PAGE.test(location.pathname)) };
      password = null;
      var sent = Promise.resolve(browser.runtime.sendMessage(message));
      message.password = null;
      sent.then(function (res) {
        if (card) card.saving = false;
        if (!res || !res.ok) { status.textContent = (res && res.error) || "Not saved."; save.disabled = false; return; }
        done = true;
        at("lk-heading").textContent = update ? "Updated in Pistachio" : "Saved to Pistachio";
        status.textContent = res.id + ". Now sign in as usual.";
        at("lk-form").hidden = true;
        at("lk-next").hidden = false;
      }).catch(function () { if (card) card.saving = false; status.textContent = UNREACHABLE; save.disabled = false; });
    }
    h.style.top = "16px"; h.style.left = "auto"; h.style.right = "16px";
    // The top-right corner, or the bottom when that would cover the form you're filling in (a narrow window).
    var s = form(), mine = h.getBoundingClientRect();
    if (s && [s.pass, s.user].some(function (el) {
      var r = el && el.getBoundingClientRect();
      return r && r.right > mine.left && r.left < mine.right && r.top < mine.bottom && r.bottom > mine.top;
    })) { h.style.top = "auto"; h.style.bottom = "16px"; }
    h.style.visibility = "visible";
    // waiting: null, or how long the two boxes' text was when last looked at, once Save is pressed on an empty form.
    card = { host: h, sync: sync, saving: false, waiting: null, filled: filled };
  }

  // A form that has just appeared, and a password box you click into later (an agent may have asked in between).
  function look() {
    var s = form();
    if (s && !seen) ask();
    seen = !!s;
    if (!card) return;
    if (s) card.sync(); else if (!done && !card.saving) close();
  }
  document.addEventListener("focusin", function (e) {
    if (e.target && e.target.type === "password" && Date.now() - lastAsked > 3000) ask();
  }, true);
  function arrived(box) { if (card && card.waiting) card.filled(box); }
  document.addEventListener("input", function (e) {
    var s = card && card.waiting && form();
    if (s && (e.target === s.pass || e.target === s.user)) arrived(e.target);
  }, true);
  document.addEventListener("submit", function () { arrived(); }, true);
  document.addEventListener("keydown", function (e) { if (e.key === "Enter" && e.target && e.target.type === "password") arrived(); }, true);
  document.addEventListener("click", function (e) {
    var b = e.target && e.target.closest && e.target.closest("button, input[type=submit], [role=button]");
    if (b && (SUBMITS.test(b.textContent || "") || SUBMITS.test(b.value || ""))) arrived();
  }, true);
  window.addEventListener("pagehide", function () { arrived(); close(); });
  look();
  setInterval(function () { if (!document.hidden) look(); }, 1000);
})();

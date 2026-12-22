// Agent sign-in in the page (SnackStudio/pistachio#202). When an agent asks Pistachio to sign in to this site and the
// person approves, the background script picks this tab and tells this script to go on. It works out the step the
// page shows (a user name and password, a user name alone, a code, a check that you're human), asks the app for the one
// value the step needs, fills it, submits, and says what happened. It never reads a password field, and what it says
// back is a status and, when the site refuses, the site's own error text (which the app trims and masks). At a step
// only the person can do (a code, a passkey, a check that they're human), it points at the step, never fills it, and
// keeps watching until the page moves on, then says signed_in. Safari's AutoFill and the system passkey sheet do
// those steps; codes and passkeys stay in Apple Passwords.
(function () {
  "use strict";
  if (window.top !== window) return;

  var CODE = /one.?time|otp|totp|2fa|mfa|verification.?code|security.?code|auth.?code|^code$/i;
  var USER = /^(user(name)?|login|email|e-mail|identifier|account|loginfmt|session\[username_or_email\])$/i;
  var CAPTCHA = /recaptcha|hcaptcha|challenges\.cloudflare\.com|turnstile|arkoselabs|funcaptcha/i;
  var SIGN_OUT = /\b(sign|log)\s?-?out\b|\blogout\b|\bsignout\b/i;
  var ERRORS = "[role=alert], [aria-live=assertive], .error, .errors, .flash-error, .alert-danger, .alert-error, .invalid-feedback, .form-error";

  function all(root, selector) { return Array.from(root.querySelectorAll(selector)); }
  function shown(el) { return !el.disabled && el.type !== "hidden" && el.getClientRects().length > 0; }
  function words(el) {
    return [el.name, el.id, el.placeholder, el.getAttribute && el.getAttribute("aria-label")].filter(Boolean).join(" ");
  }
  function textBox(el) { return /^(text|email|tel|)$/.test(el.type || ""); }

  // The user name box for a password box: in the same form (or page), before it, marked as a user name, else the
  // nearest text or email box before it.
  function userFor(pass, inputs) {
    var before = inputs.filter(function (el) {
      return el !== pass && textBox(el) && !el.readOnly && (!pass.form || el.form === pass.form) &&
        (pass.compareDocumentPosition(el) & 2 /* PRECEDING */);
    });
    var marked = before.filter(function (el) { return /username|email/.test(el.autocomplete || "") || USER.test(el.name || el.id || ""); });
    return (marked.length ? marked : before).pop() || null;
  }

  // The step this page shows: { kind: "password" | "username" | "code" | "captcha" | "none", pass, user }.
  function step(doc) {
    var inputs = all(doc, "input").filter(shown);
    var pass = inputs.filter(function (el) { return el.type === "password"; })[0];
    if (pass) return { kind: "password", pass: pass, user: userFor(pass, inputs) };
    var code = inputs.filter(function (el) {
      return /one-time-code/.test(el.autocomplete || "") || (/^(text|tel|number)$/.test(el.type || "") && CODE.test(words(el)));
    })[0];
    if (code) return { kind: "code" };
    var user = inputs.filter(function (el) {
      return textBox(el) && !el.readOnly && (el.type === "email" || /username|email/.test(el.autocomplete || "") || USER.test(el.name || "") || USER.test(el.id || ""));
    })[0];
    if (user) return { kind: "username", user: user };
    if (all(doc, "iframe").some(function (f) { return CAPTCHA.test(f.src || "") && shown(f); })) return { kind: "captcha" };
    return { kind: "none" };
  }

  // Signs the page is signed in: the class GitHub, WordPress and others put on the page for a signed-in visitor, or a
  // sign-out link or button.
  function signedIn(doc) {
    if (/(^|\s)(logged|signed)-in(\s|$)/.test(doc.body && doc.body.className || "")) return true;
    return all(doc, "a, button").some(function (el) {
      return SIGN_OUT.test(el.textContent || "") || SIGN_OUT.test(el.getAttribute && el.getAttribute("href") || "");
    });
  }

  // Whether the site turned a visit to its sign-in page (`opened`) away to another of its pages, as sites do when you're
  // already signed in. Not when that page offers a sign-in, and not when the address opened was only the site's front page.
  function turnedAway(opened, here, doc) {
    var from;
    try { from = new URL(opened); } catch (e) { return false; }
    if (from.pathname === "/" || here.protocol !== "https:" || here.pathname === from.pathname) return false;
    if (!sameSite(here.hostname, from.hostname)) return false;
    return !offersSignIn(doc);
  }

  function sameSite(a, b) {
    return a === b || a.slice(-b.length - 1) === "." + b || b.slice(-a.length - 1) === "." + a;
  }

  function offersSignIn(doc) {
    return all(doc, "a, button").some(function (el) { return /^\s*(sign|log)\s?-?in\b/i.test(el.textContent || ""); });
  }

  // Whether the site has moved on from its sign-in: a sign-out link, or no step on the page for `looks` looks in a row.
  // One empty look isn't enough: a page drawn by script is empty before its form appears, and between steps.
  function movedOn(looks) {
    var empty = 0;
    return function (s) {
      empty = s.kind === "none" ? empty + 1 : 0;
      return s.kind === "none" && (empty >= looks || signedIn(document));
    };
  }

  // The site's own error message, shown near the form after a refused sign-in.
  function rejection(doc) {
    var shownErrors = all(doc, ERRORS).filter(function (el) { return el.getClientRects().length > 0 && (el.textContent || "").trim(); });
    return shownErrors.length ? shownErrors[0].textContent.replace(/\s+/g, " ").trim().slice(0, 300) : null;
  }

  window.PistachioSignIn = { step: step, signedIn: signedIn, rejection: rejection, turnedAway: turnedAway };
  if (typeof browser === "undefined" || !browser.runtime) return;

  function setValue(el, v) {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(el, v);
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.dispatchEvent(new Event("change", { bubbles: true }));
  }
  function mark(el) { try { el.style.outline = "2px solid #6a9a3c"; el.style.outlineOffset = "1px"; } catch (e) {} }

  var running = null;   // { id, submit, steps }
  var gone = false;
  var banner = null;
  window.addEventListener("pagehide", function () { gone = true; });

  // What the banner says at each step the person does. Pistachio never fills these.
  var ASK = {
    code: "Passwords can fill this code: click the code field.",
    passkey: "Use your passkey to continue.",
    captcha: "Finish the check that you're human to continue.",
    consent: "Review and confirm to continue.",
    submit: "Pistachio filled the sign-in. Check it and submit.",
    unknown_step: "Finish this step to sign in."
  };

  // A banner of the extension's own above the page, in a closed shadow root the page's styles and scripts can't reach.
  function showBanner(reason) {
    hideBanner();
    try {
      var host = document.createElement("div");
      host.setAttribute("data-pistachio-sign-in", "");
      var root = host.attachShadow ? host.attachShadow({ mode: "closed" }) : host;
      var box = document.createElement("div");
      box.setAttribute("role", "status");
      box.setAttribute("style", "position:fixed;top:12px;left:50%;transform:translateX(-50%);z-index:2147483647;" +
        "max-width:min(92vw,520px);padding:10px 14px;border-radius:10px;background:#1d2a17;color:#f3f7ee;" +
        "font:13px/1.4 -apple-system,system-ui,sans-serif;box-shadow:0 4px 18px rgba(0,0,0,.25)");
      box.textContent = "Pistachio: " + (ASK[reason] || ASK.unknown_step);
      root.appendChild(box);
      (document.body || document.documentElement).appendChild(host);
      banner = host;
    } catch (e) { banner = null; }
  }
  function hideBanner() {
    if (banner && banner.parentNode) banner.parentNode.removeChild(banner);
    banner = null;
  }

  function report(status, extra) {
    if (!running) return Promise.resolve();
    var message = Object.assign({ op: "sign-in-report", id: running.id, status: status }, extra || {});
    if (status !== "in_progress" && status !== "needs_you") { running = null; hideBanner(); }
    return Promise.resolve(browser.runtime.sendMessage(message)).catch(function () { return null; }).then(function (answer) {
      // At needs_you the sign-in goes on while the app waits for the person; it has ended if the app says so.
      if (status === "needs_you" && !(answer && answer.ok && answer.waiting)) { running = null; hideBanner(); }
      return answer;
    });
  }

  // A step only the person can do: say so, point at it, and watch for the page to move on.
  function needYou(reason) {
    return report("needs_you", { reason: reason }).then(function () {
      if (!running) return;
      showBanner(reason);
      waitForPerson(reason);
    });
  }

  function waitForPerson(reason) {
    var noForm = step(document).kind === "none", over = movedOn(3);
    var timer = setInterval(function () {
      if (gone || !running) { clearInterval(timer); hideBanner(); return; }   // a new page carries on
      var s = step(document);
      if (noForm) {
        // There was never a form here, so an empty page says nothing. A form that appears is the sign-in's next step.
        if (s.kind !== "none") { clearInterval(timer); hideBanner(); go(); } else if (signedIn(document)) { clearInterval(timer); report("signed_in"); }
        return;
      }
      if (s.kind === "password" && reason !== "submit") { clearInterval(timer); hideBanner(); running.steps += 1; go(); return; }
      if (over(s)) { clearInterval(timer); report("signed_in"); }
      // A refused code or a failed check stays on the person: they try again, and the app's clock ends the wait.
    }, 1000);
  }

  // You're signing in yourself, with a password, Google, a passkey or anything else: say when the site shows you have.
  // That's a sign-out link, or the site sending you on from its sign-in page to one that doesn't offer a sign-in. A page
  // that was open before, a password reset or a "check your email" page proves nothing. Nothing is filled, and
  // the page works as it would without this.
  var STILL_OUT = /forgot|reset|recover|password|sign-?_?up|regist|join|verif|confirm|check|magic|email|oauth|callback|sso|help|support|terms|privacy|legal/i;
  function sentOn(w) {
    var from;
    try { from = new URL(w.from); } catch (e) { return false; }
    if (STILL_OUT.test(location.pathname) || location.pathname === from.pathname) return false;
    return w.seen ? location.protocol === "https:" && !offersSignIn(document) : turnedAway(w.from, location, document);
  }

  // Whether the site, asked now, still turns its sign-in page (`from`) away as it does for a signed-in visitor. A page
  // open from before may show a sign-out link although you've signed out since.
  function stillSignedIn(from) {
    var start;
    try { start = new URL(from); } catch (e) { return Promise.resolve(false); }
    if (start.pathname === "/" || typeof fetch !== "function") return Promise.resolve(false);
    return Promise.resolve(fetch(start.href, { credentials: "include", cache: "no-store" })).then(function (res) {
      var to = new URL(res.url);
      return res.ok && to.protocol === "https:" && to.pathname !== start.pathname && !STILL_OUT.test(to.pathname) && sameSite(to.hostname, start.hostname);
    }).catch(function () { return false; });
  }

  var watched = null;
  function watchFor(w, told) {
    if (!w || typeof w.id !== "string" || watched === w.id) return;
    watched = w.id;
    var had = false, empty = 0, at = { from: w.from, seen: w.seen }, asked = false;
    var since = typeof performance !== "undefined" && performance.timeOrigin >= (w.since || 0) - 1000;
    var timer = setInterval(function () {
      if (gone || watched !== w.id) { clearInterval(timer); return; }   // a new page carries on
      if (step(document).kind !== "none") {
        empty = 0;
        at = { from: location.href, seen: true };
        if (!had) { had = true; Promise.resolve(browser.runtime.sendMessage({ op: "sign-in-watching", id: w.id })).catch(function () {}); }
        return;
      }
      empty += 1;
      var fresh = at.seen || since;
      if (signedIn(document) && !fresh) {
        if (asked) return;
        asked = true;
        stillSignedIn(w.from).then(function (yes) {
          if (!yes || gone || watched !== w.id) return;
          clearInterval(timer);
          say(told && !had ? "already_signed_in" : "signed_in");
        });
        return;
      }
      if (!signedIn(document) && (empty < 4 || !fresh || !sentOn(at))) return;
      clearInterval(timer);
      say(told && !had && !since ? "already_signed_in" : "signed_in");
    }, 1000);
    function say(status) {
      Promise.resolve(browser.runtime.sendMessage({ op: "sign-in-report", watch: true, id: w.id, status: status })).catch(function () {});
    }
  }

  function fill(field, el) {
    return Promise.resolve(browser.runtime.sendMessage({ op: "sign-in-fill", id: running.id, field: field })).then(function (res) {
      if (!res || !res.ok || typeof res.value !== "string" || !document.contains(el)) throw new Error("not filled");
      setValue(el, res.value);
      res.value = null;
      mark(el);
    });
  }

  function submit(el) {
    var form = el.form;
    var button = (form || document).querySelector("button[type=submit], input[type=submit], button:not([type])");
    if (form && form.requestSubmit) { form.requestSubmit(button && button.form === form ? button : undefined); return true; }
    if (button) { button.click(); return true; }
    return false;
  }

  // After a submit that didn't load a new page: watch the page change, then say what it shows.
  function watch(stage) {
    var tries = 0, over = movedOn(4);
    var timer = setInterval(function () {
      if (gone || !running) { clearInterval(timer); return; }   // a new page carries on
      tries += 1;
      var s = step(document), error = rejection(document);
      if (stage === "next_step" && s.kind === "password") { clearInterval(timer); running.steps += 1; go(); return; }
      if (s.kind === "code") { clearInterval(timer); needYou("code"); return; }
      if (s.kind === "captcha") { clearInterval(timer); needYou("captcha"); return; }
      if (over(s)) { clearInterval(timer); report("signed_in"); return; }
      if (error && tries > 2) { clearInterval(timer); report("site_rejected", { detail: error }); return; }
      if (tries >= 20) { clearInterval(timer); needYou("unknown_step"); }
    }, 500);
  }

  function finish(el, stage) {
    if (!running.submit) return needYou("submit");
    return report("in_progress", { stage: stage }).then(function () {
      if (!running) return;
      if (!submit(el)) return needYou("submit");
      watch(stage);
    });
  }

  // No form on the page yet: give it time to draw one before deciding what that means.
  function settle() {
    var mine = running, over = movedOn(10), looks = 0;
    var timer = setInterval(function () {
      if (gone || running !== mine) { clearInterval(timer); return; }   // a new page carries on
      var s = step(document);
      if (s.kind !== "none") { clearInterval(timer); go(); return; }
      looks += 1;
      if (!over(s)) return;
      var done = mine.steps > 1 ? "signed_in"
        : signedIn(document) || (mine.opened && turnedAway(mine.opened, location, document)) ? "already_signed_in" : null;
      // A site may take a while to send a signed-in visitor on from its sign-in page, so wait before calling on you.
      if (!done && looks < 30) return;
      clearInterval(timer);
      if (done) report(done); else needYou("unknown_step");
    }, 500);
  }

  function go() {
    if (!running) return;
    var s = step(document);
    if (s.kind === "password") {
      (s.user ? fill("username", s.user) : Promise.resolve()).then(function () { return fill("password", s.pass); })
        .then(function () { return finish(s.pass, "checking"); })
        .catch(function () { running = null; });   // the app has the reason (ended, or the page left the site)
    } else if (s.kind === "username") {
      fill("username", s.user).then(function () { return finish(s.user, "next_step"); }).catch(function () { running = null; });
    } else if (s.kind === "code") {
      needYou("code");
    } else if (s.kind === "captcha") {
      needYou("captcha");
    } else if (signedIn(document)) {
      report(running.steps > 1 ? "signed_in" : "already_signed_in");
    } else {
      settle();
    }
  }

  browser.runtime.onMessage.addListener(function (msg) {
    if (msg.op === "sign-in-probe") {
      var s = step(document);
      return Promise.resolve({ form: s.kind !== "none", signedIn: s.kind === "none" && signedIn(document) });
    }
    if (msg.op === "sign-in-watch") { watchFor(msg, true); return Promise.resolve(true); }
    if (msg.op === "sign-in-run" && typeof msg.id === "string") {
      running = { id: msg.id, submit: msg.submit !== false, steps: 1 };
      offered = true;   // an agent's sign-in fills its own way
      go();
      return Promise.resolve(true);
    }
    return undefined;
  });

  // A sign-in form you haven't started on (no user name typed, no box focused; a password box is never read), on a site you chose Always fill here for (a fill grant in Pistachio): fill the
  // user name and password, and leave submitting to you. With no grant the app says no and nothing changes.
  function autofill() {
    var s = step(document);
    var busy = function () { return document.activeElement === s.pass || (s.user && (s.user.value || document.activeElement === s.user)); };
    if (s.kind !== "password" || busy()) return;
    Promise.resolve(browser.runtime.sendMessage({ op: "autofill" })).then(function (res) {
      if (!res || !res.ok || typeof res.password !== "string" || running || !document.contains(s.pass) || busy()) return;
      if (s.user && typeof res.username === "string") { setValue(s.user, res.username); mark(s.user); }
      setValue(s.pass, res.password);
      res.password = null;
      mark(s.pass);
    }).catch(function () {});
  }
  window.PistachioSignIn.autofill = autofill;
  window.PistachioSignIn.busy = function () { return !!running; };   // an agent's sign-in is under way on this page

  // A step that has just appeared, when the page loads or later: wake the background in case an agent's sign-in is
  // waiting and nothing woke this browser yet. The first password step also asks for a fill grant, once per page.
  var seen = "none", offered = false;
  function look() {
    if (running) return;
    var s = step(document), fresh = s.kind !== "none" && s.kind !== seen;
    seen = s.kind;
    if (fresh) Promise.resolve(browser.runtime.sendMessage({ op: "sign-in-poke" })).catch(function () {});
    if (s.kind === "password" && !offered) { offered = true; autofill(); }
  }

  // A page loaded in a tab with a sign-in under way (after a step, or the sign-in page Pistachio opened) carries on.
  Promise.resolve(browser.runtime.sendMessage({ op: "sign-in-here" })).then(function (state) {
    if (state && typeof state.id === "string") {
      running = { id: state.id, submit: state.submit !== false, steps: state.steps || 1, opened: state.opened };
      go();
    } else {
      if (state && state.watch) watchFor(state.watch, false);
      look();
      // A page opened directly, as Pistachio does when the browser didn't hear it, may have no step to find: the site
      // sends you past its sign-in page when you're already signed in.
      if (!running && seen === "none" && window.top === window && !document.referrer) {
        Promise.resolve(browser.runtime.sendMessage({ op: "sign-in-poke" })).catch(function () {});
      }
      setInterval(function () { if (!document.hidden) look(); }, 1000);
    }
  }).catch(function () {});
})();

// Agent sign-in in the page (SnackStudio/pistachio#202). When an agent asks Pistachio to sign in to this site and the
// person approves, the background script picks this tab and tells this script to go on. It works out the step the
// page shows (a user name and password, a user name alone, a code, a check that you're human), asks the app for the one
// value the step needs, fills it, submits, and says what happened. It never reads a password field, and what it says
// back is a status and, when the site refuses, the site's own error text (which the app trims and masks).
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

  // Signs the page is signed in: a sign-out link or button.
  function signedIn(doc) {
    return all(doc, "a, button").some(function (el) {
      return SIGN_OUT.test(el.textContent || "") || SIGN_OUT.test(el.getAttribute && el.getAttribute("href") || "");
    });
  }

  // The site's own error message, shown near the form after a refused sign-in.
  function rejection(doc) {
    var shownErrors = all(doc, ERRORS).filter(function (el) { return el.getClientRects().length > 0 && (el.textContent || "").trim(); });
    return shownErrors.length ? shownErrors[0].textContent.replace(/\s+/g, " ").trim().slice(0, 300) : null;
  }

  window.PistachioSignIn = { step: step, signedIn: signedIn, rejection: rejection };
  if (typeof browser === "undefined" || !browser.runtime) return;

  function setValue(el, v) {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(el, v);
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.dispatchEvent(new Event("change", { bubbles: true }));
  }
  function mark(el) { try { el.style.outline = "2px solid #6a9a3c"; el.style.outlineOffset = "1px"; } catch (e) {} }

  var running = null;   // { id, submit, steps }
  var gone = false;
  window.addEventListener("pagehide", function () { gone = true; });

  function report(status, extra) {
    if (!running) return Promise.resolve();
    var message = Object.assign({ op: "sign-in-report", id: running.id, status: status }, extra || {});
    if (status !== "in_progress") running = null;
    return Promise.resolve(browser.runtime.sendMessage(message)).catch(function () {});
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
    var tries = 0;
    var timer = setInterval(function () {
      if (gone || !running) { clearInterval(timer); return; }   // a new page carries on
      tries += 1;
      var s = step(document), error = rejection(document);
      if (stage === "next_step" && s.kind === "password") { clearInterval(timer); running.steps += 1; go(); return; }
      if (s.kind === "code") { clearInterval(timer); report("needs_you", { reason: "code" }); return; }
      if (s.kind === "captcha") { clearInterval(timer); report("needs_you", { reason: "captcha" }); return; }
      if (s.kind === "none") { clearInterval(timer); report("signed_in"); return; }
      if (error && tries > 2) { clearInterval(timer); report("site_rejected", { detail: error }); return; }
      if (tries >= 20) { clearInterval(timer); report("needs_you", { reason: "unknown_step" }); }
    }, 500);
  }

  function finish(el, stage) {
    if (!running.submit) return report("needs_you", { reason: "submit" });
    return report("in_progress", { stage: stage }).then(function () {
      if (!running) return;
      if (!submit(el)) return report("needs_you", { reason: "submit" });
      watch(stage);
    });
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
      report("needs_you", { reason: "code" });
    } else if (s.kind === "captcha") {
      report("needs_you", { reason: "captcha" });
    } else if (signedIn(document) || running.steps > 1) {
      // No form: signed in already, or (after a step) the site moved on from its sign-in page.
      report(running.steps > 1 ? "signed_in" : "already_signed_in");
    } else {
      report("needs_you", { reason: "unknown_step" });
    }
  }

  browser.runtime.onMessage.addListener(function (msg) {
    if (msg.op === "sign-in-probe") {
      var s = step(document);
      return Promise.resolve({ form: s.kind !== "none", signedIn: s.kind === "none" && signedIn(document) });
    }
    if (msg.op === "sign-in-run" && typeof msg.id === "string") {
      running = { id: msg.id, submit: msg.submit !== false, steps: 1 };
      go();
      return Promise.resolve(true);
    }
    return undefined;
  });

  // A page loaded in a tab with a sign-in under way (after a step, or the sign-in page Pistachio opened) carries on.
  Promise.resolve(browser.runtime.sendMessage({ op: "sign-in-here" })).then(function (state) {
    if (state && typeof state.id === "string") {
      running = { id: state.id, submit: state.submit !== false, steps: state.steps || 1 };
      go();
    } else if (step(document).kind !== "none") {
      // A sign-in form: in case an agent's sign-in is waiting and nothing woke this browser yet.
      browser.runtime.sendMessage({ op: "sign-in-poke" });
    }
  }).catch(function () {});
})();

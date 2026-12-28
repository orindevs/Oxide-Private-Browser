"use strict";
/* Oxide Vault autofill content script.
   Shows a small Oxide pill on pages with a password field (unless the
   provider is an external manager). Fills only on tap — except the
   user's explicit auto sign-in for exactly one match, never in
   private/Tor, and never submits a form. Origin checks happen in the
   background against this tab's real URL. */
(() => {
  if (window.__oxideVaultContent) return;
  window.__oxideVaultContent = true;
  const send = (msg) => browser.runtime.sendMessage(msg).then((r) => {
    if (!r || !r.ok) throw new Error((r && r.error) ||
      "The Oxide Vault part of the browser is not answering. " +
      "Restart Oxide and try again.");
    return r.result;
  }).catch((e) => {
    const raw = String((e && e.message) || e || "");
    throw /Could not establish connection|Receiving end|No matching message handler/i.test(raw)
      ? new Error("The Oxide Vault part of the browser is not " +
          "answering. Restart Oxide and try again.")
      : e;
  });
  let state = null;       // content:matches result
  let totpState = null;   // content:totpMatches result
  let countdownTimer = null;
  let host = null, root = null, panelOpen = false, autoFilled = false;

  const pwFields = () => [...document.querySelectorAll('input[type="password"]')]
    .filter((el) => el.offsetParent !== null || el.getClientRects().length);
  function usernameField(pw) {
    const scope = pw.form || document;
    const inputs = [...scope.querySelectorAll("input")];
    const before = inputs.slice(0, inputs.indexOf(pw)).reverse();
    return before.find((el) => ["text", "email", "tel", ""].includes(el.type) &&
      !el.disabled && el.offsetParent !== null) ||
      document.querySelector('input[autocomplete="username"],input[autocomplete="email"]');
  }
  function setValue(el, value) {
    if (!el) return;
    const setter = Object.getOwnPropertyDescriptor(
      Object.getPrototypeOf(el), "value")?.set;
    if (setter) setter.call(el, value); else el.value = value;
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.dispatchEvent(new Event("change", { bubbles: true }));
  }
  const descriptor = (el) => ({ type: el.type, name: el.name, id: el.id,
    placeholder: el.placeholder, autocomplete: el.getAttribute("autocomplete"),
    ariaLabel: el.getAttribute("aria-label"), inputMode: el.inputMode,
    pattern: el.getAttribute("pattern"), maxLength: el.maxLength,
    disabled: el.disabled, readOnly: el.readOnly,
    label: el.labels && el.labels[0] ? el.labels[0].textContent : "" });
  const visible = (el) => el.offsetParent !== null || el.getClientRects().length;
  function otpFields() {
    const inputs = [...document.querySelectorAll("input")].filter(visible);
    const single = inputs.filter((el) =>
      window.OxideOtpDetect && OxideOtpDetect.isOtpField(descriptor(el)));
    if (single.length) return { fields: single, split: false };
    const boxes = inputs.filter((el) => el.maxLength === 1 &&
      ["text", "tel", "number", ""].includes(el.type));
    if (window.OxideOtpDetect &&
        OxideOtpDetect.isSplitDigitGroup(boxes.map(descriptor)))
      return { fields: boxes, split: true };
    return { fields: [], split: false };
  }
  function tintFilled(el) {
    if (!el || el.dataset.oxideFilled) return;
    el.dataset.oxideFilled = "1";
    // Pale blue-grey wash marking the field as browser-filled
    // (Chrome autofill tint); translucent so site text stays readable
    // on light and dark pages alike.
    el.style.setProperty("background-color",
      "rgba(138,180,248,.22)", "important");
    // Inset wash too, so the tint survives sites that paint their
    // own field background image/gradient over background-color.
    el.style.setProperty("box-shadow",
      "inset 0 0 0 999px rgba(138,180,248,.18)", "important");
    el.addEventListener("input", () => {
      delete el.dataset.oxideFilled;
      el.style.removeProperty("background-color");
      el.style.removeProperty("box-shadow");
    }, { once: true });
  }
  function fillCode(code) {
    const { fields, split } = otpFields();
    if (!fields.length) return false;
    if (split) fields.forEach((el, i) => setValue(el, code[i] || ""));
    else setValue(fields[0], code);
    fields.forEach(tintFilled);
    fields[Math.min(fields.length - 1, code.length - 1)]?.focus();
    return true; // fills only, never submits
  }
  function fill(username, password) {
    const pw = pwFields()[0];
    if (!pw) return;
    const user = usernameField(pw);
    setValue(user, username || "");
    setValue(pw, password || "");
    tintFilled(user); tintFilled(pw);
    pw.focus();
  }

  function ensureUi() {
    if (host) return;
    host = document.createElement("div");
    host.style.cssText = "position:fixed;right:16px;bottom:16px;z-index:2147483647";
    root = host.attachShadow({ mode: "closed" });
    root.innerHTML = `<style>
      *{box-sizing:border-box;font-family:"GoogleSansFlex",system-ui,sans-serif}
      .pill{display:flex;align-items:center;gap:8px;background:#1C1C1F;color:#F4F4F6;
        border:1px solid rgba(255,107,43,.55);border-radius:999px;padding:9px 14px;
        font-size:13px;font-weight:650;cursor:pointer;box-shadow:0 10px 30px rgba(0,0,0,.45)}
      .pill svg{width:16px;height:16px;fill:none;stroke:#FF6B2B;stroke-width:2;
        stroke-linecap:round;stroke-linejoin:round}
      .panel{position:absolute;right:0;bottom:52px;width:300px;background:#1C1C1F;
        color:#F4F4F6;border:1px solid rgba(255,255,255,.12);border-radius:16px;
        padding:14px;box-shadow:0 18px 44px rgba(0,0,0,.5)}
      .panel h3{margin:0 0 4px;font-size:14px}
      .panel p{margin:0 0 10px;font-size:12.5px;color:#9E9EA8;line-height:1.5}
      .item{display:block;width:100%;text-align:left;background:rgba(255,255,255,.05);
        color:#F4F4F6;border:1px solid rgba(255,255,255,.09);border-radius:12px;
        padding:10px 12px;margin-bottom:8px;cursor:pointer;font-size:13px}
      .item small{display:block;color:#9E9EA8;margin-top:2px}
      input{width:100%;padding:10px 12px;border-radius:10px;margin-bottom:8px;
        border:1px solid rgba(255,255,255,.16);background:rgba(0,0,0,.3);
        color:#F4F4F6;font-size:13px;outline:0}
      input:focus{border-color:#FF6B2B}
      .primary{width:100%;padding:10px;border-radius:999px;border:0;cursor:pointer;
        background:#FF6B2B;color:#1C1C1F;font-weight:700;font-size:13px}
      .ghost{width:100%;padding:9px;border-radius:999px;cursor:pointer;margin-top:8px;
        background:none;border:1px solid rgba(255,107,43,.5);color:#F4F4F6;font-size:13px}
      .err{color:#FF8A5C;font-size:12.5px;margin-top:8px;min-height:1em}
      .pill:hover{border-color:#FF6B2B;background:#242428}
      .item:hover{background:rgba(255,107,43,.12);border-color:rgba(255,107,43,.5)}
      .primary:hover{filter:brightness(1.08)}
      .ghost:hover{background:rgba(255,107,43,.10)}
      button:focus-visible{outline:2px solid #FF6B2B;outline-offset:2px}
      /* Audit batch 4 slice A: Obsidian pitch black (native mirrors
         {oxideTheme} into vault storage; host carries data-theme).
         Orange hover kept. */
      :host([data-theme="obsidian"]) .pill,
      :host([data-theme="obsidian"]) .panel{background:#050505;
        border-color:#1E1E22}
      :host([data-theme="obsidian"]) .pill{border-color:rgba(255,107,43,.55)}
      :host([data-theme="obsidian"]) .pill:hover{background:#0A0A0B;
        border-color:#FF6B2B}
    </style>
    <div class="panel" hidden></div>
    <button class="pill" type="button" aria-label="Fill with Oxide Vault">
      <svg viewBox="0 0 24 24"><rect x="5" y="11" width="14" height="9" rx="2"/>
      <path d="M8 11V8a4 4 0 0 1 8 0v3"/></svg><span>Oxide fill</span></button>`;
    document.documentElement.appendChild(host);
    try {
      const applyTheme = (t) => {
        if (t === "light" || t === "dark" || t === "obsidian")
          host.dataset.theme = t;
      };
      browser.storage.local.get("oxideTheme")
        .then((r) => applyTheme(r && r.oxideTheme)).catch(() => {});
      browser.storage.onChanged.addListener((c) => {
        if (c.oxideTheme) applyTheme(c.oxideTheme.newValue);
      });
    } catch (e) {}
    root.querySelector(".pill").addEventListener("click", () => {
      panelOpen = !panelOpen;
      // Unhide before rendering: renderPanel focuses the master
      // password input, and focus() on a still-hidden panel does
      // nothing — the user had to click the input first.
      root.querySelector(".panel").hidden = !panelOpen;
      if (panelOpen) renderPanel();
    });
  }
  const esc = (s) => String(s ?? "").replace(/[&<>"]/g,
    (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

  function renderPanel(errMsg) {
    const panel = root.querySelector(".panel");
    const isNew = pwFields().some((el) =>
      (el.getAttribute("autocomplete") || "").includes("new-password"));
    let html = "";
    if (!state) html = "<h3>Oxide Vault</h3><p>Checking…</p>";
    else if (state.provider === "bitwarden") {
      // No master-password field here, ever: this panel lives in the
      // web page, and the page could keylog anything typed into it.
      // The password is entered on the Oxide Vault page instead.
      html = state.items.length
        ? `<h3>Fill login</h3><p>Fetched for this site only. Tap to fill —
          the fetched logins are then wiped.</p>` +
          state.items.map((i) => `<button class="item" data-bw="${i.index}">
            <b>${esc(i.title)}</b><small>${esc(i.username || "No username")}</small></button>`).join("")
        : `<h3>Fetch login</h3>
        <p>Your Bitwarden master password is entered on the Oxide Vault
        page, never on a website. Oxide fetches only logins for this
        site, fills once, and stores nothing.</p>
        <button class="primary" id="open-vault">Open Oxide Vault to fetch</button>`;
    } else if (!state.exists) {
      html = `<h3>No Oxide vault yet</h3>
        <p>Create one in Settings → Passwords &amp; autofill, then logins
        you save can fill here.</p>`;
    } else if (state.locked) {
      html = `<h3>Vault is locked</h3>
        <p>Unlock on the Oxide Vault page — your master password is
        never typed into a website. Then come back and tap Oxide fill.</p>
        <button class="primary" id="open-vault">Open Oxide Vault to unlock</button>`;
    } else if (state.items.length) {
      html = `<h3>Fill login</h3><p>Saved for this site in your Oxide vault.</p>` +
        state.items.map((i) => `<button class="item" data-fill="${esc(i.id)}">
          <b>${esc(i.title)}</b><small>${esc(i.username || "No username")}</small></button>`).join("");
    } else {
      html = `<h3>No saved login for this site</h3>
        <p>Sign in and Oxide will offer to save it to your encrypted vault.</p>`;
    }
    const totpItems = (totpState && totpState.items) || [];
    if (otpFields().fields.length && totpState && totpState.exists &&
        totpState.provider === "oxide") {
      if (totpState.locked) {
        if (!state || !state.locked)
          html += `<h3 style="margin-top:12px">Fill 2FA code</h3>
            <p>Unlock your vault on the Oxide Vault page to fill the
            code for this site.</p>
            <button class="primary" id="open-vault-totp">Open Oxide Vault</button>`;
      } else if (totpItems.length) {
        html += `<h3 style="margin-top:12px">Fill 2FA code</h3>
          <p>From your Oxide vault for this site. Tap to fill — nothing
          is sent until you tap.</p>` +
          totpItems.map((i) => `<button class="item" data-totp="${esc(i.id)}">
            <b>Fill code — ${esc(i.title)}</b>
            <small>${esc(i.username || "No username")}</small></button>`).join("") +
          `<p id="totp-countdown" hidden></p>`;
      }
    }
    if (isNew && state && state.provider !== "external")
      html += `<button class="ghost" id="gen">Generate strong password</button>`;
    html += `<div class="err">${esc(errMsg || "")}</div>`;
    panel.innerHTML = html;

    panel.querySelectorAll("[data-fill]").forEach((b) =>
      b.addEventListener("click", async () => {
        try {
          const cred = await send({ type: "content:fill", id: b.dataset.fill });
          fill(cred.username, cred.password);
          panel.hidden = true; panelOpen = false;
        } catch (e) { renderPanel(e.message); }
      }));
    panel.querySelectorAll("[data-totp]").forEach((b) =>
      b.addEventListener("click", async () => {
        try {
          const res = await send({ type: "content:totpFill", id: b.dataset.totp });
          if (!fillCode(res.code)) { renderPanel("Code field not found."); return; }
          const cd = panel.querySelector("#totp-countdown");
          let left = res.secondsRemaining;
          if (cd) {
            cd.hidden = false;
            const tick = () => { cd.textContent =
              "Code filled. New code in " + left + "s — tap again if it expires."; };
            tick(); clearInterval(countdownTimer);
            countdownTimer = setInterval(() => {
              left--; if (left <= 0) { clearInterval(countdownTimer);
                cd.textContent = "Code expired — tap Fill code for a new one."; }
              else tick();
            }, 1000);
          }
        } catch (e) { renderPanel(e.message); }
      }));
    const openVault = (purpose) => async () => {
      try {
        await send({ type: "content:openVault", purpose });
        panel.hidden = true; panelOpen = false;
      } catch (e) { renderPanel(e.message); }
    };
    const ov = panel.querySelector("#open-vault");
    if (ov) ov.addEventListener("click",
      openVault(state.provider === "bitwarden" ? "bitwarden" : "unlock"));
    const ovt = panel.querySelector("#open-vault-totp");
    if (ovt) ovt.addEventListener("click", openVault("totp"));
    panel.querySelectorAll("[data-bw]").forEach((b) =>
      b.addEventListener("click", async () => {
        try {
          const cred = await send({ type: "content:bitwardenFill",
            index: Number(b.dataset.bw) });
          fill(cred.username, cred.password);
          if (cred.totpCode && otpFields().fields.length)
            fillCode(cred.totpCode);
          panel.hidden = true; panelOpen = false;
          refresh();
        } catch (e) { renderPanel(e.message); }
      }));
    const gen = panel.querySelector("#gen");
    if (gen) gen.addEventListener("click", async () => {
      try {
        const { password } = await send({ type: "content:generate", options: {} });
        pwFields().forEach((el) => { setValue(el, password); tintFilled(el); });
        panel.hidden = true; panelOpen = false;
      } catch (e) { renderPanel(e.message); }
    });
  }
  function renderPanelKeep(panel, msg) {
    const err = panel.querySelector(".err");
    if (err) err.textContent = msg;
  }

  async function refresh() {
    const hasOtp = otpFields().fields.length > 0;
    if (!pwFields().length && !hasOtp) {
      if (host) host.remove(), host = null; return;
    }
    try {
      state = await send({ type: "content:matches" });
      totpState = hasOtp ? await send({ type: "content:totpMatches" }) : null;
    } catch {
      // Background not answering: never leave a stale pill that
      // only leads to the same dead-end error on tap.
      if (host) host.remove(), host = null, root = null, panelOpen = false;
      return;
    }
    // OTP-only page with no matching TOTP login: stay out of the way.
    if (!pwFields().length && hasOtp &&
        (!totpState || totpState.provider !== "oxide" || !totpState.exists ||
         (!totpState.locked && !totpState.items.length))) {
      if (host) host.remove(), host = null; return;
    }
    if (state.provider === "external" || state.provider === "tor") {
      if (host) host.remove(), host = null; return;
    }
    ensureUi();
    const pillLabel = root.querySelector(".pill span");
    if (pillLabel) pillLabel.textContent =
      !pwFields().length && hasOtp ? "Oxide 2FA code" : "Oxide fill";
    if (state.autoSignin && !autoFilled && state.items.length === 1) {
      autoFilled = true;
      try {
        const cred = await send({ type: "content:fill", id: state.items[0].id });
        fill(cred.username, cred.password); // fills only, never submits
      } catch { /* stay manual */ }
    }
  }
  let timer = null, lastSignature = "";
  const schedule = () => {
    clearTimeout(timer);
    timer = setTimeout(() => {
      const sig = pwFields().length + "/" + otpFields().fields.length;
      if (sig === lastSignature && host) return;
      lastSignature = sig;
      refresh();
    }, 400);
  };
  new MutationObserver(schedule).observe(document.documentElement,
    { childList: true, subtree: true });
  schedule();

  // Save prompt detection: on submit, hand the candidate to the
  // background (memory only; it asks before saving unless Always).
  document.addEventListener("submit", (e) => {
    const pw = e.target.querySelector?.('input[type="password"]');
    if (!pw || !pw.value) return;
    const user = usernameField(pw);
    send({ type: "content:saveCandidate",
      username: user ? user.value : "", password: pw.value }).catch(() => {});
  }, true);
})();

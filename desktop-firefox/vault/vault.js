// Oxide Vault page — talks to background.js, which owns the unlocked
// vault in memory. This page never stores passwords or the master password.
//
// Item 19 (Qasim PC): Vault / Bitwarden / External all showed the same
// "unavailable" dead end. Causes fixed here: errors were written into
// hidden panels (lockHint while Bitwarden/External was showing, vaultHint
// inside the hidden unlocked card), External had no panel at all, a dead
// background left the page on the wrong provider with no visible reason,
// and raw connection errors were shown as-is. Now every failure is plain,
// distinct per provider, and always visible in the banner or its panel;
// External stays selectable even if the vault part is not answering,
// because External means Oxide stores and fills nothing.
"use strict";
/* Audit batch 4 slice A: native mirrors the resolved theme into
   slice storage ({oxideTheme}); applying it as html[data-theme]
   lets Obsidian pitch black differ from Dark (CSS mirror at the
   end of the stylesheet). Live via storage.onChanged. */
(function () {
  const apply = (t) => {
    if (t === "light" || t === "dark" || t === "obsidian")
      document.documentElement.dataset.theme = t;
  };
  try {
    const s = (typeof browser !== "undefined" && browser.storage)
      ? browser.storage : null;
    if (!s) return;
    s.local.get("oxideTheme").then((r) => apply(r && r.oxideTheme))
      .catch(() => {});
    s.onChanged.addListener((c) => {
      if (c.oxideTheme) apply(c.oxideTheme.newValue);
    });
  } catch (e) {}
})();

const $ = (s) => document.querySelector(s);
const providers = [...document.querySelectorAll(".provider")];
const ext = (typeof browser !== "undefined" && browser.runtime) ? browser : null;

const NOT_ANSWERING = "The Oxide Vault part of the browser is not " +
  "answering. Restart Oxide, and check in Extensions that Oxide Vault " +
  "is turned on. Your saved logins are not changed by this.";
function plainSendError(e) {
  const raw = String((e && e.message) || e || "");
  if (/Could not establish connection|Receiving end does not exist|No matching message handler|message channel closed/i.test(raw))
    return new Error(NOT_ANSWERING);
  return e instanceof Error ? e : new Error(raw || NOT_ANSWERING);
}
const SEND_TIMEOUTS = { "vault:status": 8000, "vault:getUi": 8000,
  "vault:bitwardenFetch": 90000, "vault:bitwardenCheck": 40000 };
const send = (msg) => {
  if (!ext) return Promise.reject(new Error(
    "Open this page inside Oxide to use the vault."));
  const limit = SEND_TIMEOUTS[msg.type] || 30000;
  let timer = null;
  const timeout = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error(
      "The Oxide Vault part did not answer in time. Nothing was " +
      "changed — try again, and restart Oxide if it keeps happening.")),
      limit);
  });
  return Promise.race([ext.runtime.sendMessage(msg), timeout])
    .then((r) => {
      if (!r || !r.ok)
        throw new Error((r && r.error) || NOT_ANSWERING);
      return r.result;
    })
    .catch((e) => { throw plainSendError(e); })
    .finally(() => clearTimeout(timer));
};
const esc = (s) => String(s ?? "").replace(/[&<>"']/g,
  (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;",
    "'": "&#39;" }[c]));
let ui = { provider: "oxide", server: "https://vault.bitwarden.com",
  email: "", saveMode: "Ask", autoSignin: false, neverSites: [],
  autoLockMinutes: 15 };
let editingId = null;
let editingHasTotp = false;
let pendingKey = "", pendingHidden = false, pendingEyeTimer = null;
// Re-mask the bubble password and drop its value from the page:
// revealed only on eye tap, hidden again on toggle/×/save/never,
// on lock, and after 15 seconds.
function maskPendingPassword() {
  clearTimeout(pendingEyeTimer);
  const pw = $("#pendingPassword"), eye = $("#pendingEye");
  if (pw) { pw.value = ""; pw.type = "password"; }
  if (eye) { eye.setAttribute("aria-pressed", "false");
    eye.setAttribute("aria-label", "Show password"); }
}

/* Vault-local live region (#vaultLive): lock-state changes are
   announced even though they are not hint text. Hint/banner/chip
   elements are themselves role=status/alert + aria-live. */
function announce(msg) {
  const el = $("#vaultLive"); if (!el || !msg) return;
  el.textContent = "";
  setTimeout(() => { el.textContent = msg; }, 30);
}
/* aria-invalid on the fields an error is about; cleared as soon
   as the user edits any field. Errors stay tied to fields via
   aria-describedby -> the hint element in vault.html. */
function markInvalid(ids) {
  ids.forEach((id) => { const el = $("#" + id);
    if (el && !el.hidden) el.setAttribute("aria-invalid", "true"); });
}
document.addEventListener("input", (e) => {
  if (e.target && e.target.removeAttribute)
    e.target.removeAttribute("aria-invalid");
});
/* Backup/change-password gating: export, CSV import and changing
   the master password need an unlocked vault, so they stay
   disabled (with the reason in #backupHint/#changePwSub) until
   refresh() proves the vault is open. Importing a backup stays
   enabled while locked: it is the restore path and needs the
   backup's own master password. */
let vaultLocked = true;
const GATED = ["exportBtn", "importCsvBtn", "changePwBtn",
  "newMasterPw", "newMasterPwConfirm"];
function syncVaultGates(locked) {
  vaultLocked = !!locked;
  GATED.forEach((id) => { const el = $("#" + id);
    if (el) el.disabled = vaultLocked; });
  const bh = $("#backupHint");
  if (bh) bh.textContent = vaultLocked
    ? "Unlock the vault first to export a backup or import a CSV " +
      "— those buttons stay off until then. Importing a backup " +
      "works while locked and needs that backup's master " +
      "password in the field above."
    : "Vault is unlocked: export and CSV import are available. " +
      "Importing a backup needs that backup's master password " +
      "in the field above and replaces this vault.";
}
function hint(id, msg) {
  const el = $(id); if (!el) return;
  el.textContent = msg || ""; el.classList.toggle("show", !!msg);
}
// Errors about the Oxide vault must be visible whether the locked or
// the unlocked card is showing (export/import/change-password live
// outside both cards and used to fail invisibly while locked). Write
// only the visible card's hint and clear the other, so a stale error
// never greets the user after locking/unlocking.
function vaultHint(msg) {
  const open = !$("#vaultOpenCard").hidden;
  hint(open ? "#vaultHint" : "#lockHint", msg);
  hint(open ? "#lockHint" : "#vaultHint", "");
}
async function copyText(text) {
  try { await navigator.clipboard.writeText(text); return true; }
  catch { /* fall through to the legacy path */ }
  try {
    const ta = document.createElement("textarea");
    ta.value = text; ta.style.position = "fixed"; ta.style.opacity = "0";
    document.body.appendChild(ta); ta.select();
    const ok = document.execCommand("copy");
    ta.remove(); return ok;
  } catch { return false; }
}
function banner(msg) {
  const b = $("#providerBanner");
  $("#providerBannerText").textContent = msg || "";
  b.hidden = !msg;
}
async function busy(btn, fn) {
  if (btn.disabled) return;
  const label = btn.innerHTML; // icon buttons (eye) keep their SVG
  btn.disabled = true; btn.classList.add("busy");
  try { return await fn(); }
  finally { btn.disabled = GATED.includes(btn.id) ? vaultLocked : false;
    btn.classList.remove("busy");
    btn.innerHTML = label; }
}
function syncControls() {
  $("#server").value = ui.server || "";
  $("#email").value = ui.email || "";
  $("#saveMode").value = ui.saveMode || "Ask";
  syncSaveModeSub();
  $("#autoSignin").setAttribute("aria-checked", String(!!ui.autoSignin));
  $("#neverSites").value = (ui.neverSites || []).join("\n");
  syncNeverEmpty();
  $("#autoLock").value = String(ui.autoLockMinutes ?? 15);
}
// Returns true when saved. On failure the controls go back to the
// saved values so a toggle/dropdown never lies about what is stored —
// except External: choosing it must work even when the vault part is
// not answering, because it only means "Oxide fills nothing".
async function persist(patch) {
  const before = ui;
  ui = { ...ui, ...patch };
  if (!ext) { ui = before; syncControls(); return false; }
  try {
    ui = await send({ type: "vault:setUi", patch });
    banner("");
    return true;
  } catch (e) {
    if (patch.provider === "external") {
      ui = { ...before, provider: "external" };
      banner("External manager is chosen on this page, so Oxide " +
        "stores and fills nothing. It could not be saved for next " +
        "time because the Oxide Vault part is not answering — " +
        "restart Oxide and choose External again to save it.");
      return false;
    }
    ui = before;
    if (patch.provider) select(before.provider, false);
    syncControls();
    banner(e.message);
    hint("#hint", patch.provider === "bitwarden" ? e.message : "");
    return false;
  }
}
function select(name, save = true) {
  providers.forEach((p) => {
    const on = p.dataset.provider === name;
    p.classList.toggle("selected", on);
    p.setAttribute("aria-checked", on);
    p.tabIndex = on ? 0 : -1;
  });
  $("#bitwardenPanel").hidden = name !== "bitwarden";
  $("#oxidePanel").hidden = name !== "oxide";
  $("#externalPanel").hidden = name !== "external";
  $("#statusChip").textContent =
    name === "bitwarden" ? "Fetch on tap · nothing stored" :
    name === "oxide" ? "Encrypted on this computer" :
    "External manager · Oxide fills nothing";
  if (save) persist({ provider: name });
}
providers.forEach((p, i) => {
  p.addEventListener("click", () => select(p.dataset.provider));
  p.addEventListener("keydown", (e) => {
    if (!["ArrowDown", "ArrowRight", "ArrowUp", "ArrowLeft"].includes(e.key))
      return;
    e.preventDefault();
    const step = (e.key === "ArrowDown" || e.key === "ArrowRight") ? 1 : -1;
    const next = providers[(i + step + providers.length) % providers.length];
    next.focus(); select(next.dataset.provider);
  });
});
$("#providerRetry").addEventListener("click", () => refresh());

async function refresh() {
  if (!ext) {
    banner("Open this page inside Oxide to use the vault. " +
      "External manager can still be read about below.");
    select(ui.provider, false);
    return;
  }
  let st;
  try { st = await send({ type: "vault:status" }); }
  catch (e) {
    // Keep the provider tabs working and say plainly what failed,
    // per provider, instead of one shared "unavailable".
    banner(e.message + " You can still choose External manager " +
      "above — that needs no vault at all.");
    $("#statusChip").textContent = "Vault part not answering";
    return;
  }
  banner("");
  ui = st.ui;
  select(ui.provider, false);
  syncControls();
  // Fill request from a login page: master password is typed HERE.
  const fr = st.fillRequest;
  $("#fillBanner").hidden = !fr;
  $("#bwFetchRow").hidden = !(fr && fr.purpose === "bitwarden");
  $("#bwIdleRow").hidden = !!(fr && fr.purpose === "bitwarden");
  if (fr) {
    $("#fillTitle").textContent = fr.purpose === "bitwarden"
      ? "Fetch a login for " + fr.host
      : "Unlock to fill a login for " + fr.host;
    $("#fillSub").textContent = fr.purpose === "bitwarden"
      ? "Enter your Bitwarden master password below, fetch, then go back to the login tab and tap Oxide fill."
      : st.locked
        ? "Enter your master password below, then go back to the login tab and tap Oxide fill."
        : "Vault is unlocked — go back to the login tab and tap Oxide fill.";
    if (fr.purpose === "bitwarden") select("bitwarden", false);
    else select("oxide", false);
  }
  // Save-password bubble (non-modal): × hides it and leaves a
  // reminder row, like Chrome leaving the key icon. The pending
  // password itself is never in status — masked until eye tap.
  const pend = st.pendingSave;
  const pendKey = pend ? pend.title + "\n" + pend.username : "";
  if (pendKey !== pendingKey) { pendingKey = pendKey; pendingHidden = false; }
  $("#pendingSave").hidden = !pend || pendingHidden;
  $("#pendingReminder").hidden = !pend || !pendingHidden;
  if (pend) {
    $("#pendingTitle").textContent = pend.update
      ? "Update password?" : "Save password?";
    $("#pendingSub").textContent = pend.title +
      " · held in memory only until you decide" +
      (st.locked ? " · unlock the vault first to save" : "");
    $("#pendingReminderTitle").textContent =
      "Save password for " + pend.title + "?";
    if (document.activeElement !== $("#pendingUsername"))
      $("#pendingUsername").value = pend.username || "";
    const names = [...new Set([pend.username, ...(pend.usernames || [])]
      .filter(Boolean))];
    $("#pendingUsernames").innerHTML = names
      .map((n) => `<option value="${esc(n)}"></option>`).join("");
    if (st.locked) maskPendingPassword();
  } else {
    maskPendingPassword();
    $("#pendingUsername").value = "";
  }
  // lock state
  $("#vaultLockedCard").hidden = !st.locked;
  $("#vaultOpenCard").hidden = st.locked;
  $("#lockTitle").textContent = st.exists ? "Vault is locked" : "Create your Oxide vault";
  $("#lockSub").textContent = st.exists
    ? "Enter your master password to see saved logins. It is never stored."
    : "Choose a master password (8+ characters). Logins are encrypted with it on this computer — if you forget it, the vault cannot be opened.";
  $("#unlockBtn").textContent = st.exists ? "Unlock" : "Create vault";
  $("#masterPwConfirm").hidden = !!st.exists;
  const confirmField = $("#masterPwConfirmField");
  if (confirmField) confirmField.hidden = !!st.exists;
  if (vaultLocked !== !!st.locked)
    announce(st.locked ? "Vault locked." : "Vault unlocked.");
  syncVaultGates(st.locked);
  if (!st.locked) await drawList();
}
async function drawList() {
  const query = $("#vaultSearch").value.trim();
  const { items } = await send({ type: "vault:list", query });
  $("#vaultCount").textContent = items.length
    ? items.length + (items.length === 1 ? " saved login" : " saved logins")
    : query ? "No matches" : "No saved logins yet";
  $("#loginList").innerHTML = items.length ? items.map((i) => `
    <div class="row login-row">
      <span class="grow"><strong>${esc(i.title)}</strong>
      <small>${esc(i.username || "No username")} · ••••••••${i.url ? " · " + esc(i.url) : ""}${i.hasTotp ? " · 2FA saved" : ""}</small></span>
      <button class="ghost" type="button" data-copy="${esc(i.id)}">Copy password</button>
      ${i.hasTotp ? `<button class="ghost" type="button" data-totp="${esc(i.id)}">Copy 2FA code</button>` : ""}
      <button class="ghost" type="button" data-edit="${esc(i.id)}"
        data-title="${esc(i.title)}" data-url="${esc(i.url)}"
        data-user="${esc(i.username)}" data-notes="${esc(i.notes)}"
        data-hastotp="${i.hasTotp ? "1" : ""}">Edit</button>
      <button class="ghost danger" type="button" data-del="${esc(i.id)}">Remove</button>
    </div>`).join("")
    : query
      ? `<div class="row"><span class="grow"><small>No saved logins match “${esc(query)}”. Try a different search.</small></span></div>`
      : `<div class="row"><span class="grow"><small>Logins you save will appear here. Add one, import a CSV, or sign in on a site and accept the save prompt.</small></span></div>`;
  $("#loginList").querySelectorAll("[data-copy]").forEach((b) =>
    b.addEventListener("click", () => busy(b, async () => {
      try {
        const { password } = await send({ type: "vault:reveal", id: b.dataset.copy });
        if (await copyText(password))
          vaultHint("Password copied. It stays on your clipboard until you copy something else.");
        else
          vaultHint("Copying was blocked by the browser. Tap Edit " +
            "to see the password here and type it where you need it.");
      } catch (e) { vaultHint(e.message); }
    })));
  $("#loginList").querySelectorAll("[data-totp]").forEach((b) =>
    b.addEventListener("click", () => busy(b, async () => {
      try {
        // Only the current code is copied — the setup key never
        // leaves the encrypted vault and is never shown again.
        const { code, secondsRemaining } =
          await send({ type: "vault:totpCode", id: b.dataset.totp });
        if (await copyText(code))
          vaultHint("2FA code copied. It changes in " + secondsRemaining +
            " seconds — paste it now, or copy again for a fresh code.");
        else
          // The code itself may be shown on this secure page (the
          // setup key never is) so a blocked clipboard is not a
          // dead end.
          vaultHint("Copying was blocked, so here is the code: " +
            code + " — it changes in " + secondsRemaining + " seconds.");
      } catch (e) { vaultHint(e.message); }
    })));
  $("#loginList").querySelectorAll("[data-del]").forEach((b) =>
    b.addEventListener("click", async () => {
      if (!b.dataset.armed) {
        b.dataset.armed = "1"; b.textContent = "Remove for good?";
        setTimeout(() => { delete b.dataset.armed;
          b.textContent = "Remove"; }, 5000);
        return;
      }
      try {
        await send({ type: "vault:delete", id: b.dataset.del });
        await refresh();
      } catch (e) { vaultHint(e.message); }
    }));
  $("#loginList").querySelectorAll("[data-edit]").forEach((b) =>
    b.addEventListener("click", () => busy(b, async () => {
      try {
        editingId = b.dataset.edit;
        editingHasTotp = !!b.dataset.hastotp;
        $("#fTitle").value = b.dataset.title; $("#fUrl").value = b.dataset.url;
        $("#fUser").value = b.dataset.user; $("#fNotes").value = b.dataset.notes;
        $("#fTotp").value = "";
        $("#fTotp").placeholder = editingHasTotp
          ? "New 2FA setup key (blank keeps the saved one)"
          : "2FA setup key or otpauth:// link (optional)";
        $("#removeTotp").checked = false;
        $("#removeTotpRow").hidden = !editingHasTotp;
        const { password } = await send({ type: "vault:reveal", id: editingId });
        $("#fPw").value = password;
        $("#loginForm").hidden = false; $("#fTitle").focus();
      } catch (e) { vaultHint(e.message); }
    })));
}

$("#unlockBtn").addEventListener("click", () => busy($("#unlockBtn"),
  async () => {
    const pw = $("#masterPw").value;
    try {
      const st = await send({ type: "vault:status" });
      if (!pw) throw new Error(st.exists
        ? "Type your master password to unlock the Oxide vault."
        : "Choose a master password of at least 8 characters.");
      if (!st.exists && pw !== $("#masterPwConfirm").value)
        throw new Error("Those master passwords do not match. Type the same one twice.");
      $("#unlockBtn").textContent = st.exists ? "Unlocking…" : "Creating…";
      await send({ type: st.exists ? "vault:unlock" : "vault:create", password: pw });
      $("#masterPw").value = ""; $("#masterPwConfirm").value = "";
      vaultHint("");
      await refresh();
    } catch (e) {
      markInvalid(["masterPw", "masterPwConfirm"]);
      vaultHint(e.message);
    }
  }));
["masterPw", "masterPwConfirm"].forEach((id) =>
  $("#" + id).addEventListener("keydown", (e) => {
    if (e.key === "Enter") $("#unlockBtn").click();
  }));
$("#lockBtn").addEventListener("click", () => busy($("#lockBtn"), async () => {
  try { await send({ type: "vault:lock" }); await refresh(); vaultHint(""); }
  catch (e) { vaultHint(e.message); }
}));
let searchTimer = null;
$("#vaultSearch").addEventListener("input", () => {
  clearTimeout(searchTimer);
  searchTimer = setTimeout(() =>
    drawList().catch((e) => vaultHint(e.message)), 150);
});
function openForm() {
  $("#loginForm").hidden = false; $("#fTitle").focus();
}
function closeForm() {
  $("#loginForm").hidden = true; editingId = null; editingHasTotp = false;
  ["fTitle", "fUrl", "fUser", "fPw", "fNotes", "fTotp"]
    .forEach((id) => { $("#" + id).value = ""; });
  $("#fPw").type = "password";
  $("#removeTotp").checked = false;
  $("#removeTotpRow").hidden = true;
}
$("#addBtn").addEventListener("click", () => {
  closeForm();
  $("#fTotp").placeholder = "2FA setup key or otpauth:// link (optional)";
  openForm();
});
$("#formCancel").addEventListener("click", closeForm);
$("#genBtn").addEventListener("click", () => busy($("#genBtn"), async () => {
  try {
    const { password } = await send({ type: "vault:generate", options: {} });
    $("#fPw").type = "text"; $("#fPw").value = password;
  } catch (e) { vaultHint(e.message); }
}));
$("#loginForm").addEventListener("submit", async (e) => {
  e.preventDefault();
  const item = { title: $("#fTitle").value, url: $("#fUrl").value,
    username: $("#fUser").value, password: $("#fPw").value,
    notes: $("#fNotes").value,
    totpInput: $("#fTotp").value.trim() || undefined,
    removeTotp: editingHasTotp && $("#removeTotp").checked };
  await busy($("#formSave"), async () => {
    try {
      if (editingId) await send({ type: "vault:update", id: editingId, item });
      else await send({ type: "vault:add", item });
      closeForm();
      vaultHint(item.totpInput
        ? "Saved, encrypted on this computer, with 2FA. The setup key will not be shown again."
        : "Saved, encrypted on this computer.");
      await refresh();
    } catch (err) {
      markInvalid([!item.title && "fTitle", !item.password && "fPw"]
        .filter(Boolean));
      vaultHint(err.message);
    }
  });
});
$("#pendingConfirm").addEventListener("click", () =>
  busy($("#pendingConfirm"), async () => {
    try {
      await send({ type: "vault:confirmSave",
        username: $("#pendingUsername").value });
      maskPendingPassword();
      select("oxide"); await refresh();
      vaultHint("Saved, encrypted on this computer.");
    } catch (e) { hint("#pendingHint", e.message); }
  }));
$("#pendingNever").addEventListener("click", () =>
  busy($("#pendingNever"), async () => {
    try {
      const st = await send({ type: "vault:neverSave" });
      maskPendingPassword();
      await refresh(); // Never Saved list now shows the site
      banner("Oxide will not offer to save logins for " +
        (st.neverHost || "this site") + " again. Remove it under " +
        "Saving → Never Saved to change this.");
    } catch (e) { hint("#pendingHint", e.message); }
  }));
// × is "not now", not a decision: hide the bubble, keep the pending
// save, leave the reminder row (Chrome leaves the key icon).
$("#pendingDismiss").addEventListener("click", () => {
  maskPendingPassword();
  pendingHidden = true;
  $("#pendingSave").hidden = true;
  $("#pendingReminder").hidden = false;
});
$("#pendingReview").addEventListener("click", () => {
  pendingHidden = false;
  $("#pendingReminder").hidden = true;
  $("#pendingSave").hidden = false;
  $("#pendingUsername").focus();
});
$("#pendingUsernameChevron").addEventListener("click", () => {
  const input = $("#pendingUsername");
  input.focus();
  // Native dropdown where supported; typing/filtering works either way.
  try { input.showPicker && input.showPicker(); } catch { /* focus is enough */ }
});
$("#pendingEye").addEventListener("click", () =>
  busy($("#pendingEye"), async () => {
    const eye = $("#pendingEye"), pw = $("#pendingPassword");
    if (eye.getAttribute("aria-pressed") === "true") {
      maskPendingPassword(); return;
    }
    try {
      const { password } = await send({ type: "vault:pendingReveal" });
      pw.value = password; pw.type = "text";
      eye.setAttribute("aria-pressed", "true");
      eye.setAttribute("aria-label", "Hide password");
      hint("#pendingHint", "");
      clearTimeout(pendingEyeTimer);
      pendingEyeTimer = setTimeout(maskPendingPassword, 15000);
    } catch (e) {
      hint("#pendingHint", /locked/i.test(e.message)
        ? "Unlock the vault first to see this password. " +
          "It stays masked until then."
        : e.message);
    }
  }));

// backup / import
$("#exportBtn").addEventListener("click", () => busy($("#exportBtn"),
  async () => {
    try {
      const { filename, text } = await send({ type: "vault:export" });
      const a = document.createElement("a");
      a.href = URL.createObjectURL(new Blob([text], { type: "application/json" }));
      a.download = filename; a.click();
      setTimeout(() => URL.revokeObjectURL(a.href), 5000);
      vaultHint("Encrypted backup downloaded. It needs your master password to open.");
    } catch (e) { vaultHint(e.message); }
  }));
let fileMode = null;
$("#importBackupBtn").addEventListener("click", () => {
  fileMode = "backup"; $("#fileInput").accept = ".json,application/json";
  $("#fileInput").click();
});
$("#importCsvBtn").addEventListener("click", () => {
  fileMode = "csv"; $("#fileInput").accept = ".csv,text/csv";
  $("#fileInput").click();
});
$("#fileInput").addEventListener("change", async (e) => {
  const file = e.target.files[0]; e.target.value = "";
  if (!file) return;
  if (file.size > 24 * 1024 * 1024) {
    vaultHint("That file is too large to import."); return;
  }
  const text = await file.text();
  try {
    if (fileMode === "csv") {
      const r = await send({ type: "vault:importCsv", text });
      vaultHint(`Imported ${r.added} logins (${r.skipped} duplicates skipped).`);
    } else {
      // Dedicated field (the master-password field above is hidden
      // while unlocked, which used to make this instruction a dead
      // end). Never prompt(): it shows the password in plaintext.
      const pw = $("#importPw").value;
      if (!pw) {
        vaultHint("Type the backup's master password in the " +
          "“Backup master password” field, then import again.");
        markInvalid(["importPw"]);
        $("#importPw").focus(); return;
      }
      if (!confirm("This replaces the vault already on this device. Continue?"))
        return;
      await send({ type: "vault:importRecord", text, password: pw,
        confirmReplace: true });
      $("#importPw").value = "";
      vaultHint("Backup restored and unlocked.");
    }
    await refresh();
  } catch (err) { vaultHint(err.message); }
});
$("#autoLock").addEventListener("change", (e) =>
  persist({ autoLockMinutes: Number(e.target.value) }));
$("#changePwBtn").addEventListener("click", () => busy($("#changePwBtn"),
  async () => {
    try {
      if (!$("#newMasterPw").value)
        throw new Error("Type a new master password of at least 8 characters.");
      if ($("#newMasterPw").value !== $("#newMasterPwConfirm").value)
        throw new Error("Those new master passwords do not match. Type the same one twice.");
      await send({ type: "vault:changePassword", password: $("#newMasterPw").value });
      $("#newMasterPw").value = ""; $("#newMasterPwConfirm").value = "";
      vaultHint("Master password changed and vault re-encrypted.");
    } catch (e) {
      markInvalid(["newMasterPw", "newMasterPwConfirm"]);
      vaultHint(e.message);
    }
  }));

// saving settings
["server", "email"].forEach((id) => $("#" + id).addEventListener("change", () =>
  persist({ server: $("#server").value.trim(), email: $("#email").value.trim() })));
const SAVE_MODE_SUBS = {
  Ask: "Ask before saving a new login. Nothing is saved until you " +
    "choose Save, and Never adds the site to Never Saved below.",
  Always: "Save new logins without asking, when the vault is " +
    "unlocked. Sites in Never Saved are still never saved.",
  Never: "Never offer to save a login. Logins you add yourself " +
    "still fill as usual.",
};
function syncSaveModeSub() {
  const el = $("#saveModeSub");
  if (el) el.textContent = SAVE_MODE_SUBS[$("#saveMode").value] ||
    SAVE_MODE_SUBS.Ask;
}
$("#saveMode").addEventListener("change", (e) => {
  syncSaveModeSub();
  persist({ saveMode: e.target.value });
});
function syncNeverEmpty() {
  const empty = !$("#neverSites").value.split("\n")
    .map((x) => x.trim()).filter(Boolean).length;
  const el = $("#neverEmpty");
  if (el) el.hidden = !empty;
}
$("#neverSites").addEventListener("input", syncNeverEmpty);
$("#neverSites").addEventListener("change", (e) => persist({
  neverSites: e.target.value.split("\n").map((s) => s.trim()).filter(Boolean) }));
$("#autoSignin").addEventListener("click", (e) => {
  const t = e.currentTarget;
  const on = t.getAttribute("aria-checked") !== "true";
  t.setAttribute("aria-checked", on);
  persist({ autoSignin: on }); // reverts the toggle if saving fails
});

// Bitwarden: real reachability probe (no credentials sent). Asks for the
// server host permission first so fetch-on-tap can reach it later.
async function grantBitwardenOrigins(server) {
  let origins = [];
  try {
    origins = (await send({ type: "vault:bitwardenOrigins", server })).origins;
  } catch (e) { throw e; } // invalid address: plain error from background
  if (!ext.permissions || !origins.length) return;
  let granted = false;
  try { granted = await ext.permissions.request({ origins }); }
  catch { granted = false; }
  if (!granted)
    throw new Error("Oxide was not allowed to reach that Bitwarden " +
      "server, so nothing was fetched. Tap again and allow access " +
      "to the server when Oxide asks.");
}
$("#testBtn").addEventListener("click", () => busy($("#testBtn"), async () => {
  const server = $("#server").value.trim();
  if (!server) { markInvalid(["server"]);
    hint("#hint", "Type the Bitwarden server address first."); return; }
  if (!await persist({ server, email: $("#email").value.trim() })) return;
  try {
    await grantBitwardenOrigins(server);
    $("#testBtn").textContent = "Checking…";
    const r = await send({ type: "vault:bitwardenCheck", server });
    hint("#hint", r.message || (r.reachable
      ? "Server answered. On a login page, tap Oxide fill."
      : "Server answered with an error (" + r.status + "). Check the address."));
  } catch (e) {
    markInvalid(["server"]);
    hint("#hint", e.message);
  }
  if (!$("#email").value.trim())
    hint("#hint", $("#hint").textContent + " Add your account email to finish setup.");
}));

refresh();

const TFA_LABELS = { 0: "authenticator app", 1: "email",
  3: "YubiKey" };
$("#bwFetchBtn").addEventListener("click", () => busy($("#bwFetchBtn"),
  async () => {
    try {
      if (!$("#bwMasterPw").value)
        throw new Error("Type your Bitwarden master password here, " +
          "on the Oxide Vault page.");
      if (!$("#email").value.trim())
        throw new Error("Add your Bitwarden account email above first.");
      if (!await persist({ server: $("#server").value.trim(),
          email: $("#email").value.trim() })) return;
      await grantBitwardenOrigins($("#server").value.trim());
      $("#bwFetchBtn").textContent = "Fetching…";
      const r = await send({ type: "vault:bitwardenFetch",
        password: $("#bwMasterPw").value,
        twoFactorToken: $("#bwTfa").value || undefined,
        twoFactorProvider: Number($("#bwTfaProvider").value || 0) });
      if (r.need2fa) {
        const usable = (r.need2fa || []).filter((p) => p in TFA_LABELS);
        if (!usable.length) {
          hint("#hint", "Bitwarden asked for a two-factor type Oxide " +
            "cannot type here (for example Duo or a security key " +
            "prompt). Use your authenticator app code if your " +
            "account has one, or sign in with the Bitwarden app.");
          return;
        }
        const sel = $("#bwTfaProvider");
        [...sel.options].forEach((o) =>
          { o.hidden = !usable.includes(Number(o.value)); });
        sel.value = String(usable[0]);
        sel.hidden = usable.length < 2;
        hint("#hint", "Bitwarden needs your " +
          TFA_LABELS[usable[0]] + " code. Type your master " +
          "password and the code, then tap Fetch again.");
        $("#bwTfa").focus(); return;
      }
      hint("#hint", r.fetched
        ? "Fetched " + r.fetched + " login(s) for " + r.host +
          ". Go back to the login tab and tap Oxide fill."
        : "No Bitwarden login matches " + r.host + "." +
          (r.skippedOrg ? " (" + r.skippedOrg +
            " organisation logins are not fetched.)" : ""));
    } catch (e) {
      markInvalid(["bwMasterPw",
        !$("#email").value.trim() && "email"].filter(Boolean));
      hint("#hint", e.message);
    }
    finally {
      // Master password never lingers in the field, win or lose.
      $("#bwMasterPw").value = "";
    }
  }));
$("#bwMasterPw").addEventListener("keydown", (e) => {
  if (e.key === "Enter") $("#bwFetchBtn").click();
});

// Split + updater harness driver. Appended to a COPY of oxide.cfg by
// run-split-harness.sh (never shipped). Drives the real OxideNative
// split API in the compiled ESR and records assertions in the
// oxide.harness.result pref (base64), which the runner extracts.
(function () {
  const Services = globalThis.Services;
  if (!Services) return;
  const out = [];
  const check = (name, cond, extra) =>
    out.push((cond ? "PASS " : "FAIL ") + name + (extra ? " :: " + extra : ""));
  Services.obs.addObserver({
    observe(subject) {
      subject.addEventListener("load", async () => {
        const win = subject, doc = win.document;
        try {
          if (doc.documentElement.getAttribute("windowtype") !== "navigator:browser") return;
          const sleep = (ms) => new Promise((r) => win.setTimeout(r, ms));
          await sleep(1500);
          check("OxideNative loaded", !!globalThis.OxideNative);
          check("OxideCore exported", !!globalThis.OxideCore);
          const sys = Services.scriptSecurityManager.getSystemPrincipal();
          const load = (browser, title) => browser.loadURI(
            Services.io.newURI("data:text/html,<title>" + title +
              "</title><h1>" + title + "</h1>"), { triggeringPrincipal: sys });
          load(win.gBrowser.selectedBrowser, "LEFTPANE");
          await sleep(1200);

          // Open in-window split with a second live page.
          const opened = globalThis.OxideNative.split.open(win,
            "data:text/html,<title>RIGHTPANE</title><h1>RIGHTPANE</h1>");
          await sleep(2500);
          const pane = doc.getElementById("oxide-split-pane");
          const right = doc.getElementById("oxide-split-browser");
          const tabbox = doc.getElementById("tabbrowser-tabbox");
          check("split.open returned true", opened === true);
          check("right pane in same window DOM", !!pane && !!right);
          check("right page live", right && right.contentTitle === "RIGHTPANE",
            right && right.contentTitle);
          check("left page still live",
            win.gBrowser.selectedBrowser.contentTitle === "LEFTPANE",
            win.gBrowser.selectedBrowser.contentTitle);
          const lr = tabbox.getBoundingClientRect();
          const rr = pane.getBoundingClientRect();
          check("panes side by side, left first",
            lr.left < rr.left && Math.abs(lr.right - rr.left) < 12,
            "left=" + Math.round(lr.width) + " right=" + Math.round(rr.width));
          check("initial ratio is 50/50", Math.abs(lr.width - rr.width) < 12,
            "left=" + Math.round(lr.width) + " right=" + Math.round(rr.width));
          check("right pane not private in normal window",
            right.loadContext.usePrivateBrowsing === false);

          // Divider ratio.
          globalThis.OxideNative.split.setRatio(win, 0.3);
          await sleep(400);
          const lr2 = tabbox.getBoundingClientRect().width;
          const rr2 = pane.getBoundingClientRect().width;
          check("ratio 0.3 applied", lr2 < rr2 * 0.6,
            "left=" + Math.round(lr2) + " right=" + Math.round(rr2));
          check("ratio persisted",
            Services.prefs.getIntPref("oxide.split.ratio", 0) === 30);

          // Swap sides (both reload).
          globalThis.OxideNative.split.swap(win);
          await sleep(2500);
          check("swap: left now RIGHTPANE",
            win.gBrowser.selectedBrowser.contentTitle === "RIGHTPANE",
            win.gBrowser.selectedBrowser.contentTitle);
          check("swap: right now LEFTPANE",
            right.contentTitle === "LEFTPANE", right.contentTitle);

          // Split surface + About update surface render.
          globalThis.OxideNative.open(win, "split");
          await sleep(600);
          let panelText = (doc.getElementById("oxide-native-root") || {}).textContent || "";
          check("split surface labels tiling fallback honestly",
            panelText.includes("Two-window tiling") &&
            panelText.includes("not in-window split view"));
          globalThis.OxideNative.open(win, "about");
          await sleep(600);
          panelText = (doc.getElementById("oxide-native-root") || {}).textContent || "";
          check("about shows update check + IP disclosure",
            panelText.includes("Check for updates") &&
            panelText.includes("IP address"));
          globalThis.OxideNative.close(win);

          // Keyboard toggle closes, then state restore reopens.
          win.dispatchEvent(new win.KeyboardEvent("keydown",
            { key: "|", ctrlKey: true, shiftKey: true, bubbles: true }));
          await sleep(400);
          check("Ctrl+Shift+\\ closes split",
            !globalThis.OxideNative.split.isOpen(win) &&
            !doc.getElementById("oxide-split-pane"));
          check("tabbox style restored (no flex left behind)",
            !/flex/.test(tabbox.getAttribute("style") || ""),
            tabbox.getAttribute("style"));
          Services.prefs.setBoolPref("oxide.split.open", true);
          Services.prefs.setStringPref("oxide.split.rightUrl",
            "data:text/html,<title>RESTORED</title><h1>RESTORED</h1>");
          // restore() is install-time; simulate next launch by calling
          // the same open path it uses, with the persisted prefs.
          globalThis.OxideNative.split.open(win,
            Services.prefs.getStringPref("oxide.split.rightUrl", ""));
          await sleep(2000);
          const right2 = doc.getElementById("oxide-split-browser");
          check("state restore reopens right page",
            !!right2 && right2.contentTitle === "RESTORED",
            right2 && right2.contentTitle);
          globalThis.OxideNative.split.close(win);

          // Updater: throttle (no network) + Ed25519 verify round-trip
          // with a throwaway keypair, exactly the shipped code path.
          Services.prefs.setStringPref("oxide.update.lastCheck", String(Date.now()));
          const throttled = await globalThis.OxideNative.updater.check(win, false);
          check("updater daily throttle, no network",
            throttled.status === "throttled", throttled.status);
          const kp = await win.crypto.subtle.generateKey(
            { name: "Ed25519" }, true, ["sign", "verify"]);
          const rawPub = await win.crypto.subtle.exportKey("raw", kp.publicKey);
          const b64 = (buf) => win.btoa(String.fromCharCode(...new Uint8Array(buf)));
          Services.prefs.setStringPref("oxide.update.publicKey", b64(rawPub));
          const manifest = new win.TextEncoder().encode('{"product":"oxide-desktop"}');
          const sig = await win.crypto.subtle.sign(
            { name: "Ed25519" }, kp.privateKey, manifest);
          const good = await globalThis.OxideNative.updater.verifyManifest(
            win, manifest, b64(sig));
          check("updater Ed25519 verify accepts good signature", good.ok, good.why);
          const tampered = new win.TextEncoder().encode('{"product":"evil"}');
          const bad = await globalThis.OxideNative.updater.verifyManifest(
            win, tampered, b64(sig));
          check("updater Ed25519 verify refuses tampered manifest",
            !bad.ok, bad.why);
          Services.prefs.clearUserPref("oxide.update.publicKey");
          const noKey = await globalThis.OxideNative.updater.verifyManifest(
            win, manifest, b64(sig));
          check("updater fails closed with no key in build",
            !noKey.ok && /no update signing key/.test(noKey.why), noKey.why);
        } catch (e) {
          out.push("FAIL driver exception :: " + e + " " + (e.stack || ""));
        }
        try {
          Services.prefs.setStringPref("oxide.harness.result",
            win.btoa(unescape(encodeURIComponent(out.join("\n")))));
        } catch (e) {}
        win.setTimeout(() => {
          try { Services.startup.quit(Services.startup.eForceQuit); } catch (e) {}
        }, 400);
      }, { once: true });
    },
  }, "chrome-document-global-created");
})();

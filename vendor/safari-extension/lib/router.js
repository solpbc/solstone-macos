// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

(function () {
  "use strict";

  const Blocks = globalThis.SolstoneBlocks;
  const DB = globalThis.SolstoneDB;
  const Gate = globalThis.SolstoneCaptureGate;
  const Outbox = globalThis.SolstoneNativeOutbox;
  const H = globalThis.SolstoneHosts;

  const frameBindings = new Map(); // key -> binding
  const saves = new Map(); // pending skim -> original binding
  function pendingSkims(tabId, frameId) {
    const pending = [];
    for (const [save, binding] of saves) {
      if (binding.tabId === tabId && (frameId === undefined || binding.frameId === frameId)) pending.push(save);
    }
    return pending;
  }

  const frameChallenges = new Map(); // tabId:frameId -> challenge
  let ctxCounter = 0;
  let grantChain = Promise.resolve();
  function enqueueGrant(work) {
    grantChain = grantChain.catch(() => {}).then(work);
    return grantChain;
  }
  let pauseEpoch = 0;
  let agreeInFlight = false;

  function originGranted(port, origin) {
    return H.originGranted(port, origin);
  }

  function siteKeyFor(port, origin) {
    return H.pageRowOrigin ? H.pageRowOrigin(port?.livePatterns, origin) : origin;
  }

  function mintCtx() {
    ctxCounter++;
    const random = new Uint8Array(8);
    crypto.getRandomValues(random);
    const randHex = [...random].map((b) => b.toString(16).padStart(2, "0")).join("");
    return `ctx-${ctxCounter}-${randHex}`;
  }

  function frameKeyFor(tabId, frameId, documentId) {
    if (documentId) {
      return `${tabId}:${frameId || 0}:${documentId}`;
    }
    return `${tabId}:${frameId || 0}`;
  }

  // The last page to say hello at the top of a tab, if its goodbye hasn't arrived.
  function topBinding(tabId) {
    const prefix = `${tabId}:0:`;
    for (const [key, binding] of frameBindings) if (key.startsWith(prefix)) return binding;
    return null;
  }

  // A document keeps its context across a restart of the background, so a page
  // that hasn't changed sends nothing again. The browser's session storage
  // holds which context each document had; it is gone after the browser or the
  // extension restarts, and then every page starts a new context with a full
  // snapshot. A context comes back only to a hello from the same document, and
  // only to the install it was made under: after the extension's data is
  // cleared, nothing links a page to what was kept before.
  const CONTEXTS_KEY = "frameContexts";
  const restoredContexts = new Map(); // key -> { ctx, origin, inst }, until its document says hello
  let contextsChain = Promise.resolve();

  function sessionStore() {
    return typeof chrome !== "undefined" && chrome.storage?.session?.set ? chrome.storage.session : null;
  }

  function saveContexts() {
    const store = sessionStore();
    if (!store) return contextsChain;
    const saved = {};
    for (const [key, entry] of restoredContexts) saved[key] = { ctx: entry.ctx, origin: entry.origin, inst: entry.inst };
    for (const [key, binding] of frameBindings) saved[key] = { ctx: binding.ctx, origin: binding.origin, inst: binding.inst };
    contextsChain = contextsChain.then(() => store.set({ [CONTEXTS_KEY]: saved })).catch(() => {});
    return contextsChain;
  }

  // Reads back the contexts of documents still in an open tab and returns them.
  // Any failure restores nothing, which is the full-snapshot start.
  async function restoreContexts(inst) {
    restoredContexts.clear();
    const store = sessionStore();
    if (!store || !inst) return [];
    let saved = null;
    let tabs = null;
    try {
      saved = (await store.get(CONTEXTS_KEY))?.[CONTEXTS_KEY];
      if (saved && typeof saved === "object") tabs = await chrome.tabs.query({});
    } catch (_e) {
      return [];
    }
    if (!saved || typeof saved !== "object" || !Array.isArray(tabs)) return [];
    const open = new Set(tabs.map((tab) => String(tab?.id)));
    for (const [key, entry] of Object.entries(saved)) {
      if (!open.has(key.split(":")[0]) || frameBindings.has(key)) continue;
      if (typeof entry?.ctx !== "string" || !entry.ctx || typeof entry.origin !== "string" || entry.inst !== inst) continue;
      restoredContexts.set(key, { ctx: entry.ctx, origin: entry.origin, inst });
    }
    if (restoredContexts.size !== Object.keys(saved).length) saveContexts();
    return [...restoredContexts.values()].map((entry) => entry.ctx);
  }

  function forgetRestored(matches) {
    let changed = false;
    for (const [key, entry] of restoredContexts) {
      if (!matches(key)) continue;
      if (Outbox.pruneCursor) Outbox.pruneCursor(entry.inst, entry.ctx).catch(() => {});
      restoredContexts.delete(key);
      changed = true;
    }
    return changed;
  }

  // Stop accepting messages immediately. A skim already here still needs
  // its cursor until the last transaction finishes, including duplicate reads.
  function closeBinding(key, binding) {
    frameBindings.delete(key);
    binding.closed = true;
    if (![...saves.values()].includes(binding)) Outbox.pruneCursor?.(binding.inst, binding.ctx).catch(() => {});
  }

  function destroyBinding(tabId, frameId) {
    let changed = false;
    if (tabId !== undefined && frameId !== undefined) {
      const prefix = `${tabId}:${frameId}`;
      for (const [key, binding] of frameBindings) {
        if (key === prefix || key.startsWith(prefix + ":")) {
          closeBinding(key, binding);
          changed = true;
        }
      }
      if (forgetRestored((key) => key === prefix || key.startsWith(prefix + ":"))) changed = true;
      frameChallenges.delete(`${tabId}:${frameId}`);
    } else if (tabId !== undefined) {
      for (const [key, binding] of frameBindings) {
        if (binding.tabId === tabId) {
          closeBinding(key, binding);
          changed = true;
        }
      }
      if (forgetRestored((key) => key.startsWith(`${tabId}:`))) changed = true;
      for (const key of frameChallenges.keys()) {
        if (key.startsWith(`${tabId}:`)) frameChallenges.delete(key);
      }
    }
    if (changed) saveContexts();
    Outbox.checkAuthorization?.();
  }

  function normalizeOrigin(input) {
    if (typeof input !== "string" || !input.trim()) return null;
    try {
      const u = new URL(input.trim());
      if (u.protocol !== "http:" && u.protocol !== "https:") return null;
      return u.origin;
    } catch (_e) {
      return null;
    }
  }

  function isExtensionPageSender(sender, runtimeId) {
    if (!sender) return false;
    if (sender.id !== runtimeId) return false;
    try {
      // Options pages opened in a tab also carry sender.tab. Authenticate the
      // browser-supplied extension URL instead of treating every tab as content.
      const expected = new URL(typeof chrome !== "undefined" && chrome.runtime?.getURL
        ? chrome.runtime.getURL("/") : `chrome-extension://${runtimeId}/`);
      const actual = new URL(sender.url || "");
      return ["chrome-extension:", "moz-extension:", "safari-web-extension:"].includes(expected.protocol) &&
        actual.protocol === expected.protocol && actual.host === expected.host &&
        !actual.username && !actual.password;
    } catch (_err) { return false; }
  }

  async function clearMatchingIntent(port, origin, deps) {
    if (!port.addIntent || port.addIntent.origin !== origin) return;
    port.addIntent = null;
    if (deps.setCfg) await deps.setCfg({ addIntent: null });
  }

  // Join a site the browser already covers. A fence entry is kept only when the
  // origin is granted afterwards. Nothing here asks the browser for a permission.
  async function joinedOrigin(port, origin, deps) {
    if (port.fence !== null && typeof port.fence === "object") {
      const next = H.admitFenceOrigin(
        port.fence,
        origin,
        port.livePatterns || [],
        port.excludedHosts,
        port.appLeftOut,
      );
      const granted = next && H.originGranted({
        fence: next,
        livePatterns: port.livePatterns || [],
        excludedHosts: port.excludedHosts,
        appLeftOut: port.appLeftOut,
      }, origin);
      if (!granted) return null;
      port.fence = next;
      const patch = { fence: port.fence };
      if (port.addIntent && port.addIntent.origin === origin) {
        port.addIntent = null;
        patch.addIntent = null;
      }
      if (deps.setCfg) await deps.setCfg(patch);
      port.notify();
      deps.refreshOpenTabs?.();
      if (!H.originGranted(port, origin)) return null;
      await deps.syncSiteRegistrations?.();
      return { ok: true, origin };
    }
    let url;
    try { url = new URL(origin); } catch (_e) { return null; }
    const covered = (port.livePatterns || []).some((pattern) => H.plainAllow(pattern, url));
    if (!covered || !H.originGranted(port, origin)) return null;
    if (port.addIntent && port.addIntent.origin === origin) {
      port.addIntent = null;
      if (deps.setCfg) await deps.setCfg({ addIntent: null });
    }
    port.notify();
    deps.refreshOpenTabs?.();
    return { ok: true, origin };
  }

  function addGrantedOrigin(origin, deps) {
    const port = deps.port;
    return enqueueGrant(async () => {
      if (!Gate.consentAccepted(port.consentVersion)) {
        return { ok: false, error: "missing_consent" };
      }
      try {
        const url = new URL(origin);
        if (url.protocol !== "http:" && url.protocol !== "https:") {
          return { ok: false, error: "invalid_origin" };
        }
      } catch (_e) {
        return { ok: false, error: "invalid_origin" };
      }

      const already = await joinedOrigin(port, origin, deps);
      if (already) return already;

      // Only the background publishes a read after checking its serial.
      await deps.beginRead?.();

      const after = await joinedOrigin(port, origin, deps);
      if (after) return after;

      await clearMatchingIntent(port, origin, deps);
      return { ok: false, result: "not_added" };
    });
  }

  // The browser's list, with no tombstone filter. Removal judges this.
  // Intents and the gate stay on the filtered read. A throw is the only failure;
  // a missing or non-array list is an empty success.
  async function listedOrigins() {
    try {
      const perms = await chrome.permissions.getAll();
      const origins = perms?.origins;
      if (!Array.isArray(origins)) return { ok: true, origins: [] };
      return { ok: true, origins: origins.filter((pattern) => typeof pattern === "string") };
    } catch (_e) {
      return { ok: false, error: "permissions_unavailable" };
    }
  }

  // Non-broad grants whose row is this origin, as the browser spells them.
  function patternsForOrigin(origins, rowOrigin) {
    return (origins || []).filter((pattern) => !H.isBroadPattern(pattern) && H.grantRowOrigin(pattern) === rowOrigin);
  }

  async function removePatterns(patterns) {
    for (const pattern of patterns) {
      try { await chrome.permissions.remove({ origins: [pattern] }); } catch (_e) {}
    }
  }

  function removeGrantedOrigin(origin, deps) {
    const port = deps.port;
    let url = null;
    let host = "";
    try {
      url = new URL(origin);
      host = url.hostname;
    } catch (_e) {
      return Promise.resolve({ ok: false, error: "invalid_origin" });
    }

    return enqueueGrant(async () => {
      const listed = await listedOrigins();
      const isFenced = port.fence !== null;
      if (isFenced) {
        const exactSet = new Set(port.fence.exact || []);
        const siteWideSet = new Set(port.fence.siteWide || []);
        const exactKnown = port.fence.exactKnown !== false;
        const coveringEntries = (port.fence.entries || []).filter((e) =>
          H.originCoveredBy(e, origin, !exactKnown || exactSet.has(e), siteWideSet.has(e))
        );
        port.fence.entries = (port.fence.entries || []).filter((e) => !coveringEntries.includes(e));
        port.fence.exact = (port.fence.exact || []).filter((e) => !coveringEntries.includes(e));
        port.fence.siteWide = (port.fence.siteWide || []).filter((e) => !coveringEntries.includes(e));
        port.notify();

        if (!listed.ok) {
          const declined = Array.isArray(port.fence.declined) ? [...port.fence.declined] : [];
          if (host && !declined.includes(host)) declined.push(host);
          port.fence.declined = declined;
          if (deps.setCfg) await deps.setCfg({ fence: port.fence });
          port.notify();
          deps.refreshOpenTabs?.();
          return { ok: true, origin };
        }

        const remainingHosts = new Set();
        for (const e of port.fence.entries) {
          try { remainingHosts.add(new URL(e).hostname); } catch (_e) {}
        }
        for (const e of coveringEntries) {
          try {
            const eh = new URL(e).hostname;
            const needed = [...remainingHosts].some((rh) => rh === eh || H.hostCovers(eh, rh));
            if (!needed) await removePatterns(patternsForOrigin(listed.origins, e));
          } catch (_e) {}
        }
        if (typeof deps.beginRead === "function") {
          await deps.beginRead();
        }
        if (deps.setCfg) {
          await deps.setCfg({ fence: port.fence });
        }
        port.notify();
        deps.refreshOpenTabs?.();
        return { ok: true, origin };
      }

      if (!listed.ok) return { ok: false, error: "permissions_unavailable" };

      const toRemove = patternsForOrigin(listed.origins, origin);
      if (!port.tombstones) port.tombstones = new Set();
      const keptTombstones = new Set(port.tombstones);
      for (const pattern of toRemove) port.tombstones.add(pattern);
      await removePatterns(toRemove);

      const still = await listedOrigins();
      if (!still.ok) {
        for (const pattern of [...port.tombstones]) {
          if (!keptTombstones.has(pattern)) port.tombstones.delete(pattern);
        }
        return { ok: false, error: "permissions_unavailable" };
      }
      for (const pattern of still.origins) port.tombstones.delete(pattern);
      const stillCovered = still.origins.some((pattern) => H.plainAllow(pattern, url));
      if (stillCovered) {
        const pageHost = H.storedExcludedHostname(host);
        if (pageHost && await leaveOut(pageHost, deps)) return { ok: false, error: "storage_error" };
        deps.refreshOpenTabs?.();
        if (typeof deps.beginRead === "function") await deps.beginRead();
        return { ok: true, origin, result: "left_out_instead" };
      }
      port.notify();
      deps.refreshOpenTabs?.();
      if (typeof deps.beginRead === "function") await deps.beginRead();
      return { ok: true, origin };
    });
  }

  // A later leave-out of the same host overrides an include awaiting storage.
  const pendingIncludes = new Map();

  async function leaveOut(host, deps, sendRule = false) {
    const { port } = deps;
    pendingIncludes.delete(host);
    if (!port.excludedHosts?.includes(host)) {
      port.excludedHosts = [...(port.excludedHosts || []), host].sort();
    }
    port.excludedGen = (port.excludedGen || 0) + 1;
    port.notify();
    const sync = deps.syncSiteRegistrations?.();
    try {
      await deps.setCfg?.({ excludedHosts: [...port.excludedHosts] });
      if (sendRule) port.queueSiteRule?.(host, true);
      return null;
    } catch (_e) {
      return "storage_error";
    } finally {
      await sync;
    }
  }

  async function include(host, deps) {
    const { port } = deps;
    const intent = {};
    pendingIncludes.set(host, intent);
    try {
      // A new app epoch can migrate other sites into the local list mid-save.
      let gen;
      do {
        gen = port.excludedGen;
        const excludedHosts = (port.excludedHosts || []).filter(h => h !== host);
        await deps.setCfg?.({ excludedHosts });
        if (pendingIncludes.get(host) !== intent) return "superseded";
      } while (gen !== port.excludedGen);
      port.excludedHosts = (port.excludedHosts || []).filter(h => h !== host);
      port.excludedGen = (gen || 0) + 1;
    } catch (_e) {
      return "storage_error";
    } finally {
      if (pendingIncludes.get(host) === intent) pendingIncludes.delete(host);
    }
    port.includeHost?.(host);
    port.notify();
    await deps.syncSiteRegistrations?.();
    return null;
  }

  async function patternsJustRead(port, deps) {
    let read = null;
    if (typeof deps.beginRead === "function") {
      read = await deps.beginRead();
    }
    if (Array.isArray(read)) return read;
    return { unavailable: true };
  }

  async function endFence(port, deps, patterns) {
    if (!port.fence) return;
    const finished = H.finishFence(port.fence, patterns, port.excludedHosts);
    port.fence = finished.fence;
    port.excludedHosts = finished.excludedHosts;
    if (typeof port.excludedGen === "number") port.excludedGen += 1;
    if (deps.setCfg) await deps.setCfg({ fence: null, excludedHosts: port.excludedHosts });
    port.notify();
    await deps.syncSiteRegistrations?.();
  }

  async function route(msg, sender, deps = {}) {
    const runtimeId = deps.runtimeId || (typeof chrome !== "undefined" && chrome.runtime?.id ? chrome.runtime.id : "");
    if (!sender || sender.id !== runtimeId) {
      return { ok: false, error: "bad_sender" };
    }

    const port = deps.port;
    if (!port) {
      return { ok: false, error: "port_unavailable" };
    }

    if (isExtensionPageSender(sender, runtimeId)) {
      if (!msg || typeof msg !== "object") {
        return { ok: false, error: "bad_message" };
      }

      switch (msg.cmd) {
        case "getState": {
          return { ok: true, ...(await port.settledStatus()) };
        }

        case "acknowledgeDisclosure": {
          if (agreeInFlight) return { ok: false, result: "agree_in_flight" };
          if (Gate.consentAccepted(port.consentVersion)) {
            return { ok: true, consentVersion: port.consentVersion };
          }
          agreeInFlight = true;
          try {
            await DB.put("meta", Gate.CONSENT_VERSION, "consentVersion");
            port.consentVersion = Gate.CONSENT_VERSION;
            port.notify();
            if (port.fence === null || typeof port.fence !== "object") {
              return { ok: true, consentVersion: port.consentVersion };
            }
            let read;
            try {
              read = await patternsJustRead(port, deps);
            } catch (_e) {
              read = null;
            }
            if (!Array.isArray(read)) {
              return { ok: false, result: "agreed_fence_kept", consentVersion: port.consentVersion };
            }
            await endFence(port, deps, read);
            return { ok: true, consentVersion: port.consentVersion };
          } catch (_err) {
            return { ok: false, error: "storage_error" };
          } finally {
            agreeInFlight = false;
          }
        }

        case "answerFirstRun": {
          try {
            if (deps.setCfg) await deps.setCfg({ firstRunAnswered: true });
            port.firstRunAnswered = true;
            port.notify();
            return { ok: true };
          } catch (_err) {
            return { ok: false, error: "storage_error" };
          }
        }

        case "dismissTruncation": {
          const origin = normalizeOrigin(msg.origin);
          const bound = typeof msg.bound === "string" ? msg.bound : String(msg.bound || "");
          if (!origin || !bound) return { ok: false, error: "invalid_params" };
          const result = port.dismissTruncation ? await port.dismissTruncation(origin, bound) : { ok: true, dismissed: false };
          return result?.ok === false ? result : { ok: true, dismissed: !!result?.dismissed };
        }

        case "addGrantedOrigin": {
          const origin = normalizeOrigin(msg.origin);
          if (!origin) return { ok: false, error: "invalid_origin" };
          return addGrantedOrigin(origin, deps);
        }

        case "removeGrantedOrigin": {
          const origin = normalizeOrigin(msg.origin);
          if (!origin) return { ok: false, error: "invalid_origin" };
          return removeGrantedOrigin(origin, deps);
        }

        case "stopSharingEverySite": {
          const isSafari = port.brand === "safari";
          if (!isSafari) {
            try { await chrome.permissions.remove({ origins: ["*://*/*"] }); } catch (_e) {}
          }
          if (typeof deps.beginRead === "function") {
            await deps.beginRead();
          }
          let result;
          if (H.everySiteLive(port.livePatterns)) {
            result = "still_every_site";
          } else {
            const isSitePattern = (p) => {
              if (p === "*://*/*" || p === "<all_urls>" || p === "http://*/*" || p === "https://*/*") return false;
              const match = /^(\*|https?):\/\/(\*\.)?([^/:]+)(?::(\d+))?\/\*$/.exec(p);
              if (!match) return false;
              const hostWithPort = match[4] ? `${match[3]}:${match[4]}` : match[3];
              return H.plainAllow(p, `https://${hostWithPort}`) || H.plainAllow(p, `http://${hostWithPort}`);
            };
            const hasSite = (port.livePatterns || []).some(isSitePattern);
            result = hasSite ? "every_site_off_some" : "every_site_off_none";
          }
          return { ok: true, result };
        }

        case "intendAddOrigin": {
          const origin = normalizeOrigin(msg.origin);
          if (!origin) return { ok: false, error: "invalid_origin" };
          if (!port.fence || typeof port.fence !== "object") {
            return { ok: true, stored: false };
          }
          port.addIntent = { origin, at: port.wallNow() };
          if (deps.setCfg) await deps.setCfg({ addIntent: port.addIntent });
          return { ok: true, stored: true };
        }

        case "clearAddIntent": {
          const origin = normalizeOrigin(msg.origin);
          if (origin && port.addIntent && port.addIntent.origin === origin) {
            port.addIntent = null;
            if (deps.setCfg) await deps.setCfg({ addIntent: null });
          }
          return { ok: true };
        }

        case "shareEverySite": {
          const read = await patternsJustRead(port, deps);
          if (!Array.isArray(read)) {
            return { ok: false, error: "permissions_unavailable" };
          }
          if (H.everySiteLive(read)) {
            await endFence(port, deps, read);
            return { ok: true, result: "shared" };
          }
          return { ok: false, result: "share_held" };
        }

        case "shareThemToo": {
          const read = await patternsJustRead(port, deps);
          if (!Array.isArray(read)) {
            return { ok: false, error: "permissions_unavailable" };
          }
          if (H.broadLive(read)) {
            return { ok: false, result: "question_every_site" };
          }
          const leftOut = [...(port.excludedHosts || []), ...(port.appLeftOut || [])];
          const beyond = H.beyondExample(port.fence, port.livePatterns, leftOut);
          const unaccounted = beyond?.shown || [];
          const shown = msg.shown;
          const covered = Array.isArray(shown)
            && shown.every((item) => typeof item === "string")
            && unaccounted.every((pattern) => shown.includes(pattern));
          if (!covered) {
            return { ok: false, result: "question_changed" };
          }
          await endFence(port, deps, read);
          return { ok: true, result: "shared" };
        }

        case "keepMySites": {
          if (port.fence) {
            port.fence.answered = true;
            if (deps.setCfg) await deps.setCfg({ fence: port.fence });
            port.notify();
          }
          return { ok: true };
        }

        case "checkEverySite": {
          if (typeof deps.beginRead === "function") {
            await deps.beginRead();
          }
          return { ok: true };
        }

        case "retryAllSites": {
          if (typeof deps.syncSiteRegistrations === "function") {
            await deps.syncSiteRegistrations();
          }
          return { ok: true };
        }

        case "setLeftOut": {
          const host = H && H.excludedHostname ? H.excludedHostname(msg.host) : null;
          if (!host || host !== msg.host) return { ok: false, error: "invalid_host" };
          const out = !!msg.out;
          const error = out ? await leaveOut(host, deps, true) : await include(host, deps);
          if (error) return { ok: false, error };
          return { ok: true, host, out };
        }

        case "setPaused": {
          const desired = !!msg.paused;
          const epoch = ++pauseEpoch;
          if (desired) { port.paused = true; port.notify(); }
          const patch = { paused: desired };
          if (!desired && port.clearedNotice) patch.clearedNotice = false;
          let saveOk = false;
          if (deps.setCfg) {
            try {
              await deps.setCfg(patch);
              saveOk = true;
            } catch (_e) {
              saveOk = false;
            }
          } else {
            saveOk = true;
          }

          if (!saveOk) {
            if (desired) {
              port.paused = true;
            }
            port.notify();
            return { ok: false, saved: false, paused: port.paused, error: "storage_error" };
          }

          if (epoch !== pauseEpoch) return { ok: false, error: "superseded" };
          port.paused = desired;
          if (!desired && port.clearedNotice) port.clearedNotice = false;
          if (typeof deps.broadcastPause === "function") {
            deps.broadcastPause(port.paused);
          }
          if (port.paused) {
            await Outbox.markAllSnapshotRequired().catch(() => {});
          }
          port.notify();
          return { ok: true, paused: port.paused, saved: true };
        }

        case "setConfig": {
          let hasChange = false;
          const patch = {};
          const prevPauseWithApp = port.pauseWithApp;

          if (typeof msg.pauseWithApp === "boolean") {
            port.pauseWithApp = msg.pauseWithApp;
            patch.pauseWithApp = port.pauseWithApp;
            hasChange = true;
          }

          if (hasChange) {
            let saveOk = false;
            if (deps.setCfg) {
              try {
                await deps.setCfg(patch);
                saveOk = true;
              } catch (_e) {
                saveOk = false;
              }
            } else {
              saveOk = true;
            }

            if (!saveOk) {
              port.pauseWithApp = prevPauseWithApp;
              port.notify();
              return { ok: false, error: "storage_error" };
            }

            if (Object.hasOwn(patch, "pauseWithApp") && typeof port.reapplyLastCapture === "function") {
              await port.reapplyLastCapture();
            }
            port.notify();
            return { ok: true };
          }
          return { ok: true };
        }

        case "dismissLoss": {
          const seq = Number(msg.seq);
          const dismissed = await Outbox.dismissLoss(seq);
          if (dismissed && port.lossNotice && port.lossNotice.seq === seq) {
            port.lossNotice = null;
            port.notify();
          }
          return { ok: true, dismissed };
        }

        default:
          return { ok: false, error: "unknown_command" };
      }
    }

    if (!sender.tab || sender.tab.id == null) {
      return { ok: false, error: "unauthorized" };
    }
    // Safari ignores the manifest's private-window exclusion once the owner
    // allows the extension there, so private tabs are refused here as well.
    if (sender.tab.incognito === true) {
      return { ok: false, error: "private_window" };
    }

    const tabId = sender.tab.id;
    const frameId = sender.frameId || 0;
    const browserDocumentId = sender.documentId || null;
    const challengeKey = `${tabId}:${frameId}`;
    let challenge = null;
    if (msg?.kind === "hello") {
      challenge = {};
      frameChallenges.set(challengeKey, challenge);
      if (typeof deps.beginRead === "function") {
        await deps.beginRead();
      }
      if (frameChallenges.get(challengeKey) !== challenge) {
        return { ok: false, error: "challenge_mismatch" };
      }
    }

    let senderOrigin = null;
    let senderUrl = "";

    if (sender.url === "about:blank") {
      senderOrigin = normalizeOrigin(sender.origin);
      if (!senderOrigin || !originGranted(port, senderOrigin)) {
        return { ok: false, error: "origin_not_granted" };
      }
      senderUrl = Blocks.originPath(senderOrigin + "/");
    } else {
      senderOrigin = normalizeOrigin(sender.origin || (sender.url ? new URL(sender.url).origin : ""));
      if (!senderOrigin || !originGranted(port, senderOrigin)) {
        return { ok: false, error: "origin_not_granted" };
      }
      senderUrl = Blocks.originPath(sender.url || "");
    }

    let frameSite = "";
    try {
      frameSite = new URL(senderUrl).host;
    } catch (_e) {
      frameSite = senderOrigin;
    }

    const realmToken = msg.realmToken;
    if (!realmToken || typeof realmToken !== "string") {
      return { ok: false, error: "missing_realm_token" };
    }
    const documentKey = typeof msg.documentKey === "string" && /^[0-9a-f]{32}$/.test(msg.documentKey) ? msg.documentKey : null;
    if (!browserDocumentId && !documentKey) return { ok: false, error: "missing_document_key" };
    const documentIdentity = browserDocumentId || documentKey;

    const fKey = frameKeyFor(tabId, frameId, documentIdentity);
    let binding = frameBindings.get(fKey);
    if (msg.kind === "hello") {
      // Ask the live frame which realm is running. A delayed message from a
      // retired document cannot appoint itself the current realm (Firefox 140
      // does not supply documentId).
      let confirmed = false;
      try {
        if (deps.confirmRealm) {
          confirmed = await deps.confirmRealm(tabId, frameId, realmToken, browserDocumentId || documentKey);
        } else if (typeof chrome !== "undefined" && chrome.tabs?.sendMessage) {
          const response = await chrome.tabs.sendMessage(tabId, { kind: "confirmRealm" }, { frameId });
          confirmed = response?.realmToken === realmToken;
        }
      } catch (_e) {}
      if (!confirmed || frameChallenges.get(challengeKey) !== challenge) {
        return { ok: false, error: "challenge_mismatch" };
      }
      binding = frameBindings.get(fKey);
      if (binding && (binding.realmToken !== realmToken || binding.documentIdentity !== documentIdentity || binding.origin !== senderOrigin)) {
        const old = frameBindings.get(fKey);
        if (old && Outbox.pruneCursor) Outbox.pruneCursor(old.inst, old.ctx).catch(() => {});
        frameBindings.delete(fKey);
        binding = null;
      }
      if (!binding) {
        // A frame has one live document. Drop prior document bindings only
        // after the live realm challenge confirms this hello.
        const prefix = `${tabId}:${frameId}:`;
        for (const [key, previous] of frameBindings) {
          if (key !== fKey && key.startsWith(prefix)) {
            if (Outbox.pruneCursor) Outbox.pruneCursor(previous.inst, previous.ctx).catch(() => {});
            frameBindings.delete(key);
          }
        }
        forgetRestored((key) => key !== fKey && key.startsWith(prefix));
        // The same document after a background restart takes its context back.
        const restored = restoredContexts.get(fKey);
        restoredContexts.delete(fKey);
        let ctx = null;
        if (restored && restored.origin === senderOrigin && restored.inst === port.inst) ctx = restored.ctx;
        else if (restored && Outbox.pruneCursor) Outbox.pruneCursor(restored.inst, restored.ctx).catch(() => {});
        binding = { tabId, frameId, realmToken, documentIdentity, documentKey,
          origin: senderOrigin, ctx: ctx || mintCtx(), url: senderUrl, inst: port.inst };
        frameBindings.set(fKey, binding);
        saveContexts();
      }
    } else if (!binding || binding.realmToken !== realmToken || binding.documentIdentity !== documentIdentity || binding.origin !== senderOrigin ||
        (!browserDocumentId && binding.documentKey !== documentKey)) {
      // A document that leaves after a restart, before its hello, takes its
      // kept context with it, as a bound one does.
      if (msg.kind === "bye" && !binding && restoredContexts.has(fKey)) {
        destroyBinding(tabId, frameId);
        return { ok: true };
      }
      return { ok: false, error: "challenge_mismatch" };
    }

    switch (msg.kind) {
      case "hello": {
        port.syncCaptureAuthority?.();
        return {
          captureEpoch: port.captureEpoch,
          ok: true,
          ctx: binding ? binding.ctx : null,
          lease: port.lease ? { ...port.lease, freshnessMs: port.lease.standing === true ? port.lease.freshnessMs :
            Math.max(0, Math.floor(port.lease.receivedAt + port.lease.freshnessMs - port.now())) } : null,
          consentVersion: port.consentVersion,
          paused: port.paused,
          livePatterns: port.livePatterns ? [...port.livePatterns] : [],
          fence: port.fence ? { ...port.fence } : null,
          broadGrant: port.broadGrant === true,
          excludedHosts: [...(port.excludedHosts || [])],
          appLeftOut: [...(port.appLeftOut || [])],
          hostCapture: port.hostCapture,
          hostDelivery: port.hostDelivery,
          hostFailure: port.hostFailure,
          custody: port.custody ? { ...port.custody } : null,
          pressure: { ...port.pressure },
          capturePermitted: port.capturePermitted === true,
          connectionGeneration: port.connectionGeneration,
          destinationGeneration: port.destinationGeneration,
        };
      }

      // A bound frame asks how long the grant it holds still stands. This reads
      // the current lease only; it changes nothing and reads no permissions.
      case "renew": {
        port.syncCaptureAuthority?.();
        return {
          ok: true,
          captureEpoch: port.captureEpoch,
          lease: port.lease ? { ...port.lease, freshnessMs: port.lease.standing === true ? port.lease.freshnessMs :
            Math.max(0, Math.floor(port.lease.receivedAt + port.lease.freshnessMs - port.now())) } : null,
        };
      }

      case "read": {
        if (!H.broadLive(port.livePatterns) || !binding || !deps.executeBrowserRead ||
            !Number.isSafeInteger(msg.requestId) || !["skim", "observe", "root"].includes(msg.action)) return { ok: false, error: "invalid_read" };
        port.syncCaptureAuthority?.();
        const decision = Gate.computeDecision({
          lease: port.lease, paused: port.paused, consentVersion: port.consentVersion,
          originGranted: originGranted(port, senderOrigin), pressure: port.pressure,
          hostCapture: port.hostCapture, capturePermitted: port.capturePermitted === true, now: port.now(),
        });
        if (!decision.open || msg.captureEpoch !== port.captureEpoch || msg.leaseToken !== port.lease?.token) {
          return { ok: false, error: "authority_mismatch" };
        }
        if (binding.readPending) return { ok: false, error: "read_pending" };
        const nonce = mintCtx();
        const admittedEpoch = port.captureEpoch;
        const authorize = () => {
          port.syncCaptureAuthority?.();
          return frameBindings.get(fKey) === binding && port.captureEpoch === admittedEpoch &&
            originGranted(port, senderOrigin) &&
            Gate.computeDecision({lease:port.lease, paused:port.paused, consentVersion:port.consentVersion,
              originGranted:true, pressure:port.pressure, hostCapture:port.hostCapture,
              capturePermitted:port.capturePermitted === true, now:port.now()}).open;
        };
        binding.readPending = true;
        binding.readNonce = nonce;
        try {
          const result = await deps.executeBrowserRead(binding, { nonce, action: msg.action,
            reason: msg.reason, requestId: msg.requestId, captureEpoch: admittedEpoch, leaseToken: port.lease.token }, authorize);
          if (!authorize()) return { ok: false, error: "authority_mismatch" };
          if (result !== true) {
            port.faults?.set(senderOrigin, "unknown");
            return { ok: false, error: "read_not_executed" };
          }
          port.faults?.delete(senderOrigin);
          return { ok: true };
        } catch (err) {
          if (binding.readNonce === nonce) binding.readNonce = null;
          const isTimeout = err?.message === "browser_read_timeout" || err?.error === "browser_read_timeout" || err === "browser_read_timeout";
          if (isTimeout) {
            port.faults?.set(senderOrigin, "unknown");
            return { ok: false, error: "browser_read_timeout" };
          }
          port.faults?.set(senderOrigin, "denied");
          return { ok: false, error: "browser_access_denied" };
        } finally { binding.readPending = false; }
      }

      case "skim": {
        const save = saveSkim(pendingSkims(tabId, frameId));
        saves.set(save, binding);
        try {
          return await save;
        } finally {
          saves.delete(save);
          if (binding.closed && ![...saves.values()].includes(binding)) {
            await Outbox.pruneCursor?.(binding.inst, binding.ctx).catch(() => {});
          }
        }
      }

      case "bye": {
        destroyBinding(tabId, frameId);
        return { ok: true };
      }

      default:
        return { ok: false, error: "unknown_message_kind" };
    }

    async function saveSkim(earlier) {
      // In Safari an open page's script outlives the site's permission, and
      // the grants kept here can be older than that. Ask again before using
      // anything from the page. With every site allowed, Safari has already
      // checked this read, and the nonce below is its proof.
      if (port.brand === "safari" && !H.broadLive(port.livePatterns)) {
        // A site turned off under a wider allowed one stays in the browser's
        // list, but Safari blanks the address of a tab showing it. A frame of
        // an allowed site in a page that isn't allowed sees a blank as well,
        // so a frame needs more: it saw its own site's address there before,
        // or its site's top page was turned off. While the tab loads, the
        // address can be the next page's, so the last answer stands.
        const top = topBinding(tabId);
        const topDenied = top?.denied === true && top.origin === senderOrigin;
        if (sender.tab.status !== "loading") {
          binding.denied = sender.tab.url === "" && (frameId === 0 || binding.sawOwnSite === true || topDenied);
          if (sender.tab.url?.startsWith(`${senderOrigin}/`)) binding.sawOwnSite = true;
        } else if (topDenied) {
          binding.denied = true;
        }
        const denied = binding.denied === true;
        // Asked even for a denied page: a changed list is what tells it to stop.
        const inForce = await deps.grantInForce?.();
        if (inForce !== true || denied) return { ok: false, error: "origin_not_granted" };
      }
      if (H.broadLive(port.livePatterns)) {
        if (!msg.readNonce || binding.readNonce !== msg.readNonce) {
          return { ok: false, error: "read_not_authorized" };
        }
        binding.readNonce = null;
      }
      const nowMs = port.now();
      const codec = globalThis.SolstoneNativeBrowser;

      if (
        (!Number.isSafeInteger(msg.captureEpoch) || msg.captureEpoch < 0 || msg.captureEpoch !== port.captureEpoch) ||
        (msg.connectionGeneration !== port.connectionGeneration) ||
        (msg.destinationGeneration !== port.destinationGeneration) ||
        (!msg.leaseToken || !port.lease || msg.leaseToken !== port.lease.token)
      ) {
        return { ok: false, error: "authority_mismatch" };
      }

      const meta = msg.meta || {};
      const title = typeof meta.title === "string" ? meta.title : "";
      const adapter = typeof meta.adapter === "string" ? meta.adapter : "generic";
      const blocksList = Array.isArray(msg.blocks) ? msg.blocks : [];

      const admittedEpoch = port.captureEpoch;
      const authorize = () => {
        port.syncCaptureAuthority?.();
        if (port.captureEpoch !== admittedEpoch || msg.captureEpoch !== admittedEpoch) return false;
        const currentNow = port.now();
        const decision = Gate.computeDecision({
          lease: port.lease,
          paused: port.paused,
          consentVersion: port.consentVersion,
          originGranted: originGranted(port, senderOrigin),
          pressure: port.pressure,
          hostCapture: port.hostCapture,
          capturePermitted: port.capturePermitted === true,
          now: currentNow,
        });
        if (!decision.open || (!binding.closed && frameBindings.get(fKey) !== binding)) return false;
        if (port.connectionGeneration !== msg.connectionGeneration) return false;
        if (port.destinationGeneration !== msg.destinationGeneration) return false;
        if (!msg.leaseToken || !port.lease || port.lease.token !== msg.leaseToken) return false;
        return true;
      };

      const clips = Array.isArray(msg.clips) ? Array.from(new Set(msg.clips.filter((clip) => ["blocks", "text", "label"].includes(clip)))).sort() : [];
      let tab = null;
      let win = null;
      try {
        if (typeof chrome !== "undefined" && chrome.tabs?.get && Number.isInteger(tabId)) {
          const fetchedTab = await chrome.tabs.get(tabId);
          if (fetchedTab && fetchedTab.windowId != null && chrome.windows?.get) {
            const fetchedWin = await chrome.windows.get(fetchedTab.windowId);
            if (fetchedWin) {
              tab = fetchedTab;
              win = fetchedWin;
            }
          }
        }
      } catch (_e) {
        tab = null;
        win = null;
      }

      let ageMs;
      try {
        if (globalThis.SolstoneTabAge && typeof globalThis.SolstoneTabAge.ageMs === "function") {
          ageMs = await globalThis.SolstoneTabAge.ageMs(tabId, port.wallNow());
        }
      } catch (_e) {}

      let browser = null;
      try {
        if (typeof deps.getBrowserIdentity === "function") {
          browser = await deps.getBrowserIdentity();
        } else if (globalThis.SolstonePageFacts?.mapBrowser) {
          browser = await globalThis.SolstonePageFacts.mapBrowser({});
        }
      } catch (_e) {}

      let ext = "";
      try {
        if (typeof chrome !== "undefined" && chrome.runtime?.getManifest) {
          ext = chrome.runtime.getManifest()?.version || "";
        }
      } catch (_e) {}

      const solstonePaused = port.appReportedPaused ? port.appReportedPaused() === true : false;

      const pageContext = globalThis.SolstonePageFacts?.assemble ? globalThis.SolstonePageFacts.assemble({
        tabId,
        frameId,
        page: msg.page,
        tab,
        window: win,
        ageMs,
        browser,
        ext,
        solstonePaused,
      }) : undefined;

      try {
        // Metadata can arrive out of order across navigation. The delta cursor
        // and the frame's dismissed notices must follow the order we read in.
        if (earlier.length) await Promise.allSettled(earlier);
        const enqueueArgs = {
          inst: port.inst,
          ctx: binding.ctx,
          destinationGeneration: port.destinationGeneration,
          senderUrl,
          site: frameSite,
          title,
          adapter,
          blocks: blocksList,
          pageContext,
          nowMs: Date.now(),
          monotonicNow: port.now(),
          authorize,
        };
        const result = await port.enqueueObservedSkim(enqueueArgs, senderOrigin, {
          clips,
          slot: `${tabId}:${frameId}`, documentId: binding.documentIdentity, omitted: msg.omitted === true,
        });

        if (!authorize()) return { ok: false, error: "authority_mismatch" };

        // Errors stay on the covering grant's row origin, where the owner sees its row.
        const siteKey = siteKeyFor(port, senderOrigin);
        // A page from this site was just read, so "reload this tab" is over.
        if (port.registration?.[siteKey] === "reload" && port.clearSiteError) {
          await port.clearSiteError("registration", siteKey);
        }
        if (result && result.enqueued) {
          if (result.pressure) port.pressure = result.pressure;
          if (port.clearSiteError) await port.clearSiteError("enqueue", siteKey);
          port.notify();
          port.drain();
        } else if (port.clearSiteError) {
          await port.clearSiteError("enqueue", siteKey);
        }

        return {
          ok: true,
          result: {
            enqueued: !!result.enqueued,
            disposition: result.disposition || null,
            batchId: result.batchId || null,
            seq: result.seq || null,
          },
        };
      } catch (err) {
        // The app renewed its grant while this page was being written. The
        // next grant brings a fresh read, so this is not the site's fault.
        if (err?.code === "authorization_failed") return { ok: false, error: "authorization_failed" };
        let noticeBound = "enqueue_failed";
        if (err.disposition === "batch-oversize" || err.code === "batch-oversize") noticeBound = "batch-oversize";
        else if (err.disposition === "schema-refuse" || err.code === "schema-refuse") noticeBound = "schema-refuse";
        else if (err.disposition === "outbox-full" || err.code === "outbox-full") {
          noticeBound = "outbox-full";
          try {
            const cap = await Outbox.getCapacityStatus();
            port.pressure = { active: true, blockedAtBytes: cap.totalBytes };
          } catch (_e) {}
        }
        // The owner may have removed or left out the site while this failed.
        if (port.setEnqueueError && originGranted(port, senderOrigin)) await port.setEnqueueError(siteKeyFor(port, senderOrigin), noticeBound);
        port.notify();
        return { ok: false, error: err.code || "enqueue_failed" };
      }
    }
  }

  globalThis.SolstoneRouter = {
    route,
    destroyBinding,
    pendingSkims,
    restoreContexts,
    normalizeOrigin,
    isExtensionPageSender,
    frameBindings,
    frameChallenges,
  };
})();

// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

(function () {
  "use strict";

  const DB = globalThis.SolstoneDB;
  const Outbox = globalThis.SolstoneNativeOutbox;
  const Gate = globalThis.SolstoneCaptureGate;

  function getConsts() {
    const C = globalThis.SolstoneNativeBrowserConstants;
    if (!C) throw new Error("missing SolstoneNativeBrowserConstants");
    return C;
  }

  function resolveHostName(runtimeId) {
    const consts = getConsts();
    const table = consts.HOSTS_AND_IDS;
    if (!table || !runtimeId) return null;

    if (
      runtimeId === table.dev?.chrome_id ||
      runtimeId === table.dev?.edge_id ||
      runtimeId === table.dev?.firefox_id ||
      (table.dev?.safari_id && runtimeId === table.dev.safari_id) ||
      (table.dev?.safari_ios_id && runtimeId === table.dev.safari_ios_id)
    ) {
      return table.dev.host;
    }
    if (
      runtimeId === table.production?.chrome_id ||
      runtimeId === table.production?.edge_id ||
      runtimeId === table.production?.firefox_id ||
      (table.production?.safari_id && runtimeId === table.production.safari_id) ||
      (table.production?.safari_ios_id && runtimeId === table.production.safari_ios_id)
    ) {
      return table.production.host;
    }
    return null;
  }

  const Env = globalThis.SolstoneEnv;

  function defaultConnectNative() {
    if (typeof chrome === "undefined" || !chrome.runtime?.connectNative) return null;
    const runtime = chrome.runtime;
    if (Env.isSafari(runtime)) {
      return (host) => globalThis.SolstoneSafariPort.connect(runtime, host);
    }
    return runtime.connectNative.bind(runtime);
  }

  function mintConnectionToken() {
    const bytes = new Uint8Array(16);
    if (typeof crypto !== "undefined" && crypto.getRandomValues) {
      crypto.getRandomValues(bytes);
    }
    return [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");
  }

  class SolstoneNativePortController {
    constructor(options = {}) {
      this.connectNative = options.connectNative || defaultConnectNative();
      this.now = options.now || (() => (typeof performance !== "undefined" && performance.now ? performance.now() : Date.now()));
      this.wallNow = options.wallNow || (() => Math.floor(Date.now()));
      this.schedule = options.schedule || ((fn, ms) => {
        const timer = setTimeout(fn, ms);
        if (timer && typeof timer.unref === "function") timer.unref();
        return timer;
      });
      this.clearSchedule = options.clearSchedule || ((id) => clearTimeout(id));
      this.requestUpdateCheck = options.requestUpdateCheck || (typeof chrome !== "undefined" && chrome.runtime?.requestUpdateCheck ? chrome.runtime.requestUpdateCheck.bind(chrome.runtime) : null);
      this.onStatusChange = options.onStatusChange || null;
      // Safari on iPhone and iPad: the handler's last answer stands until the next
      // exchange, and the handler still refuses a batch it wouldn't take.
      this.standingAuthority = options.standingAuthority ?? Env.standingAuthority();
      this.runtimeId = options.runtimeId || (typeof chrome !== "undefined" && chrome.runtime?.id ? chrome.runtime.id : "");
      this.manifestVersion = options.manifestVersion || "0.2.0";
      this.inst = options.inst !== undefined ? options.inst : null;
      this.requestSnapshots = options.requestSnapshots || null;

      this.retryDelayMs = options.retryDelayMs || 5000;
      this.retryMaxMs = options.retryMaxMs || 300000;
      this.inflightAckMs = options.inflightAckMs || 5000;

      this.captureEpoch = 0;
      this.captureSignature = null;
      this.hostStateDeadline = null;
      this.stateRevision = 0;
      this.settlingRevision = null;
      this.settleUntil = 0;
      this.settledWaiters = [];
      this.opEpoch = 0;
      this.connectionGeneration = 0;
      this.connectionToken = null;
      this.livePort = null;
      this.handshake = "closed"; // "closed" | "pending" | "ready"
      this.handshakeStartedAt = 0;
      this.destinationGeneration = null;
      this.about = null;
      this.aboutDestination = null;
      this.aboutDeadline = null;

      this.hostCapture = null;
      this.hostDelivery = null;
      this.hostFailure = null;
      this.custody = null;

      this.lease = null;
      this.behind = null;
      this.pressure = { active: false };
      this.lossNotice = null;

      this.drainOwner = false;
      this.inflightBatch = null;
      this.retryAfterState = false;
      this.retryNotBefore = 0;
      this.retryBackoff = null;

      this.everConnected = false;
      // The helper answered a hello this session, even if only to say the app
      // isn't running: the app is installed, so the owner is told to open it.
      this.appAnswered = false;
      this.updateCheck = "pending";
      this.paused = false;
      this.livePatterns = [];
      this.fence = null;
      this.broadGrant = false;
      this.faults = new Map();
      this.excludedHosts = [];
      this.appLeftOut = [];
      this.appLeftOutRaw = [];
      this.appLeftOutEpoch = null;
      this.appLeftOutRev = 0;
      this.sitePolicyPending = false;
      this.registration = {};
      this.enqueue = {};
      this.truncationByOrigin = {};
      this.truncationChain = Promise.resolve();
      this.siteErrors = { registration: {}, enqueue: {} };
      this.allSitesRegistration = null;
      this.pauseWithApp = true;
      this.clearedNotice = false;
      this.openTabs = { known: false, openOrigins: null, anyGrantedTabOpen: null };
      this.consentVersion = 0;
      this.desktop = null;
      this.resetSiteRules();
      this.excludedGen = 0;
      this.leftOutTail = Promise.resolve();
      this.syncSiteRegistrations = options.syncSiteRegistrations || null;
      // Called on each renewal that keeps the grant, so the browser's own
      // site access is still looked at on the app's cadence.
      this.onRenewal = options.onRenewal || null;
      this.persistCfg = options.persistCfg || null;
      this.lastCaptureMessage = null;
      this.lastCaptureAt = undefined;
      this.heldState = null;
      this.promotedGeneration = null;
      this.capturePermitted = false;
      this.brand = Env.brand();
      this.platform = options.platform || "";
      this.hostName = resolveHostName(this.runtimeId);
    }

    syncCaptureAuthority() {
      const signature = JSON.stringify([
        this.connectionToken,
        this.stateRevision,
        this.paused,
        this.consentVersion,
        this.pressure?.active,
        this.capturePermitted,
        this.hostCapture,
        // A renewal moves the lease's clock, not its authority.
        this.lease ? [this.lease.token, this.lease.generation, this.lease.freshnessMs, this.lease.standing === true] : null,
        this.sitePolicyPending,
        this.livePatterns ? [...this.livePatterns].sort() : [],
        this.fence ? {
          entries: [...(this.fence.entries || [])].sort(),
          exact: [...(this.fence.exact || [])].sort(),
          exactKnown: this.fence.exactKnown,
          siteWide: [...(this.fence.siteWide || [])].sort(),
          declined: [...(this.fence.declined || [])].sort(),
          answered: this.fence.answered,
          sawMore: this.fence.sawMore,
          cleanAt: this.fence.cleanAt,
        } : null,
        !!this.broadGrant,
        this.excludedHosts ? [...this.excludedHosts].sort() : [],
        this.appLeftOut ? [...this.appLeftOut].sort() : [],
      ]);
      if (signature !== this.captureSignature) {
        this.captureSignature = signature;
        this.captureEpoch++;
        Outbox.checkAuthorization?.();
      }
    }

    notify() {
      this.syncCaptureAuthority();
      Outbox.checkAuthorization?.();
      const status = this.getStatus();
      if (typeof this.onStatusChange === "function") {
        this.onStatusChange(status);
      }
      if (!status.hostSettling && this.settledWaiters.length > 0) {
        for (const resolve of this.settledWaiters.splice(0)) resolve(status);
      }
    }

    // What the owner's surfaces show. A surface opened between withdrawing and
    // re-granting authority for a host state waits for the settled state, as
    // the badge does; capture authority itself never waits.
    settledStatus() {
      const status = this.getStatus();
      if (!status.hostSettling) return Promise.resolve(status);
      return new Promise((resolve) => this.settledWaiters.push(resolve));
    }

    async persistSiteMaps() {
      const next = {
        registration: { ...(this.registration || {}) },
        enqueue: { ...(this.enqueue || {}) },
      };
      try {
        await DB.put("meta", next, "siteErrors");
        this.siteErrors = next;
        return true;
      } catch (_e) {
        return false;
      }
    }

    async setRegistration(origin, status) {
      const previous = { ...this.registration };
      if (status === "ready") delete this.registration[origin];
      else this.registration[origin] = status;
      const saved = await this.persistSiteMaps();
      if (!saved) this.registration = previous;
      return saved;
    }

    async setEnqueueError(origin, code) {
      const previous = { ...this.enqueue };
      this.enqueue[origin] = code;
      const saved = await this.persistSiteMaps();
      if (!saved) this.enqueue = previous;
      return saved;
    }

    // A removed or left-out site keeps no error behind: nothing would ever
    // clear it, and the owner would see an alarm with nothing to act on.
    async clearSiteErrorsWhere(matches) {
      const pick = (map) => Object.keys(map || {}).filter((origin) => { try { return matches(origin); } catch (_e) { return false; } });
      const regGone = pick(this.registration);
      const enqGone = pick(this.enqueue);
      if (regGone.length === 0 && enqGone.length === 0) return true;
      const previous = { registration: { ...this.registration }, enqueue: { ...this.enqueue } };
      for (const origin of regGone) delete this.registration[origin];
      for (const origin of enqGone) delete this.enqueue[origin];
      const saved = await this.persistSiteMaps();
      if (!saved) {
        this.registration = previous.registration;
        this.enqueue = previous.enqueue;
      }
      this.notify();
      return saved;
    }

    async clearSiteError(kind, origin) {
      const target = kind === "registration" ? this.registration : this.enqueue;
      if (!Object.prototype.hasOwnProperty.call(target || {}, origin)) return true;
      const previous = { ...target };
      delete target[origin];
      const saved = await this.persistSiteMaps();
      if (!saved) {
        if (kind === "registration") this.registration = previous;
        else this.enqueue = previous;
      } else {
        this.notify();
      }
      return saved;
    }

    getStatus() {
      this.syncCaptureAuthority();
      const nowMs = this.now();
      const originGranted = globalThis.SolstoneHosts.hasLiveBrowserGrant(this);
      const fresh = (this.hostStateDeadline == null || nowMs < this.hostStateDeadline) &&
        (!this.lease || this.lease.standing === true || nowMs < this.lease.receivedAt + this.lease.freshnessMs);
      const capturePermitted = fresh && this.capturePermitted === true;

      const addSiteDecision = Gate.computeDecision({
        lease: this.lease,
        paused: this.paused,
        consentVersion: this.consentVersion,
        originGranted: true,
        pressure: this.pressure,
        hostCapture: fresh ? this.hostCapture : null,
        capturePermitted,
        now: nowMs,
      });
      const addSiteEligible = addSiteDecision.open === true;

      const gate = Gate.computeDecision({
        lease: this.lease,
        paused: this.paused,
        consentVersion: this.consentVersion,
        originGranted,
        pressure: this.pressure,
        hostCapture: fresh ? this.hostCapture : null,
        capturePermitted,
        now: nowMs,
      });

      const faultsObj = this.faults instanceof Map
        ? Object.fromEntries(this.faults.entries())
        : { ...(this.faults || {}) };

      return {
        inst: this.inst,
        captureEpoch: this.captureEpoch,
        everConnected: !!this.everConnected,
        appAnswered: !!this.appAnswered,
        connected: this.livePort != null,
        handshake: this.handshake,
        brand: this.brand,
        platform: this.platform,
        hostCapture: fresh ? this.hostCapture : null,
        hostDelivery: fresh ? this.hostDelivery : null,
        hostFailure: fresh ? this.hostFailure : null,
        custody: fresh && this.custody ? { ...this.custody } : null,
        about: this.about ? { ...this.about, journal_current: this.about.journal_current &&
          this.livePort != null && this.handshake === "ready" && this.aboutDeadline != null &&
          nowMs < this.aboutDeadline && fresh } : null,
        destinationGeneration: this.destinationGeneration,
        lease: fresh && this.lease ? { ...this.lease } : null,
        connectionGeneration: this.connectionGeneration,
        connectionToken: this.connectionToken,
        hostSettling: this.settlingRevision != null && this.settlingRevision === this.stateRevision &&
          this.livePort != null && this.handshake === "ready" && nowMs < this.settleUntil,
        behind: this.behind,
        pressure: { ...this.pressure },
        truncationByOrigin: this.truncationByOrigin || {},
        siteErrors: {
          registration: { ...(this.registration || {}) },
          enqueue: { ...(this.enqueue || {}) },
        },
        registration: { ...(this.registration || {}) },
        enqueue: { ...(this.enqueue || {}) },
        lossNotice: this.lossNotice ? { ...this.lossNotice } : null,
        paused: !!this.paused,
        clearedNotice: !!this.clearedNotice,
        consentVersion: this.consentVersion,
        consentAccepted: Gate.consentAccepted(this.consentVersion) === true,
        agreementRules: this.agreementRules === "firefox" || this.agreementRules === "safari" ? this.agreementRules : "chrome",
        versionOneFence: this.agreementRules === "chrome" && this.consentVersion === 1,
        firstRunAnswered: this.firstRunAnswered === true,
        livePatterns: [...(this.livePatterns || [])],
        fence: this.fence ? JSON.parse(JSON.stringify(this.fence)) : null,
        broadGrant: !!this.broadGrant,
        faults: faultsObj,
        excludedHosts: [...(this.excludedHosts || [])],
        appLeftOut: [...(this.appLeftOut || [])],
        appLeftOutRaw: [...(this.appLeftOutRaw || [])],
        appLeftOutEpoch: this.appLeftOutEpoch ?? null,
        appLeftOutRev: this.appLeftOutRev ?? null,
        leftOutCapable: !!this.leftOutCapable,
        desktop: this.desktop ? { ...this.desktop } : null,
        allSitesRegistration: this.allSitesRegistration,
        sitePolicyPending: this.sitePolicyPending,
        openTabs: this.openTabs ? { ...this.openTabs, openOrigins: Array.isArray(this.openTabs.openOrigins) ? this.openTabs.openOrigins.slice() : null } : { known: false, openOrigins: null, anyGrantedTabOpen: null },
        pauseWithApp: this.pauseWithApp !== false,
        appReportedPaused: this.appReportedPaused() === true,
        updateCheck: this.updateCheck,
        capturePermitted,
        addSiteEligible,
        gate,
      };
    }

    resetSession({ clearAbout = false, markSnapshot = false } = {}) {
      // Fence callbacks before disconnect(), which can call back synchronously.
      this.opEpoch++;
      const oldPort = this.livePort;
      this.livePort = null;
      this.handshake = "closed";
      this.settlingRevision = null;
      this.pendingAuthority = null;
      this.lastCaptureMessage = null;
      this.lastCaptureAt = undefined;
      this.heldState = null;
      this.promotedGeneration = null;
      this.lease = null;
      this.hostStateDeadline = null;
      this.capturePermitted = false;
      this.hostCapture = null;
      this.hostDelivery = null;
      this.hostFailure = null;
      this.custody = null;
      this.desktop = null;
      this.drainOwner = false;
      this.inflightBatch = null;
      this.resetSiteRules();
      if (clearAbout) {
        this.about = null;
        this.aboutDestination = null;
        this.aboutDeadline = null;
      }
      try { oldPort?.disconnect(); } catch (_e) { /* already gone */ }
      // connect publishes the replacement port or its failure.
      if (!clearAbout) this.notify();
      if (markSnapshot) return Outbox.markAllSnapshotRequired().catch(() => {});
    }

    connect() {
      this.resetSession({ clearAbout: true });
      this.stateRevision++;
      this.connectionGeneration++;
      const currentEpoch = this.opEpoch;
      const currentGen = this.connectionGeneration;
      const currentToken = mintConnectionToken();
      this.connectionToken = currentToken;

      const host = resolveHostName(this.runtimeId);
      this.hostName = host;
      if (!this.inst || !host || typeof this.connectNative !== "function") {
        this.handshake = "closed";
        this.notify();
        return;
      }

      let portObj = null;
      try {
        portObj = this.connectNative(host);
      } catch (_err) {
        this.livePort = null;
        this.handshake = "closed";
        this.notify();
        return;
      }

      if (!portObj) {
        this.livePort = null;
        this.handshake = "closed";
        this.notify();
        return;
      }

      this.livePort = portObj;
      this.handshake = "pending";
      this.handshakeStartedAt = this.now();
      this.schedule(() => {
        if (this.opEpoch === currentEpoch && this.handshake === "pending") {
          this.handlePortDisconnect(currentEpoch, currentGen, currentToken);
        }
      }, getConsts().HANDSHAKE_MS_BUDGET);

      const consts = getConsts();
      const helloMsg = {
        type: "hello",
        protocol: consts.WIRE_PROTOCOL,
        version: this.manifestVersion,
        brand: this.brand,
        inst: this.inst,
      };

      portObj.setQueueGuard?.(frame => this.guardQueuedFrame(frame));
      portObj.onMessage.addListener((msg, arrival) => {
        if (this.opEpoch !== currentEpoch || this.connectionGeneration !== currentGen || this.connectionToken !== currentToken) return;
        return this.handlePortMessage(msg, currentEpoch, currentGen, currentToken, portObj.setQueueGuard ? arrival : null);
      });

      portObj.onDisconnect.addListener(() => {
        if (this.opEpoch !== currentEpoch || this.connectionGeneration !== currentGen || this.connectionToken !== currentToken) return;
        this.handlePortDisconnect(currentEpoch, currentGen, currentToken);
      });

      try {
        portObj.postMessage(helloMsg);
      } catch (_e) {
        this.handlePortDisconnect(currentEpoch, currentGen, currentToken);
      }
      this.notify();
    }

    beginSettling(nowMs) {
      // Surfaces keep showing the last settled state while this settles, but
      // only while that state is still earned: never past its own lease, and
      // never past the next renewal, so a transition that never ends can't
      // hold the owner's surfaces either.
      const stillSettling = this.settlingRevision != null && this.settlingRevision === this.stateRevision &&
        nowMs < this.settleUntil;
      if (!stillSettling) {
        this.settleUntil = Math.min(nowMs + getConsts().STATE_RENEWAL_MS_INTERVAL, this.hostStateDeadline ?? Infinity);
      }
      const revision = ++this.stateRevision;
      this.settlingRevision = revision;
      if (this.now() < this.settleUntil) {
        this.schedule(() => {
          if (this.settlingRevision === revision && this.stateRevision === revision) this.notify();
        }, this.settleUntil - this.now());
      }
      return revision;
    }

    renewalKey(val) {
      return JSON.stringify([{ ...val, type: null }, this.readsThroughAppPause(val)]);
    }

    // A Safari receipt can still be committing when permission changes. Stop
    // reads and further sends now, but let the receipt finish on this port.
    guardQueuedFrame(frame) {
      const receivedAt = this.now();
      const decoded = frame === null ? null : globalThis.SolstoneNativeBrowser.decode(frame, "host_to_extension");
      const arrival = { receivedAt, decoded };
      const val = decoded?.value;
      if (val?.type === "accepted" || val?.type === "boundary") return arrival;
      if (val?.type === "state" && this.heldState?.key === this.renewalKey(val) &&
          (this.hostStateDeadline == null || receivedAt < this.hostStateDeadline)) return arrival;

      if (val?.type === "state") this.beginSettling(receivedAt);
      this.pendingAuthority = arrival;
      this.heldState = null;
      this.lease = null;
      this.capturePermitted = false;
      this.hostCapture = null;
      this.notify();
      return arrival;
    }

    async handlePortMessage(msg, epoch, gen, token, arrival) {
      if (this.opEpoch !== epoch || this.connectionGeneration !== gen || this.connectionToken !== token) return;
      const codec = globalThis.SolstoneNativeBrowser;
      const rawJson = typeof msg === "string" ? msg : JSON.stringify(msg);
      const decoded = arrival?.decoded ?? codec.decode(rawJson, "host_to_extension");
      if (arrival && this.pendingAuthority === arrival) this.pendingAuthority = null;

      if (decoded.status !== "accept") {
        return this.resetSession({ markSnapshot: true });
      }

      const val = decoded.value;
      const nowMs = arrival?.receivedAt ?? this.now();

      if (val.type === "hello_ack" || val.type === "state") {
        if (val.type === "hello_ack") {
          if (this.handshake !== "pending" || codec.handshakeExpired(this.handshakeStartedAt, nowMs, getConsts().HANDSHAKE_MS_BUDGET)) return;
          this.handshake = "ready";
          this.appAnswered = true;
        } else if (this.handshake !== "ready") return;
        return await this.applyCaptureMessage(val, epoch, gen, token, nowMs);
      }

      if (val.type === "unsupported") {
        this.behind = val.behind || "extension";
        this.resetSession();
        if (val.behind === "extension") {
          if (typeof this.requestUpdateCheck === "function") {
            this.updateCheck = "pending";
            this.notify();
            const fenceEpoch = this.opEpoch;
            try {
              const checkPromise = this.requestUpdateCheck();
              if (checkPromise && typeof checkPromise.then === "function") {
                checkPromise.then(
                  (status) => {
                    if (this.opEpoch !== fenceEpoch) return;
                    const st = typeof status === "string" ? status : status?.status;
                    if (st === "no_update" || st === "no-update") this.updateCheck = "no-update";
                    else if (st === "throttled") this.updateCheck = "throttled";
                    else if (st === "update_available" || st === "update-available") this.updateCheck = "no-update";
                    else this.updateCheck = "failure";
                    this.notify();
                  },
                  () => {
                    if (this.opEpoch !== fenceEpoch) return;
                    this.updateCheck = "failure";
                    this.notify();
                  }
                );
              }
            } catch (_e) {
              this.updateCheck = "failure";
              this.notify();
            }
          } else {
            this.updateCheck = "manual";
            this.notify();
          }
        }
        return;
      }

      if (val.type === "accepted") {
        if (this.handshake !== "ready") return;
        if (this.inflightBatch && !this.inflightBatch.receipting && this.inflightBatch.batchId === val.batch_id &&
            val.destination_generation === this.inflightBatch.destinationGeneration && val.inst === this.inst) {
          const batchId = val.batch_id;
          const operation = this.inflightBatch;
          operation.receipting = true;
          const fence = { epoch: this.opEpoch, gen, token, port: this.livePort, destGen: this.destinationGeneration, stateRevision: this.stateRevision };

          try {
            if (val.result === "accepted" || val.result === "duplicate") {
              this.retryBackoff = null;
              await Outbox.removeBatch(batchId);
              if (this.opEpoch !== fence.epoch || this.livePort !== fence.port) return;
              await this.refreshStorageStatus();
              if (this.opEpoch !== fence.epoch || this.livePort !== fence.port) return;
              if (this.inflightBatch === operation) {
                this.inflightBatch = null;
                this.drainOwner = false;
              }
              this.notify();
              await this.drain();
              return;
            } else if (val.result === "rejected") {
              const rejectRes = await Outbox.applyRejectedReceipt(batchId, val);
              if (this.opEpoch !== fence.epoch || this.livePort !== fence.port) return;
              await this.refreshStorageStatus();
              if (this.opEpoch !== fence.epoch || this.livePort !== fence.port) return;
              if (this.inflightBatch === operation) {
                this.inflightBatch = null;
                this.drainOwner = false;
              }
              if (rejectRes?.seq) {
                this.lossNotice = await DB.get("meta", "lossNotice");
              }
              if (val.class === "retryable" || val.reason === "expired_unaccepted") {
                const wait = this.retryWait(batchId);
                this.retryNotBefore = this.now() + wait;
                this.schedule(() => this.drain(), wait);
              } else if (val.reason === "stale_generation") {
                if (this.stateRevision === fence.stateRevision) this.retryAfterState = true;
              } else {
                await this.drain();
              }
              this.notify();
              return;
            }
          } catch (_err) {
            if (this.inflightBatch !== operation) return;
            this.inflightBatch = null;
            this.drainOwner = false;
            const wait = this.retryWait(batchId);
            this.retryNotBefore = this.now() + wait;
            this.schedule(() => {
              if (this.opEpoch === fence.epoch && this.livePort === fence.port) this.drain();
            }, wait);
            this.notify();
          }

        }
        return;
      }

      if (val.type === "boundary") {
        if (this.handshake !== "ready") return;
        const fence = { epoch: this.opEpoch, gen, token, port: this.livePort };
        await Outbox.markAllSnapshotRequired();
        if (this.opEpoch !== fence.epoch || this.connectionGeneration !== fence.gen || this.connectionToken !== fence.token || this.livePort !== fence.port) {
          return;
        }
        this.notify();
        if (typeof this.requestSnapshots === "function") {
          this.requestSnapshots();
        }
        return;
      }

      if (val.type === "bye") {
        return this.resetSession({ markSnapshot: true });
      }
    }

    async applyCaptureMessage(val, epoch, gen, token, nowMs = this.now()) {
      if (!val) return;
      this.lastCaptureMessage = val;
      this.lastCaptureAt = nowMs;
      const codec = globalThis.SolstoneNativeBrowser;
      this.applySiteRules(val, nowMs);
      if (this.pendingAuthority) return;
      if (Object.prototype.hasOwnProperty.call(val, "desktop")) {
        if (val.desktop && typeof val.desktop === "object") {
          const knownSites = ["on", "needs_access", "unreadable", "not_checked"];
          const rawSites = val.desktop.sites;
          const sites = knownSites.includes(rawSites) ? rawSites : "not_checked";
          this.desktop = {
            screen: val.desktop.screen === true,
            activity: val.desktop.activity === true,
            sites,
          };
        }
      }
      // The app repeats its state every few seconds. A repeat of the state in
      // force, on the same connection and before that state lapses, only moves
      // its deadline. Any other state, or the first one after a withdrawal,
      // withdraws authority first.
      const renewalKey = this.renewalKey(val);
      const held = this.heldState;
      this.heldState = null;
      if (val.type === "state" && held && held.key === renewalKey && held.epoch === epoch && held.gen === gen && held.token === token &&
          held.revision === this.stateRevision && this.settlingRevision == null && this.handshake === "ready" &&
          this.opEpoch === epoch && this.connectionGeneration === gen && this.connectionToken === token &&
          this.hostCapture != null && (this.capturePermitted ? this.lease != null : this.lease == null) &&
          (this.hostStateDeadline == null || this.now() < this.hostStateDeadline)) {
        this.heldState = held;
        held.extend(nowMs);
        if (typeof this.onRenewal === "function") {
          try { this.onRenewal(); } catch (_e) {}
        }
        await this.afterState(val);
        return;
      }

      // Clear the old destination before the first status or any await,
      // including a new destination with absent or malformed optional facts.
      if (val.type === "hello_ack" || this.aboutDestination !== (val.destination_generation || null)) {
        this.about = null;
        this.aboutDestination = val.destination_generation || null;
      }
      this.aboutDeadline = null;
      const about = globalThis.SolstoneAbout?.decode(val.about) || null;
      const deliveryContinues = this.destinationGeneration === val.destination_generation &&
        ["permitted", "paused", "intake_off"].includes(val.capture);
      const revision = this.beginSettling(nowMs);
      const current = () => !this.pendingAuthority && this.opEpoch === epoch && this.connectionGeneration === gen &&
        this.connectionToken === token && this.stateRevision === revision && this.handshake === "ready";
      // Withdraw old authority before any durable transition. A newer state
      // aborts this transition's still-active transaction through notify().
      this.lease = null;
      this.capturePermitted = false;
      this.hostCapture = null;
      this.hostDelivery = null;
      this.hostFailure = null;
      this.custody = null;
      if (!deliveryContinues) {
        this.destinationGeneration = null;
        this.drainOwner = false;
        this.inflightBatch = null;
      }
      this.notify();
      if (!(typeof val.destination_generation === "string" && val.destination_generation.length > 0)) this.promotedGeneration = null;
      try {
        // Held pages wait for a destination. Once a connection has promoted
        // them for this one, a state that keeps it has nothing more to promote.
        if (typeof val.destination_generation === "string" && val.destination_generation.length > 0 &&
            val.destination_generation !== this.promotedGeneration) {
          this.promotedGeneration = null;
          const promoted = await Outbox.promoteHeldForGeneration(val.destination_generation, current);
          if (!current()) return;
          this.promotedGeneration = val.destination_generation;
          if (promoted?.count) {
            await this.refreshStorageStatus();
            if (!current()) return;
          }
        }
        if (!current()) return;
        if (val.capture !== "unavailable" && !this.everConnected) {
          await DB.put("meta", true, "everConnected");
          if (!current()) return;
          this.everConnected = true;
        }
      } catch (_e) {
        // The transition failed: the withdrawn state is the true one now.
        if (current()) {
          this.settlingRevision = null;
          this.notify();
        }
        return;
      }
      if (!current()) return;
      this.settlingRevision = null;

      const stateForCapture = this.readsThroughAppPause(val)
        ? { ...val, capture: "permitted" }
        : val;

      this.hostCapture = stateForCapture.capture;
      this.hostDelivery = val.delivery || null;
      this.hostFailure = val.failure || null;
      this.custody = val.custody ? { ...val.custody } : null;
      this.destinationGeneration = val.destination_generation || null;
      this.behind = null;
      this.capturePermitted = codec.captureIsPermitted(stateForCapture);
      this.hostStateDeadline = val.freshness_ms > 0 && !this.standingAuthority ? nowMs + val.freshness_ms : null;
      if (about) {
        this.about = about;
        this.aboutDeadline = this.hostStateDeadline;
      }
      const expire = (deadline) => {
        if (!current() || this.hostStateDeadline !== deadline) return;
        this.heldState = null;
        this.lease = null;
        this.capturePermitted = false;
        this.hostCapture = null;
        this.hostDelivery = null;
        this.hostFailure = null;
        this.custody = null;
        this.notify();
      };
      const scheduleExpiry = () => {
        const deadline = this.hostStateDeadline;
        if (deadline != null) this.schedule(() => expire(deadline), deadline - this.now());
      };
      if (this.hostStateDeadline != null && this.now() >= this.hostStateDeadline) {
        expire(this.hostStateDeadline);
      } else {
        if (this.capturePermitted) {
          this.lease = { token, generation: val.destination_generation, receivedAt: nowMs, freshnessMs: val.freshness_ms,
            ...(this.standingAuthority ? { standing: true } : {}) };
        }
        scheduleExpiry();
        // A new state may be what the app needed to take a refused batch: the
        // wait starts over, and an earlier long wait is cut short.
        if (this.retryBackoff) {
          this.retryBackoff = null;
          const soon = this.now() + this.retryDelayMs;
          if (this.retryNotBefore > soon) {
            this.retryNotBefore = soon;
            this.schedule(() => this.drain(), this.retryDelayMs);
          }
        }
        this.heldState = {
          key: renewalKey, epoch, gen, token, revision,
          extend: (at) => {
            this.hostStateDeadline = val.freshness_ms > 0 && !this.standingAuthority ? at + val.freshness_ms : null;
            if (about) this.aboutDeadline = this.hostStateDeadline;
            if (this.lease && this.lease.standing !== true) this.lease = { ...this.lease, receivedAt: at };
            scheduleExpiry();
          },
        };
      }
      this.notify();
      await this.afterState(val);
    }

    // A batch the app didn't take is offered again after the retry delay,
    // doubling each time the same batch is not taken, up to the maximum. The
    // wait counts from when it was last offered (already waited, for one that
    // went unanswered).
    retryWait(batchId, waited = 0) {
      const step = this.retryBackoff?.batchId === batchId ? Math.min(this.retryBackoff.step + 1, 20) : 0;
      this.retryBackoff = { batchId, step };
      return Math.max(0, Math.min(this.retryDelayMs * 2 ** step, this.retryMaxMs) - waited);
    }

    async afterState(val) {
      if (typeof val.destination_generation === "string" && val.destination_generation.length > 0) {
        this.retryAfterState = false;
      }
      this.syncExcludedHosts();
      await this.drain();
    }

    // The setting reaches only the owner's own pause. An app that cannot say
    // so (no `away` fact) or reports nobody at the computer (locked, asleep)
    // closes reading whatever the setting says.
    readsThroughAppPause(val) {
      return this.pauseWithApp === false && val?.capture === "paused" && val.away === false;
    }

    appReportedPaused() {
      return this.readsThroughAppPause(this.lastCaptureMessage);
    }

    async reapplyLastCapture() {
      if (this.pendingAuthority || !this.lastCaptureMessage || this.handshake !== "ready") return;
      this.heldState = null;
      return await this.applyCaptureMessage(this.lastCaptureMessage, this.opEpoch, this.connectionGeneration, this.connectionToken, this.lastCaptureAt);
    }

    handlePortDisconnect(epoch, gen, token) {
      if (this.opEpoch !== epoch || this.connectionGeneration !== gen || this.connectionToken !== token) return;
      this.resetSession({ markSnapshot: true });
    }

    async poll(now) {
      const consts = getConsts();
      this.pumpRuleQueue();
      const codec = globalThis.SolstoneNativeBrowser;
      const monoNow = Number(now !== undefined ? now : this.now());

      if (this.livePort && this.handshake === "pending" &&
          codec.handshakeExpired(this.handshakeStartedAt, monoNow, consts.HANDSHAKE_MS_BUDGET)) {
        this.resetSession({ markSnapshot: true });
      }

      if (this.lease || this.hostStateDeadline != null) {
        if ((this.hostStateDeadline != null && monoNow >= this.hostStateDeadline) ||
            (this.lease && this.lease.standing !== true && !codec.freshnessAuthorizesSkim(this.lease.receivedAt, this.lease.freshnessMs, monoNow))) {
          this.lease = null;
          this.hostCapture = null;
          this.hostDelivery = null;
          this.hostFailure = null;
          this.custody = null;
          this.capturePermitted = false;
          this.notify();
        }
      }

      if (this.outstandingRule && globalThis.SolstoneLeftOut?.migrationBlocked(this.outstandingRule, monoNow)) {
        this.migrationBlocked = true;
      }
      if (this.leftOutCapable) {
        this.pumpMigration();
      }

      // Only a full store needs looking at again to notice it has room: every
      // write, receipt and refusal already updates the pressure it causes.
      if (this.pressure?.active) await this.refreshStorageStatus();
      this.notify();
      if (!this.livePort) {
        this.connect();
      } else {
        await this.drain();
      }
    }

    async refreshStorageStatus() {
      const cap = await Outbox.getCapacityStatus();
      const held = this.pressure.active && this.pressure.blockedAtBytes != null && cap.totalBytes >= this.pressure.blockedAtBytes;
      this.pressure = held ? this.pressure : cap.pressure;
      this.lossNotice = (await DB.get("meta", "lossNotice")) || null;
    }

    async drain() {
      if (this.retryAfterState) return;
      if (this.drainOwner || !this.livePort || this.handshake !== "ready") return;
      if (!this.destinationGeneration) return;
      if (!["permitted", "paused", "intake_off"].includes(this.hostCapture)) return;
      if (this.retryNotBefore && this.now() < this.retryNotBefore) {
        // The wait belongs to the batch that was refused. If that batch has
        // left the store, the next one doesn't inherit it.
        const waiting = this.retryBackoff;
        if (!waiting) return;
        let stillHeld = true;
        try { stillHeld = (await DB.get("outbox", waiting.batchId)) != null; } catch (_e) {}
        if (stillHeld || this.retryBackoff !== waiting) return;
        this.retryBackoff = null;
        this.retryNotBefore = 0;
        if (this.drainOwner || !this.livePort || this.handshake !== "ready" || !this.destinationGeneration ||
            !["permitted", "paused", "intake_off"].includes(this.hostCapture)) return;
      }

      const owner = {};
      this.drainOwner = owner;
      const fence = {
        epoch: this.opEpoch,
        gen: this.connectionGeneration,
        token: this.connectionToken,
        port: this.livePort,
        destGen: this.destinationGeneration,
      };
      const ownsDrain = () => this.opEpoch === fence.epoch &&
        this.connectionGeneration === fence.gen && this.connectionToken === fence.token &&
        this.livePort === fence.port && this.destinationGeneration === fence.destGen &&
        this.drainOwner === owner && this.handshake === "ready" &&
        ["permitted", "paused", "intake_off"].includes(this.hostCapture);

      try {
        const head = await Outbox.getHead();
        if (!ownsDrain()) {
          if (this.drainOwner === owner) this.drainOwner = false;
          return;
        }

        if (!head) {
          this.drainOwner = false;
          return;
        }

        const cursor = await DB.get("producer", `${head.inst}\n${head.ctx}`);
        if (!ownsDrain()) {
          if (this.drainOwner === owner) this.drainOwner = false;
          return;
        }

        const sendingDelta = !head.sendSnapshot && Array.isArray(head.records) && head.records.some(record => record.t === "delta");
        if (sendingDelta && head.destinationGeneration !== this.destinationGeneration &&
            (!cursor || cursor.generation !== this.destinationGeneration)) {
          this.drainOwner = false;
          return;
        }

        const wireBatch = Outbox.buildWireBatch(head, {
          destinationGeneration: this.destinationGeneration,
          queuedAtMs: this.wallNow(),
        });
        Outbox.validateWireBatch(wireBatch);

        this.inflightBatch = {
          batchId: head.batchId,
          seq: head.seq,
          destinationGeneration: this.destinationGeneration,
          wireBatch,
          postedAt: this.now(),
        };

        const operation = this.inflightBatch;
        this.livePort.postMessage(wireBatch);

        this.schedule(() => {
          if (this.inflightBatch === operation && this.drainOwner === owner && !operation.receipting) {
            this.inflightBatch = null;
            this.drainOwner = false;
            // Unanswered: offer it again, sooner the first time, as the
            // retry wait counts from when it went out.
            const wait = this.retryWait(operation.batchId, this.inflightAckMs);
            if (wait > 0) {
              this.retryNotBefore = this.now() + wait;
              this.schedule(() => this.drain(), wait);
            } else {
              this.drain();
            }
          }
        }, this.inflightAckMs);
      } catch (_err) {
        if (this.drainOwner === owner) {
          this.drainOwner = false;
          this.inflightBatch = null;
        }
      }
    }
  }

  Object.assign(SolstoneNativePortController.prototype,
    globalThis.SolstoneTruncationNotices, globalThis.SolstoneSiteRules);
  SolstoneNativePortController.resolveHostName = resolveHostName;
  globalThis.SolstoneNativePort = SolstoneNativePortController;
})();

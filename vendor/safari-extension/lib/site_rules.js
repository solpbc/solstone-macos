// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

(function () {
  "use strict";

  function arraysEqual(a, b) {
    if (a === b) return true;
    if (!Array.isArray(a) || !Array.isArray(b)) return false;
    if (a.length !== b.length) return false;
    for (let i = 0; i < a.length; i++) {
      if (a[i] !== b[i]) return false;
    }
    return true;
  }

  globalThis.SolstoneSiteRules = {
    resetSiteRules() {
      this.leftOutCapable = false;
      this.ruleQueue = [];
      this.ruleId = 0;
      this.outstandingRule = null;
      this.migrationQueue = [];
      this.refusedHosts = new Set();
      this.migrationBlocked = false;
      this.lastRuleSentAt = null;
      if (this.migrationTimer != null) this.clearSchedule(this.migrationTimer);
      this.migrationTimer = null;
    },

    applySiteRules(val, nowMs) {
      if (val.type === "hello_ack" || val.type === "state") {
        this.leftOutCapable = Object.prototype.hasOwnProperty.call(val, "left_out");
      }

      if (Object.prototype.hasOwnProperty.call(val, "left_out")) {
        const res = globalThis.SolstoneLeftOut ? globalThis.SolstoneLeftOut.applyList({
          epoch: val.left_out_epoch,
          rev: val.left_out_rev,
          savedEpoch: this.appLeftOutEpoch,
          savedRev: this.appLeftOutRev,
          savedList: this.appLeftOut,
          savedRawList: this.appLeftOutRaw,
          localExcluded: this.excludedHosts,
          frameList: val.left_out,
          normalizeHost: (h) => (globalThis.SolstoneHosts ? globalThis.SolstoneHosts.excludedHostname(h) : h),
        }) : { list: val.left_out, rawList: val.left_out, epoch: val.left_out_epoch, rev: val.left_out_rev, localExcluded: this.excludedHosts, migrated: [] };

        const prevExcluded = this.excludedHosts;
        const prevAppLeftOut = this.appLeftOut;
        const prevRaw = this.appLeftOutRaw;
        const prevEpoch = this.appLeftOutEpoch;
        const prevRev = this.appLeftOutRev;

        const nextExcluded = res.localExcluded;
        const nextAppLeftOut = res.list;
        const nextRaw = res.rawList || val.left_out;
        const nextEpoch = res.epoch;
        const nextRev = res.rev;

        const excludedChanged = !arraysEqual(nextExcluded, prevExcluded);
        const appLeftOutChanged = !arraysEqual(nextAppLeftOut, prevAppLeftOut);
        const rawChanged = !arraysEqual(nextRaw, prevRaw);
        const epochChanged = nextEpoch !== prevEpoch;
        const revChanged = nextRev !== prevRev;

        this.appLeftOut = nextAppLeftOut;
        this.appLeftOutRaw = nextRaw;
        this.appLeftOutEpoch = nextEpoch;
        this.appLeftOutRev = nextRev;
        this.excludedHosts = nextExcluded;

        if (excludedChanged) {
          this.excludedGen++;
        }

        const changed = excludedChanged || appLeftOutChanged || rawChanged || epochChanged || revChanged;

        if (changed) {
          this.commitLeftOut({
            appLeftOut: this.appLeftOut,
            appLeftOutRaw: this.appLeftOutRaw,
            appLeftOutEpoch: this.appLeftOutEpoch,
            appLeftOutRev: this.appLeftOutRev,
            excludedHosts: this.excludedHosts,
          }).catch(() => {});
        }

        const effectiveChanged = excludedChanged || appLeftOutChanged;
        if (effectiveChanged && typeof this.syncSiteRegistrations === "function") {
          this.syncSiteRegistrations().catch(() => {});
        }
      }
      if (Object.prototype.hasOwnProperty.call(val, "site_rule_ack")) {
        if (this.outstandingRule && globalThis.SolstoneLeftOut && Object.prototype.hasOwnProperty.call(val, "left_out")) {
          const ackStatus = globalThis.SolstoneLeftOut.noteAck({
            outstandingId: this.outstandingRule.id,
            ackId: val.site_rule_ack,
          });
          if (ackStatus === "settled") {
            const frameList = Array.isArray(val.left_out) ? val.left_out : [];
            const result = globalThis.SolstoneLeftOut.ruleResult({
              outstanding: this.outstandingRule,
              frameList,
            });
            if (result === "refused") {
              this.refusedHosts.add(this.outstandingRule.host);
            }
            const settledHost = this.outstandingRule.host;
            this.outstandingRule = null;
            const qIdx = this.migrationQueue.indexOf(settledHost);
            if (qIdx !== -1) this.migrationQueue.splice(qIdx, 1);
            this.pumpRuleQueue();
          }
        }
      }
      if (this.outstandingRule && globalThis.SolstoneLeftOut?.migrationBlocked(this.outstandingRule, nowMs)) {
        this.migrationBlocked = true;
      }
    },

    syncExcludedHosts() {
      if (this.leftOutCapable) {
        const rawList = Array.isArray(this.appLeftOutRaw) ? this.appLeftOutRaw : [];
        for (const h of this.excludedHosts) {
          if (!rawList.includes(h) && !this.migrationQueue.includes(h) && !this.refusedHosts.has(h)) {
            this.migrationQueue.push(h);
          }
        }
        this.pumpRuleQueue();
      }
    },

    commitLeftOut(patch, setCfg = this.persistCfg) {
      this.leftOutTail = this.leftOutTail.catch(() => {}).then(async () => {
        if (typeof setCfg !== "function") return;
        // A queued app frame can predate an owner change. Save the current
        // local list with its app state, then catch changes during the write.
        let gen = this.excludedGen;
        await setCfg({ ...patch, excludedHosts: [...this.excludedHosts] });
        while (gen !== this.excludedGen) {
          gen = this.excludedGen;
          await setCfg({ excludedHosts: [...this.excludedHosts] });
        }
      });
      return this.leftOutTail;
    },

    includeHost(host) {
      const H = globalThis.SolstoneHosts;
      const norm = H?.excludedHostname ? H.excludedHostname(host) : host;
      const toInclude = new Set([host]);
      if (norm) toInclude.add(norm);
      for (const raw of this.appLeftOutRaw || []) {
        if (H?.excludedHostname && H.excludedHostname(raw) === norm) {
          toInclude.add(raw);
        }
      }
      for (const h of toInclude) {
        if (!this.ruleQueue.some((item) => item.host === h && item.out === false)) {
          this.ruleQueue.push({ host: h, out: false });
        }
      }
      this.pumpRuleQueue();
    },

    // Owner rules wait behind any rule already in flight, so an answer is
    // never matched to the wrong rule.
    queueSiteRule(host, out) {
      if (!this.ruleQueue.some((item) => item.host === host && item.out === !!out)) {
        this.ruleQueue.push({ host, out: !!out });
      }
      this.pumpRuleQueue();
    },

    pumpRuleQueue() {
      if (!this.leftOutCapable || !this.livePort || this.handshake !== "ready") return;
      if (this.outstandingRule) {
        // A rule unanswered for 10 s stops migration for this connection but
        // never blocks the owner's own later rules.
        if (this.now() - this.outstandingRule.sentAt < 10000) return;
        this.migrationBlocked = true;
        this.outstandingRule = null;
      }
      if (this.ruleQueue.length > 0) {
        const next = this.ruleQueue.shift();
        this.sendSiteRule(next.host, next.out);
        return;
      }
      this.pumpMigration();
    },

    sendSiteRule(host, out) {
      if (!this.leftOutCapable || !this.livePort || this.handshake !== "ready") return false;
      const id = ++this.ruleId;
      const msg = { type: "site_rule", id, host, out: !!out };
      this.outstandingRule = { id, host, out: !!out, sentAt: this.now() };
      this.lastRuleSentAt = this.now();
      try {
        this.livePort.postMessage(msg);
        return true;
      } catch (_e) {
        return false;
      }
    },

    pumpMigration() {
      if (!this.leftOutCapable || !this.livePort || this.handshake !== "ready" || this.migrationBlocked) return;
      const now = this.now();
      if (this.outstandingRule) {
        if (now - this.outstandingRule.sentAt >= 10000 || globalThis.SolstoneLeftOut?.migrationBlocked(this.outstandingRule, now)) {
          this.migrationBlocked = true;
        }
        return;
      }
      const H = globalThis.SolstoneHosts;
      while (this.migrationQueue.length > 0) {
        const candidate = this.migrationQueue[0];
        const valid = this.excludedHosts.includes(candidate) &&
          !(this.appLeftOutRaw && this.appLeftOutRaw.includes(candidate)) &&
          (H?.excludedHostname ? H.excludedHostname(candidate) === candidate : true) &&
          !this.refusedHosts.has(candidate);
        if (!valid) {
          this.migrationQueue.shift();
          continue;
        }
        break;
      }
      if (this.migrationQueue.length === 0) return;
      const nextHost = globalThis.SolstoneLeftOut?.nextMigration({
        queue: this.migrationQueue,
        refused: this.refusedHosts,
        outstanding: this.outstandingRule,
        now,
        lastSentAt: this.lastRuleSentAt,
        blocked: this.migrationBlocked,
      });
      if (!nextHost) {
        if (!this.outstandingRule && !this.migrationBlocked && this.migrationQueue.length > 0) {
          const waitMs = Math.max(0, 1000 - (now - (this.lastRuleSentAt || 0)));
          if (this.migrationTimer == null && waitMs > 0) {
            this.migrationTimer = this.schedule(() => {
              this.migrationTimer = null;
              this.pumpMigration();
            }, waitMs);
          }
        }
        return;
      }
      const isValid = this.excludedHosts.includes(nextHost) &&
        !(this.appLeftOutRaw && this.appLeftOutRaw.includes(nextHost)) &&
        (H?.excludedHostname ? H.excludedHostname(nextHost) === nextHost : true) &&
        !this.refusedHosts.has(nextHost);
      if (!isValid) {
        const idx = this.migrationQueue.indexOf(nextHost);
        if (idx !== -1) this.migrationQueue.splice(idx, 1);
        return;
      }
      this.sendSiteRule(nextHost, true);
    },
  };
})();

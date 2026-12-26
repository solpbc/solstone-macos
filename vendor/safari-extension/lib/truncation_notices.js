// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

(function () {
  "use strict";

  const DB = globalThis.SolstoneDB;
  const Outbox = globalThis.SolstoneNativeOutbox;

  globalThis.SolstoneTruncationNotices = {
    serializeTruncation(work) {
      const operation = this.truncationChain.catch(() => {}).then(work);
      this.truncationChain = operation;
      return operation;
    },

    normalizeTruncation(entry) {
      if (!entry) return { count: 0, sequence: 0, dismissedThrough: 0, newestId: "", documents: {} };
      if (Number.isSafeInteger(entry.sequence)) return entry;
      // Preserve every retained pre-repair identity, including stale UI actions.
      const dismissed = [...new Set(entry.dismissed || [])];
      if (entry.dismissThroughId && !dismissed.includes(entry.dismissThroughId)) dismissed.push(entry.dismissThroughId);
      const pending = [...new Set(entry.pending || [])].filter(id => !dismissed.includes(id));
      const count = Math.max(pending.length, Number.isSafeInteger(entry.count) ? entry.count : 0);
      const legacy = Object.fromEntries([...dismissed, ...pending].map((id, i) => [id, i + 1]));
      return { count, sequence: dismissed.length + count, dismissedThrough: dismissed.length,
        newestId: count ? `trunc-${dismissed.length + count}` : "", documents: {}, legacy };
    },

    // Counts and dismissal sequences are independent of outbox history.
    prepareTruncation(origin, id, { slot = id, documentId = id, omitted = true, legacyId = null } = {}) {
      const next = { ...this.truncationByOrigin };
      const current = this.normalizeTruncation(next[origin]);
      const last = current.documents?.[slot];
      if (!omitted && !last && !current.legacy) return null;
      if (last?.documentId === documentId && last.omitted === omitted && (!omitted || last.id === id)) return null;
      // A slot has one current document, even across origin changes.
      for (const [otherOrigin, value] of Object.entries(next)) {
        if (otherOrigin !== origin && Object.hasOwn(value.documents || {}, slot)) {
          const documents = { ...value.documents }; delete documents[slot];
          next[otherOrigin] = { ...value, documents };
        }
      }
      const wasLegacy = !last && legacyId && Object.hasOwn(current.legacy || {}, legacyId);
      const sequence = current.sequence + (omitted && !wasLegacy ? 1 : 0);
      if (!Number.isSafeInteger(sequence)) throw Object.assign(new Error("notice capacity"), { code: "storage_error" });
      next[origin] = { ...current, sequence,
        count: sequence - current.dismissedThrough,
        newestId: omitted ? `trunc-${sequence}` : current.newestId,
        documents: { ...current.documents, [slot]: { documentId, id, omitted } },
      };
      // Refuse more metadata rather than lose notices or retain page bodies.
      // The outbox transaction aborts too; the existing site-error exposes it.
      if (new TextEncoder().encode(JSON.stringify(next)).length > 1024 * 1024) {
        throw Object.assign(new Error("notice capacity"), { code: "storage_error" });
      }
      return next;
    },

    enqueueObservedSkim(args, origin, observation) {
      args = { ...args, blocks: structuredClone(args.blocks) };
      return this.serializeTruncation(async () => {
        const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(JSON.stringify([args.blocks, observation.omitted, observation.clips])));
        const id = Array.from(new Uint8Array(digest), b => b.toString(16).padStart(2, "0")).join("");
        const legacyId = `${observation.documentId}:${globalThis.SolstoneBlocks.hashStr(JSON.stringify(args.blocks))}:${observation.omitted}:${observation.clips.join(",")}`;
        const next = this.prepareTruncation(origin, id, { ...observation, legacyId });
        const result = await Outbox.enqueueSkim({ ...args,
          writeObservation: next ? meta => meta.put(next, "truncationByOrigin") : null,
        });
        if (next) { this.truncationByOrigin = next; this.notify(); }
        return result;
      });
    },

    pruneTruncationDocuments(keepSlot) {
      return this.serializeTruncation(async () => {
        const next = { ...this.truncationByOrigin };
        let changed = false;
        for (const [origin, entry] of Object.entries(next)) {
          const documents = { ...entry.documents };
          for (const slot of Object.keys(documents)) if (!keepSlot(slot, documents[slot])) { delete documents[slot]; changed = true; }
          next[origin] = { ...entry, documents };
        }
        if (!changed) return true;
        try {
          await DB.put("meta", next, "truncationByOrigin");
          this.truncationByOrigin = next;
          return true;
        } catch (_e) { return false; }
      });
    },

    dismissTruncation(origin, id) {
      return this.serializeTruncation(async () => {
        const existing = this.truncationByOrigin[origin];
        if (!existing) return { ok: true, dismissed: false };
        const current = this.normalizeTruncation(existing);
        const match = /^trunc-([1-9][0-9]*)$/.exec(id);
        const through = match ? Number(match[1]) : current.legacy?.[id];
        if (!current || !Number.isSafeInteger(through) || through <= current.dismissedThrough || through > current.sequence) {
          return { ok: true, dismissed: false };
        }
        const next = { ...this.truncationByOrigin, [origin]: {
          ...current, dismissedThrough: through, count: current.sequence - through,
        } };
        try { await DB.put("meta", next, "truncationByOrigin"); }
        catch (_e) { return { ok: false, error: "storage_error" }; }
        this.truncationByOrigin = next;
        this.notify();
        return { ok: true, dismissed: true };
      });
    },
  };
})();

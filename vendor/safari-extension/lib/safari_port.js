// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc
//
// safari_port.js — gives Safari the one native port the controller expects.
// Safari routes connectNative to the app's extension handler one message at a
// time, and the app answers through dispatched messages that reach every open
// port. Each connection carries its own id: outgoing frames travel as
// { c, f } and only frames addressed to this connection are delivered.

(function () {
  "use strict";

  const { isSafari } = globalThis.SolstoneEnv;

  function mintConnectionId() {
    const bytes = new Uint8Array(16);
    crypto.getRandomValues(bytes);
    return [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");
  }

  // Safari wraps dispatched messages as { name, userInfo }; the handler's own
  // replies arrive bare. Both carry { c, f, closed }.
  function framesFor(message, id) {
    if (!message || typeof message !== "object") return null;
    const body = message.userInfo && typeof message.userInfo === "object" ? message.userInfo : message;
    if (body.c !== id) return null;
    const frames = Array.isArray(body.f) ? body.f : typeof body.f === "string" ? [body.f] : [];
    return { frames: frames.filter((frame) => typeof frame === "string"), closed: body.closed === true };
  }

  // Invoke synchronous listeners inline. Only a pending listener defers the
  // next frame, including frames in later replies and the final disconnect.
  function createInbox() {
    const messages = [], disconnects = [];
    let open = true, ending = false, pending = null, guard;

    function dispatch(listeners, ...args) {
      const waits = [];
      for (const listener of listeners) {
        try {
          const result = listener(...args);
          if (typeof result?.then === "function") waits.push(Promise.resolve(result).catch(() => {}));
        } catch (_e) { /* listener faults stay local */ }
      }
      if (waits.length) return Promise.all(waits);
    }

    function enqueue(frame) {
      if (!open || ending) return;
      ending = frame === null;
      const arrival = pending && guard ? guard(frame) : null;
      const run = () => {
        if (!open) return;
        if (frame !== null) return dispatch(messages, frame, arrival);
        open = false;
        return dispatch(disconnects);
      };
      const work = pending ? pending.then(run) : run();
      if (work) {
        pending = work;
        work.then(() => { if (pending === work) pending = null; });
      }
    }

    return {
      events: {
        onMessage: { addListener(fn) { messages.push(fn); } },
        onDisconnect: { addListener(fn) { disconnects.push(fn); } },
        setQueueGuard(fn) { guard = fn; },
      },
      get open() { return open; },
      cancel() { open = false; },
      deliver(parsed) {
        for (const frame of parsed.frames) enqueue(frame);
        if (parsed.closed) enqueue(null);
        return pending;
      },
      close() { enqueue(null); },
    };
  }

  function connect(runtime, hostName, mintId = mintConnectionId) {
    const native = runtime.connectNative(hostName);
    const id = mintId();
    const inbox = createInbox();

    native.onMessage.addListener((message) => {
      const parsed = framesFor(message, id);
      if (parsed) return inbox.deliver(parsed);
    });
    native.onDisconnect.addListener(inbox.close);

    return {
      id,
      ...inbox.events,
      postMessage(message) {
        if (!inbox.open) throw new Error("disconnected");
        native.postMessage({ c: id, f: JSON.stringify(message) });
      },
      // Like Chrome, a local disconnect does not notify this port's own listeners.
      disconnect() {
        if (!inbox.open) return;
        inbox.cancel();
        try { native.postMessage({ c: id, close: true }); } catch (_e) { /* already gone */ }
        try { native.disconnect(); } catch (_e) { /* already gone */ }
      },
    };
  }

  globalThis.SolstoneSafariPort = { isSafari, connect, framesFor, createInbox };
})();

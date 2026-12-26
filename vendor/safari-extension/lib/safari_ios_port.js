// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

(function () {
  "use strict";
  const Env = globalThis.SolstoneEnv;
  const mac = globalThis.SolstoneSafariPort;
  if (!Env.isIOS()) return;
  // Safari on iPhone and iPad has no app-to-extension dispatch, so each exchange is a
  // request the extension's native handler answers. The handler is part of the
  // solstone app and works from the store the app shares with it, whether or not
  // the app is running. Exchanges happen when something needs one: a hello, a batch,
  // or refresh(). Nothing runs on a timer, because iOS gives a closed app no
  // connection to keep alive and Safari redraws its page menu for an extension's activity.
  function connect(runtime, hostName) {
    const id = crypto.randomUUID();
    const inbox = mac.createInbox();
    let chain = Promise.resolve(), queued = 0;
    function send(frame) {
      if (!frame && queued > 0) return;
      queued++;
      chain = chain.then(async () => {
        if (!inbox.open) return;
        const reply = await runtime.sendNativeMessage(hostName, { v: 1, c: id, ...(frame ? { f: frame } : {}) });
        if (!inbox.open || reply?.c !== id || reply.v !== 1) { inbox.close(); return; }
        return inbox.deliver(mac.framesFor(reply, id));
      }).catch(inbox.close).finally(() => { queued--; });
    }
    return {
      id,
      ...inbox.events,
      postMessage(value) { if (!inbox.open) throw new Error("disconnected"); send(JSON.stringify(value)); },
      refresh() { if (inbox.open) send(); },
      disconnect() { inbox.cancel(); },
    };
  }
  globalThis.SolstoneSafariPort = { ...mac, connect, ios: true };
})();

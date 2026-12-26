// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

(function () {
  "use strict";

  function isSafari(runtime) {
    try {
      return String(runtime?.getURL?.("") || "").startsWith("safari-web-extension://");
    } catch (_e) {
      return false;
    }
  }

  function brand(runtime = globalThis.chrome?.runtime) {
    if (isSafari(runtime)) return "safari";
    const ua = globalThis.navigator?.userAgent || "";
    if (ua.includes("Firefox/")) return "firefox";
    if (ua.includes("Edg/")) return "edge";
    return "chrome";
  }

  function isIPad() {
    const nav = globalThis.navigator;
    return /iPad/.test(nav?.userAgent) || (nav?.platform === "MacIntel" && nav.maxTouchPoints > 1);
  }

  function place() {
    if (isIPad()) return "this ipad";
    if (/iPhone|iPod/.test(globalThis.navigator?.userAgent)) return "this iphone";
    return "this computer";
  }

  const isIOS = () => place() !== "this computer";
  const standingAuthority = () => globalThis.SolstoneSafariPort?.ios === true;
  globalThis.SolstoneEnv = { isSafari, brand, place, isIOS, isIPad, isMobile: isIOS, standingAuthority };
})();

// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

(function () {
  "use strict";

  function firstRun(status) {
    const C = globalThis.SolstoneCopy;
    return {
      kinship: C ? C.WARM_CARD : [],
      body: C ? C.DISCLOSURE_BODY : "",
    };
  }

  function renderInto(element, text) {
    if (!element || typeof document === "undefined") return;
    element.replaceChildren();
    let list = null;
    for (const line of String(text || "").split("\n")) {
      if (!line) {
        list = null;
      } else if (line.startsWith("- ")) {
        if (!list) {
          list = document.createElement("ul");
          element.append(list);
        }
        const item = document.createElement("li");
        item.textContent = line.slice(2);
        list.append(item);
      } else {
        list = null;
        const paragraph = document.createElement("p");
        paragraph.textContent = line;
        element.append(paragraph);
      }
    }
  }

  globalThis.SolstoneDisclosure = { firstRun, renderInto };
})();

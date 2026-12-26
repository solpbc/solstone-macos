// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc
(() => {
  "use strict";
  const api = globalThis.SolstoneI18nBundles.browser;
  const contracts = globalThis.SolstoneI18nContracts;
  const SOURCE_LOCALE = "en-US";
  const PROBE_ID = "browser.options.remove";
  const ES_419_REGIONS = new Set([
    "AR", "BO", "BR", "BZ", "CL", "CO", "CR", "CU", "DO", "EC", "GT",
    "HN", "MX", "NI", "PA", "PE", "PR", "PY", "SV", "US", "UY", "VE",
  ]);
  const SIBLING_LOCALES = { es: "es-419", "es-es": "es-419" };
  function hasPackagedLocale(tag) {
    try {
      api.render(tag, PROBE_ID, [], { useIsolating: false });
      return true;
    } catch {
      return false;
    }
  }
  function parseLocale(raw) {
    const normalized = String(raw).trim().replace(/_/g, "-");
    if (!normalized || normalized === "*") return null;
    try {
      return new Intl.Locale(normalized);
    } catch {
      return null;
    }
  }
  function resolveLocale() {
    const rawCandidates = [];
    if (typeof globalThis.SOLSTONE_LOCALE === "string" && globalThis.SOLSTONE_LOCALE.trim()) {
      rawCandidates.push(globalThis.SOLSTONE_LOCALE);
    }
    const primaryPreference = globalThis.navigator?.languages?.[0] || globalThis.navigator?.language;
    try {
      const ui = globalThis.chrome?.i18n?.getUILanguage?.();
      // Chromium has no Burmese UI pack and can report English in a Burmese profile.
      if (parseLocale(ui)?.language === "en" && parseLocale(primaryPreference)?.language === "my") {
        rawCandidates.push(primaryPreference);
      }
      if (typeof ui === "string" && ui.trim()) rawCandidates.push(ui);
    } catch {}
    if (typeof navigator !== "undefined") {
      if (Array.isArray(navigator.languages)) rawCandidates.push(...navigator.languages);
      if (typeof navigator.language === "string") rawCandidates.push(navigator.language);
    }
    let blockBareZh = false;
    for (const raw of rawCandidates) {
      const tag = String(raw).trim().replace(/_/g, "-");
      if (!tag) continue;
      if (hasPackagedLocale(tag)) return tag;
      const loc = parseLocale(tag);
      if (!loc) continue;
      if (hasPackagedLocale(loc.baseName)) return loc.baseName;
      const lang = loc.language;
      if (lang === "zh" && !loc.script && !loc.region && blockBareZh) continue;
      const max = loc.maximize();
      if (lang === "zh") {
        if (max.script === "Hans") {
          if (hasPackagedLocale("zh-Hans")) return "zh-Hans";
          if (hasPackagedLocale("zh")) return "zh";
          continue;
        }
        if (max.script === "Hant" && hasPackagedLocale("zh-Hant")) return "zh-Hant";
        blockBareZh = true;
        continue;
      }
      if (loc.script && loc.region) {
        const full = `${lang}-${loc.script}-${loc.region}`;
        if (hasPackagedLocale(full)) return full;
      }
      if (loc.region) {
        const reg = `${lang}-${loc.region}`;
        if (hasPackagedLocale(reg)) return reg;
      }
      if (lang === "es" && max.script === "Latn" && loc.region && ES_419_REGIONS.has(loc.region) && hasPackagedLocale("es-419")) {
        return "es-419";
      }
      if (loc.script) {
        const scr = `${lang}-${loc.script}`;
        if (hasPackagedLocale(scr)) return scr;
      }
      if (lang === "en" && max.script === "Latn") {
        if (hasPackagedLocale(SOURCE_LOCALE)) return SOURCE_LOCALE;
        if (hasPackagedLocale("en")) return "en";
      }
      if (hasPackagedLocale(lang)) {
        const bareMax = parseLocale(lang)?.maximize();
        if (bareMax && bareMax.script === max.script) return lang;
      }
      // Brazilian Portuguese is the only Portuguese we ship, so every
      // Latin-script Portuguese preference reads it.
      if (lang === "pt" && max.script === "Latn" && hasPackagedLocale("pt-BR")) return "pt-BR";
      if (!loc.script || loc.script === "Latn") {
        const sibling = SIBLING_LOCALES[loc.baseName.toLowerCase()];
        if (sibling && hasPackagedLocale(sibling)) return sibling;
      }
    }
    return SOURCE_LOCALE;
  }
  const locale = resolveLocale();
  // Korean joins its endings and units to the word before them ("5개월"), and Chrome
  // starts a new line at an isolation mark, which splits that word. Text with
  // right-to-left letters keeps the marks, to keep its order.
  function joinKorean(text) {
    return /[\u0590-\u08ff\ufb1d-\ufdcf\ufdf0-\ufdff\ufe70-\ufefc]/.test(text) ? text : text.replace(/[\u2068\u2069]/g, "");
  }
  function t(id, input = {}) {
    const args = { ...input };
    const selector = contracts[id]?.selector?.name;
    if (selector === "place" && typeof args.place === "string") args.place = args.place.replace(/^this /, "");
    if (selector === "browser" && typeof args.browser === "string") args.browser = args.browser.toLowerCase();
    const text = api.render(locale, id, Object.entries(args), { useIsolating: locale !== SOURCE_LOCALE });
    return locale === "ko" ? joinKorean(text) : text;
  }
  function localize(root = document) {
    if (locale !== SOURCE_LOCALE && root?.documentElement) root.documentElement.lang = locale;
    for (const element of root.querySelectorAll("[data-i18n]")) element.textContent = t(element.dataset.i18n, JSON.parse(element.getAttribute("data-i18n-args") || "{}"));
    for (const attribute of ["aria-label", "title", "placeholder"]) {
      for (const element of root.querySelectorAll(`[data-i18n-${attribute}]`)) element.setAttribute(attribute, t(element.getAttribute(`data-i18n-${attribute}`)));
    }
  }
  globalThis.SolstoneI18n = Object.freeze({ t, localize, locale, ids: Object.freeze(Object.keys(contracts)) });
  if (typeof document !== "undefined") localize();
})();

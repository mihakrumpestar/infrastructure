(() => {
  const excluded = [
    "script", "style", "noscript", "template", "pre", "code", "kbd", "samp",
    "input", "textarea", "select", "button", "option", "datalist", "output",
    "[role=textbox]", "[role=combobox]", "[role=button]", "[contenteditable]",
    "[hidden]", "[inert]", "[aria-hidden=true i]", "[translate=no i]", ".notranslate",
  ].join(",");
  const originals = new WeakMap();
  const pending = new Set();
  let generation = 0;
  let enabled = true;
  let busy = false;
  let language;
  let state;

  function status(next) {
    if (state === next) return;
    state = next;
    chrome.runtime.sendMessage({ type: "status", state }).catch(() => {});
  }

  function eligible(node) {
    const parent = node.parentElement;
    return parent && document.body?.contains(node) && /\p{L}/u.test(node.data)
      && !parent.isContentEditable && !parent.closest(excluded)
      && parent.checkVisibility({ visibilityProperty: true, opacityProperty: true });
  }

  function* textNodes(root) {
    if (root.nodeType === Node.TEXT_NODE) yield root;
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) yield walker.currentNode;
  }

  function collect(root) {
    for (const node of textNodes(root)) {
      if (originals.get(node)?.translated === node.data) continue;
      originals.delete(node);
      if (eligible(node)) pending.add(node);
    }
  }

  function primary(tag) {
    const code = tag?.toLowerCase().split(/[-_]/)[0];
    return /^[a-z]{2,3}$/.test(code) && code !== "und" && code !== "zxx" ? code : null;
  }

  async function detect() {
    let sample = "";
    for (const node of pending) {
      sample += node.data.slice(0, 8000 - sample.length) + "\n";
      if (sample.length >= 8000) break;
    }
    const result = await chrome.i18n.detectLanguage(sample).catch(() => null);
    return (result?.isReliable && primary(result.languages[0]?.language))
      || primary(document.documentElement.lang);
  }

  // Keep separators outside the translator, including around long runs of text.
  function* chunks({ source, length }) {
    const word = /\S/g;
    while (word.exec(source)) {
      const start = word.lastIndex - 1;
      let end = Math.min(start + 1500, length);
      if (end < length) {
        const boundary = source.slice(start, end + 1).search(/\s+\S*$/);
        if (boundary > 0) end = start + boundary;
        else if (source.codePointAt(end - 1) > 0xffff) end--;
      }
      yield [start, end];
      word.lastIndex = end;
    }
  }

  async function translate(run) {
    const batch = [];
    async function flush() {
      const texts = batch.map(({ item, start, end }) => item.source.slice(start, end));
      const reply = await chrome.runtime.sendMessage({ type: "translate", texts });
      if (run !== generation) return;
      const values = reply?.translations;
      if (!Array.isArray(values) || values.length !== batch.length
        || values.some(value => typeof value !== "string" || !value.trim())) {
        throw new Error(reply?.error || "Invalid translation");
      }
      batch.forEach(({ item, start, end }, i) => {
        const { node, source } = item;
        item.output += source.slice(item.offset, start) + values[i].trim();
        item.offset = end;
        if (end < item.length || node.data !== source || !eligible(node)) return;
        const translated = item.output + source.slice(end);
        originals.set(node, { source, translated });
        node.data = translated;
      });
      batch.length = 0;
    }

    for (const node of [...pending]) {
      if (run !== generation) return;
      pending.delete(node);
      if (originals.get(node)?.translated === node.data || !eligible(node)) continue;
      const source = node.data;
      const item = { node, source, length: source.trimEnd().length, output: "", offset: 0 };
      for (const [start, end] of chunks(item)) {
        batch.push({ item, start, end });
        if (batch.length === 24) {
          await flush();
          if (run !== generation) return;
        }
      }
    }
    if (batch.length) await flush();
  }

  async function drain() {
    if (busy || !enabled) return;
    busy = true;
    const run = generation;
    try {
      if (!language && pending.size) {
        if (state === "skipped" && document.body) collect(document.body);
        const detected = await detect();
        if (run !== generation) return;
        language = detected;
      }
      if (!language || language === "en" || language === "sl") {
        if (language) observer.disconnect();
        pending.clear();
        status("skipped");
        return;
      }
      while (pending.size && run === generation) {
        status("translating");
        await translate(run);
      }
      if (run === generation) status("translated");
    } catch {
      if (run === generation) {
        observer.disconnect();
        pending.clear();
        status("error");
      }
    } finally {
      if (run === generation) busy = false;
    }
  }

  const observer = new MutationObserver(records => {
    for (const record of records) {
      if (record.type === "characterData") collect(record.target);
      else for (const node of record.addedNodes) collect(node);
    }
    if (pending.size) drain();
  });

  function start() {
    observer.observe(document, { subtree: true, childList: true, characterData: true });
    if (document.body) collect(document.body);
    drain();
  }

  chrome.runtime.onMessage.addListener(message => {
    if (message !== "toggle") return;
    generation++;
    busy = false;
    if (state === "skipped" || state === "error") {
      // Only a deliberate click overrides the automatic language check.
      language = "manual";
      enabled = true;
      return start();
    }
    enabled = !enabled;
    if (enabled) return start();
    observer.disconnect();
    pending.clear();
    for (const node of textNodes(document)) {
      const saved = originals.get(node);
      if (saved && node.data === saved.translated) node.data = saved.source;
      originals.delete(node);
    }
    status("original");
  });

  start();
})();

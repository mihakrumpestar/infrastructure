(() => {
  const s = globalThis.dragScrollSettings;
  const enabled = [s.scroll_button_left, s.scroll_button_middle, s.scroll_button_right];
  const scale = (s.reverse ? -1 : 1) * s.simple_ratio_multiplier;
  let drag;
  let frame;
  let released;

  // A caret can snap to nearby text even when the pointer is over padding.
  function overText(x, y) {
    const range = document.caretRangeFromPoint(x, y);
    if (range?.startContainer.nodeType !== Node.TEXT_NODE) return false;
    const text = range.startContainer;
    const offset = range.startOffset;
    range.setStart(text, Math.max(0, offset - 1));
    range.setEnd(text, Math.min(text.length, offset + 1));
    return [...range.getClientRects()].some(
      r => x >= r.left && x < r.right && y >= r.top && y < r.bottom,
    );
  }

  function targets(path) {
    const root = document.scrollingElement;
    const panels = [];
    for (const el of path) {
      if (el === root) break;
      const style = getComputedStyle(el);
      const x = /^(auto|scroll|overlay)$/.test(style.overflowX) && el.scrollWidth > el.clientWidth;
      const y = /^(auto|scroll|overlay)$/.test(style.overflowY) && el.scrollHeight > el.clientHeight;
      if (x || y) panels.push({
        el, x, y,
        chainX: style.overscrollBehaviorX === "auto",
        chainY: style.overscrollBehaviorY === "auto",
      });
    }
    if (root) panels.push({ el: root, x: true, y: true });
    return panels;
  }

  function scroll(panels, dx, dy) {
    let moved = false;
    for (const { el, x, y, chainX, chainY } of panels) {
      if (!dx && !dy) break;
      const left = el.scrollLeft;
      const top = el.scrollTop;
      el.scrollBy({ left: x ? dx : 0, top: y ? dy : 0, behavior: "instant" });
      const mx = el.scrollLeft - left;
      const my = el.scrollTop - top;
      moved ||= !!(mx || my);
      // Only hand off an axis at its boundary, not on rounding errors.
      if (x && (mx || !chainX)) dx = 0;
      if (y && (my || !chainY)) dy = 0;
    }
    return moved;
  }

  function coast({ panels, samples }) {
    const first = samples[0];
    const last = samples.at(-1);
    const elapsed = Math.max(16, last.time - first.time);
    const vx = (last.x - first.x) / elapsed;
    const vy = (last.y - first.y) / elapsed;
    const duration = Math.hypot(vx, vy) * s.DURATION_MULTIPLIER + s.DURATION_PLUS;
    const start = performance.now();
    let previous = 0;
    function tick(now) {
      if (now <= start) {
        frame = requestAnimationFrame(tick);
        return;
      }
      const t = Math.min(1, (now - start) / duration);
      // Integrate a quadratic velocity falloff independently of refresh rate.
      const distance = duration * (1 - (1 - t) ** 3) / 3;
      const delta = distance - previous;
      previous = distance;
      if (scroll(panels, vx * delta, vy * delta) && t < 1) frame = requestAnimationFrame(tick);
    }
    if (duration > 0) frame = requestAnimationFrame(tick);
  }

  function stop() {
    cancelAnimationFrame(frame);
    drag = released = null;
  }

  // Chromium lists ancestor origins from the immediate parent to the top page.
  const origins = location.ancestorOrigins;
  const topOrigin = origins[origins.length - 1];
  const host = topOrigin && topOrigin !== "null" ? new URL(topOrigin).hostname : location.hostname;
  const key = `disabled:${host}`;
  let disabled = true;

  function applyStatus(value) {
    disabled = !!value;
    if (disabled) stop();
    if (window === window.top) chrome.runtime.sendMessage({ type: "status", disabled });
  }

  async function loadStatus() {
    const stored = await chrome.storage.local.get(key);
    applyStatus(stored[key]);
  }

  if (window === window.top) {
    chrome.runtime.onMessage.addListener(message => {
      if (message !== "toggle") return;
      if (disabled) chrome.storage.local.remove(key);
      else chrome.storage.local.set({ [key]: true });
    });
  }
  chrome.storage.local.onChanged.addListener(changes => {
    if (changes[key]) applyStatus(changes[key].newValue);
  });
  window.addEventListener("pageshow", e => {
    if (e.persisted) loadStatus();
  });
  loadStatus();

  window.addEventListener("mousedown", e => {
    if (disabled) return;
    stop();
    if (!enabled[e.button] || (s.DISABLE_CTRL && e.ctrlKey) ||
        (s.DISABLE_SHIFT && e.shiftKey) || (s.DISABLE_ALT && e.altKey)) return;
    const path = e.composedPath().filter(el => el instanceof Element);
    if (path.some(el => el.matches("input,button,select,option,label,summary,video,audio,[role=button],[draggable=true]") ||
        (!s.SCROLL_ON_LINKS && el.matches("a[href],[role=link]")) ||
        (!s.SCROLL_ON_TEXTAREA && el.matches("textarea")) ||
        (!s.SCROLL_ON_EDITABLE_HTML && el.isContentEditable))) return;
    if (!s.SCROLL_ON_TEXT && overText(e.clientX, e.clientY)) return;
    if (e.button === 1 && !s.PASTE_WITH_MIDDLE) e.preventDefault();
    drag = {
      button: e.button, path, x: e.clientX, y: e.clientY,
      samples: [{ x: 0, y: 0, time: e.timeStamp }],
    };
  }, true);

  window.addEventListener("mousemove", e => {
    if (!drag) return;
    if (!(e.buttons & [1, 4, 2][drag.button])) return stop();
    const x = e.clientX - drag.x;
    const y = e.clientY - drag.y;
    if (!drag.panels) {
      if (Math.hypot(x, y) < s.MOVING_DETECTION) return;
      drag.panels = targets(drag.path);
      if (s.AXIS_LOCK) drag.axis = Math.abs(x) > Math.abs(y) ? "x" : "y";
    }
    e.preventDefault();
    e.stopImmediatePropagation();
    const sample = {
      x: drag.axis === "y" ? 0 : x * scale,
      y: drag.axis === "x" ? 0 : y * scale,
      time: e.timeStamp,
    };
    const last = drag.samples.at(-1);
    scroll(drag.panels, sample.x - last.x, sample.y - last.y);
    if (sample.time - last.time > s.MOMENTUM_STOP_DETECTION) {
      drag.samples = [{ ...last, time: sample.time - s.MOMENTUM_STOP_DETECTION }];
    }
    drag.samples.push(sample);
    if (drag.samples.length > s.TREND_MOMENTUM_WINDOW) drag.samples.shift();
  }, true);

  window.addEventListener("mouseup", e => {
    if (e.button !== drag?.button) return;
    const finished = drag;
    drag = null;
    if (!finished.panels) return;
    released = { button: e.button, until: e.timeStamp + s.CONTEXT_MENU_UNBLOCK_DELAY };
    if (s.MOMENTUM && e.timeStamp - finished.samples.at(-1).time < s.MOMENTUM_STOP_DETECTION) {
      coast(finished);
    }
  }, true);

  for (const type of ["click", "auxclick", "contextmenu"]) {
    window.addEventListener(type, e => {
      if ((drag?.panels && drag.button === e.button) ||
          (released?.button === e.button && e.timeStamp <= released.until)) {
        e.preventDefault();
        e.stopImmediatePropagation();
      }
    }, true);
  }
  for (const type of ["dragstart", "selectstart"]) {
    window.addEventListener(type, e => {
      if (drag) e.preventDefault();
    }, true);
  }
  for (const type of ["blur", "pagehide", "wheel", "keydown", "touchstart"]) {
    window.addEventListener(type, stop, { passive: true });
  }
})();

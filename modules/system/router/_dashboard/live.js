const $ = id => document.getElementById(id);
const time = {hour: "2-digit", minute: "2-digit", second: "2-digit", hourCycle: "h23"};
const date = new Intl.DateTimeFormat(undefined, {...time, month: "short", day: "numeric"});
const clock = new Intl.DateTimeFormat(undefined, {...time, fractionalSecondDigits: 3});
const main = document.querySelector("main"), ranges = [...$("windows").querySelectorAll("a")];
let timer, stream;

function filter(table) {
  const key = table.dataset.filter, input = $(`${key}-filter`), query = input.value.trim().toLowerCase();
  const rows = table.querySelectorAll("[data-item]");
  input.hidden = !rows.length && !input.value && document.activeElement !== input;
  for (const row of rows) row.hidden = query !== "" && !row.textContent.toLowerCase().includes(query);
  const hits = table.querySelectorAll("[data-item]:not([hidden])").length;
  table.tFoot.hidden = !rows.length || hits > 0;
  $(`${key}-count`).textContent = !rows.length ? "" : query ? `${hits} / ${rows.length}` : rows.length;
}
for (const input of document.querySelectorAll("input")) input.oninput = () => filter($(input.getAttribute("aria-controls")));

// Keep the focus target and cursor outside the live fragment. Hover follows
// the pointer; keyboard navigation holds the chosen sample as time advances.
function inspector(chart) {
  const cursor = chart.querySelector(".cursor"), label = cursor.querySelector(".readout");
  const guide = cursor.querySelector("line"), dot = cursor.querySelector("circle");
  let samples, index, aim;
  chart.setAttribute("role", "slider");
  chart.setAttribute("aria-valuemin", "0");

  function show(i) {
    if (!samples.length) return;
    index = Math.max(0, Math.min(i, samples.length - 1));
    const point = samples[index], x = point.cx.baseVal.value / 6, y = point.cy.baseVal.value / 1.6;
    for (const key of ["x1", "x2"]) guide.setAttribute(key, `${x}%`);
    dot.setAttribute("cx", `${x}%`);
    dot.setAttribute("cy", `${y}%`);
    label.classList.toggle("left", x > 50);
    label.classList.toggle("below", y < 50);
    label.textContent = `${clock.format(Date.parse(point.dataset.time))}\n${point.dataset.rate}`;
    chart.setAttribute("aria-valuenow", index);
    chart.setAttribute("aria-valuetext", label.textContent);
    cursor.hidden = false;
  }
  function nearest() {
    let best = 0;
    for (const [i, point] of samples.entries()) {
      if (Math.abs(point.cx.baseVal.value - aim) < Math.abs(samples[best].cx.baseVal.value - aim)) best = i;
    }
    show(best);
  }
  function hide() {
    aim = undefined;
    cursor.hidden = true;
  }
  chart.onpointerdown = chart.onpointermove = event => {
    const bounds = chart.getBoundingClientRect();
    aim = (event.clientX - bounds.left) * 600 / bounds.width;
    nearest();
  };
  chart.onpointerleave = event => { if (event.pointerType !== "touch") hide(); };
  chart.onfocus = () => { if (cursor.hidden) show(samples.length - 1); };
  chart.onblur = hide;
  chart.onkeydown = event => {
    if (event.key === "Escape") return hide();
    const next = {ArrowLeft: index - 1, ArrowDown: index - 1, ArrowRight: index + 1,
      ArrowUp: index + 1, Home: 0, End: samples.length - 1}[event.key];
    if (next === undefined) return;
    event.preventDefault();
    aim = undefined;
    show(next);
  };
  return () => {
    const pinned = samples?.[index]?.dataset.time;
    samples = [...chart.querySelectorAll(".samples circle")];
    chart.tabIndex = samples.length ? 0 : -1;
    chart.setAttribute("aria-valuemax", Math.max(0, samples.length - 1));
    if (!samples.length) hide();
    if (cursor.hidden) {
      index = Math.max(0, samples.length - 1);
      chart.setAttribute("aria-valuenow", index);
      chart.setAttribute("aria-valuetext", samples[index]?.dataset.rate ?? "No samples yet");
    } else if (aim !== undefined) nearest();
    else show(samples.findIndex(point => point.dataset.time >= pinned));
  };
}
const inspectors = [...document.querySelectorAll(".timeline")].map(inspector);

function connection(label, message = "") {
  $("connection").textContent = label;
  $("connection").className = message ? "state warn" : "state good";
  $("notice").hidden = !message;
  if ($("message").textContent !== message) $("message").textContent = message;
}
function update(root, timestamp) {
  for (const t of root.querySelectorAll("time")) t.textContent = date.format(Date.parse(t.dateTime));
  for (const n of root.querySelectorAll("data")) n.textContent = BigInt(n.value).toLocaleString();
  for (const table of root.querySelectorAll("[data-filter]")) filter(table);
  for (const part of root.querySelectorAll("[data-live]")) {
    const old = $(part.id);
    if (!old.isEqualNode(part)) old.replaceWith(part);
  }
  for (const refresh of inspectors) refresh();
  clearTimeout(timer);
  timer = setTimeout(() => connection("Stale", main.hidden ? "Waiting for router status." : "No new snapshots. Showing last known values."), 5000);
  if (!timestamp) return;
  main.hidden = false;
  const age = Date.now() / 1000 - timestamp;
  if (age > 15) connection("Stale", "Snapshot is over 15 seconds old. Showing last known values.");
  else if (age < -15) connection("Clock skew", "Snapshot is in the future. Check the router and device clocks.");
  else connection("Live");
}
$("local-time").hidden = false;
update(document, Number($("updated").dataset.timestamp));

function subscribe() {
  const id = new URLSearchParams(location.search).get("window");
  const choice = ranges.find(link => link.dataset.window === id) ?? ranges[0];
  const url = `/events${choice.search}`;
  if (stream && new URL(stream.url).search === choice.search && stream.readyState !== EventSource.CLOSED) return;
  stream?.close();
  const source = stream = new EventSource(url);
  source.onerror = () => {
    if (source !== stream) return;
    clearTimeout(timer);
    if (source.readyState === EventSource.CLOSED) {
      main.hidden = true;
      connection("Stream closed", "Reload to reconnect or sign in.");
    } else connection("Reconnecting", main.hidden ? "Waiting for router status." : "Updates interrupted. Showing last known values.");
  };
  source.onmessage = event => {
    if (source !== stream) return;
    try {
      const { timestamp, html, window } = JSON.parse(event.data), next = document.createElement("template");
      if (window !== choice.dataset.window || !Number.isFinite(timestamp)) throw new Error();
      next.innerHTML = html;
      if (!next.content.querySelector("#node")?.textContent) throw new Error();
      update(next.content, timestamp);
      for (const link of ranges) link.removeAttribute("aria-current");
      choice.setAttribute("aria-current", "true");
    } catch { connection("Data error", "Invalid snapshot. Waiting for the next update."); }
  };
}
for (const link of ranges) link.onclick = event => {
  if (event.button || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
  event.preventDefault();
  if (link.search !== location.search) history.pushState(null, "", link.search + location.hash);
  subscribe();
};
addEventListener("popstate", subscribe);
subscribe();

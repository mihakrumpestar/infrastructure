importScripts("settings.js");

const { intervalMinutes } = globalThis.tabBackupSettings;
const alarmName = "tab-backup";
const storage = chrome.storage.local;

async function ensureAlarm() {
  const alarm = await chrome.alarms.get(alarmName);
  if (alarm?.periodInMinutes !== intervalMinutes) {
    await chrome.alarms.create(alarmName, { periodInMinutes: intervalMinutes });
  }
}

async function capture() {
  const windows = [];
  let skipped = 0;
  const open = await chrome.windows.getAll({ populate: true, windowTypes: ["normal"] });
  for (const win of open) {
    if (win.incognito || !win.tabs?.length) continue;
    const candidates = win.tabs.filter(tab => !tab.incognito);
    const tabs = candidates
      .sort((a, b) => a.index - b.index)
      .map(tab => ({
        url: tab.pendingUrl || tab.url,
        title: tab.pendingUrl ? "" : tab.title ?? "",
        active: tab.active,
        pinned: tab.pinned,
        groupId: tab.groupId,
      }))
      .filter(canOpen);
    skipped += candidates.length - tabs.length;
    if (!tabs.length) continue;
    const groupIds = new Set(tabs.map(tab => tab.groupId));
    const groups = (await chrome.tabGroups.query({ windowId: win.id }))
      .filter(group => groupIds.has(group.id))
      .map(({ id, title = "", color, collapsed }) => ({ id, title, color, collapsed }));
    windows.push({ tabs, groups });
  }
  if (!windows.length) throw new Error("No eligible non-private HTTP or HTTPS tabs to back up.");
  const snapshot = { version: 1, createdAt: Date.now(), windows };
  validate(snapshot);
  return { snapshot, skipped };
}

function validate(snapshot) {
  const invalid = new Error("Invalid or unsupported Helium tab backup.");
  if (snapshot?.version !== 1 || !Number.isSafeInteger(snapshot.createdAt) ||
      !Array.isArray(snapshot.windows) || !snapshot.windows.length) throw invalid;
  const colors = Object.values(chrome.tabGroups.Color);
  for (const win of snapshot.windows) {
    if (!Array.isArray(win?.tabs) || !win.tabs.length || !Array.isArray(win.groups)) throw invalid;
    const ids = new Set();
    for (const group of win.groups) {
      if (!Number.isSafeInteger(group?.id) || group.id < 0 || ids.has(group.id) ||
          !colors.includes(group.color) || typeof group.title !== "string" ||
          typeof group.collapsed !== "boolean") throw invalid;
      ids.add(group.id);
    }
    for (const tab of win.tabs) {
      if (typeof tab?.url !== "string" || !URL.canParse(tab.url) ||
          typeof tab.title !== "string" || typeof tab.active !== "boolean" ||
          typeof tab.pinned !== "boolean" ||
          (tab.groupId !== -1 && (!ids.has(tab.groupId) || tab.pinned))) throw invalid;
    }
  }
}

function canOpen(tab) {
  if (!/^https?:\/\//i.test(tab.url) || !URL.canParse(tab.url)) return false;
  const url = new URL(tab.url);
  return !url.username && !url.password;
}

async function restore(snapshot) {
  validate(snapshot);
  let skipped = 0;
  const windows = snapshot.windows.map(({ tabs, groups }) => {
    const safe = tabs.filter(canOpen);
    skipped += tabs.length - safe.length;
    return { tabs: safe, groups };
  });
  let tabCount = 0;
  let windowCount = 0;
  let failed = false;
  for (const { tabs, groups } of windows) {
    if (!tabs.length) continue;
    // Helium mirrors existing pins into every new window. Never assume that
    // the first tab is ours, or pinning it may duplicate a pin in every window.
    const first = tabs.find(tab => !tab.pinned);
    const initialUrl = first?.url ?? "about:blank";
    let win;
    let initial;
    let pins;
    try {
      win = await chrome.windows.create({ url: initialUrl, focused: false });
      windowCount++;
      const current = await chrome.tabs.query({ windowId: win.id });
      initial = current.find(tab => !tab.pinned);
      pins = current.filter(tab => tab.pinned);
    } catch {
      failed = true;
      skipped += tabs.length;
      continue;
    }
    const members = new Map();
    let active;
    let restored = 0;
    for (const tab of tabs) {
      try {
        let opened;
        if (tab.pinned) {
          const match = pins.findIndex(pin => (pin.pendingUrl || pin.url) === tab.url);
          if (match !== -1) [opened] = pins.splice(match, 1);
        } else if (tab === first) {
          opened = initial;
        }
        opened ??= await chrome.tabs.create({
          windowId: win.id, url: tab.url, pinned: tab.pinned, active: false,
        });
        restored++;
        tabCount++;
        if (tab.active) active = opened.id;
        if (tab.groupId !== -1) {
          if (!members.has(tab.groupId)) members.set(tab.groupId, []);
          members.get(tab.groupId).push(opened.id);
        }
      } catch {
        failed = true;
        skipped++;
      }
    }
    if (!first && restored && initial) {
      try {
        const stub = await chrome.tabs.get(initial.id);
        if (stub.windowId === win.id && !stub.pinned && (stub.pendingUrl || stub.url) === "about:blank") {
          await chrome.tabs.remove(stub.id);
        }
      } catch {
        failed = true;
      }
    }
    if (active !== undefined) {
      try {
        await chrome.tabs.update(active, { active: true });
      } catch {
        failed = true;
      }
    }
    for (const { id, title, color, collapsed } of groups) {
      if (!members.has(id)) continue;
      try {
        const groupId = await chrome.tabs.group({
          createProperties: { windowId: win.id }, tabIds: members.get(id),
        });
        await chrome.tabGroups.update(groupId, { title, color, collapsed });
      } catch {
        failed = true;
      }
    }
  }
  const result = { tabCount, windowCount, skipped };
  if (failed) return {
    ...result, ok: false,
    error: `Restore incomplete: ${tabCount} tabs opened, ${skipped} skipped. Some tabs or settings could not be restored.`,
  };
  if (!tabCount) return { ...result, ok: false, error: "No eligible HTTP or HTTPS tabs to restore." };
  return { ...result, ok: true };
}

async function status() {
  const { last, error } = await storage.get(["last", "error"]);
  return { ok: !error, ...last, ...(error && { error }) };
}

async function backup() {
  try {
    const { snapshot, skipped } = await capture();
    const reply = await chrome.runtime.sendNativeMessage("org.helium.tab_backups", snapshot);
    if (reply?.ok !== true || typeof reply.filename !== "string" || !reply.filename) {
      throw new Error(reply?.error || "The backup host did not confirm the write.");
    }
    const last = {
      filename: reply.filename,
      lastBackup: Date.now(),
      skipped,
      windowCount: snapshot.windows.length,
      tabCount: snapshot.windows.reduce((sum, win) => sum + win.tabs.length, 0),
    };
    await storage.set({ last, error: null });
    return { ok: true, ...last };
  } catch (error) {
    await storage.set({ error: error.message });
    return status();
  }
}

let busy = false;
async function handle({ type, snapshot }) {
  if (type === "status") return status();
  if (busy) return { ok: false, error: "Another backup or restore is running." };
  busy = true;
  try {
    if (type === "backup") return await backup();
    if (type === "restore") return await restore(snapshot);
    throw new Error("Unknown request.");
  } finally {
    busy = false;
  }
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  handle(message).then(reply, error => reply({ ok: false, error: error.message }));
  return true;
});
chrome.alarms.onAlarm.addListener(alarm => {
  if (alarm.name === alarmName) handle({ type: "backup" }).catch(console.error);
});
chrome.runtime.onInstalled.addListener(ensureAlarm);
chrome.runtime.onStartup.addListener(ensureAlarm);
ensureAlarm().catch(console.error);

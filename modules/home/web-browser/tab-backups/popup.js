const latest = document.querySelector("#latest");
const backup = document.querySelector("#backup");
const choose = document.querySelector("#choose");
const file = document.querySelector("#file");
const confirmation = document.querySelector("#confirmation");
const filename = document.querySelector("#filename");
const counts = document.querySelector("#counts");
const cancel = document.querySelector("#cancel");
const restore = document.querySelector("#restore");
const result = document.querySelector("#result");
let snapshot;

function showLatest({ lastBackup, filename }) {
  latest.textContent = lastBackup != null
    ? `Last backup: ${new Date(lastBackup).toLocaleString()}`
    : filename ? "Last backup" : "No backups yet";
  if (filename) latest.append(` · ${filename}`);
}

function summary({ tabCount, windowCount, skipped }) {
  return [
    tabCount != null && `${tabCount} tab${tabCount === 1 ? "" : "s"}`,
    windowCount != null && `${windowCount} window${windowCount === 1 ? "" : "s"}`,
    skipped && `${skipped} skipped`,
  ].filter(Boolean).join(" · ");
}

async function send(message) {
  const reply = await chrome.runtime.sendMessage(message);
  if (!reply?.ok) throw new Error(reply?.error || "No response from Tab backups.");
  return reply;
}

async function run(progress, action) {
  const buttons = document.querySelectorAll("button");
  for (const button of buttons) button.disabled = true;
  result.classList.remove("error");
  result.textContent = progress;
  try {
    await action();
  } catch (error) {
    result.classList.add("error");
    result.textContent = error.message.replace(/\b[a-z][\w+.-]*:\/\/\S+/gi, "[URL]");
  } finally {
    for (const button of buttons) button.disabled = false;
    backup.disabled = !confirmation.hidden;
    if (!confirmation.hidden) cancel.focus();
  }
}

backup.onclick = () => run("Backing up tabs…", async () => {
  const reply = await send({ type: "backup" });
  if (reply.lastBackup != null || reply.filename) showLatest(reply);
  else latest.textContent = "Last backup: just now";
  result.textContent = `Backup complete. ${summary(reply)}`;
});

choose.onclick = () => file.click();
file.onchange = () => run("Reading backup…", async () => {
  const selected = file.files[0];
  file.value = "";
  if (!selected) {
    result.textContent = "";
    return;
  }
  const text = await selected.text();
  try {
    snapshot = JSON.parse(text);
  } catch {
    throw new Error("This file is not valid JSON. Choose a JSON backup.");
  }
  const windows = snapshot?.windows;
  counts.textContent = Array.isArray(windows) && windows.every(w => Array.isArray(w?.tabs))
    ? summary({
        windowCount: windows.length,
        tabCount: windows.reduce((total, w) => total + w.tabs.length, 0),
      })
    : "";
  filename.textContent = selected.name;
  result.textContent = "";
  choose.hidden = true;
  confirmation.hidden = false;
});

function resetFile() {
  snapshot = undefined;
  confirmation.hidden = true;
  choose.hidden = false;
}

cancel.onclick = () => {
  resetFile();
  backup.disabled = false;
  choose.focus();
};

restore.onclick = () => run("Restoring tabs…", async () => {
  const message = { type: "restore", snapshot };
  resetFile();
  const reply = await send(message);
  result.textContent = `Restore complete. ${summary(reply)}`;
});

run("", async () => {
  try {
    showLatest(await send({ type: "status" }));
  } catch (error) {
    latest.textContent = "Last backup unavailable";
    throw error;
  }
});

const dashboard = new URL(chrome.runtime.getManifest().homepage_url).href.split("#")[0];

function onDashboard(tab) {
  return tab?.status === "complete" && !tab.pendingUrl && tab.url?.split("#")[0] === dashboard;
}

// The first HTTP response can arrive before the extension starts. A single
// delayed check covers either order, even after the worker goes idle.
function checkLater() {
  chrome.alarms.create("dashboard", { delayInMinutes: 1, persistAcrossSessions: false });
}
chrome.runtime.onExtensionLoaded.addListener(checkLater);
chrome.tabs.onUpdated.addListener((_, change, tab) => {
  if (change.status === "complete" && onDashboard(tab)) checkLater();
});

chrome.alarms.onAlarm.addListener(async () => {
  const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (!onDashboard(tab)) return;
  const main = { tabId: tab.id, frameId: 0 };
  const frame = await chrome.webNavigation.getFrame(main);
  if (!frame) return;

  // Chromium turns an empty 403 into a native error page. For a rendered
  // response, inspect only the main document's HTTP status, never its headers.
  if (!frame.errorOccurred) {
    const [page] = await chrome.scripting.executeScript({
      target: { tabId: tab.id, documentIds: [frame.documentId] },
      func: () => performance.getEntriesByType("navigation")[0]?.responseStatus,
    });
    if (page?.result !== 403) return;
  }

  // Closing the sole tab lets Cage's existing restart policy create a clean
  // profile. Don't close a replacement document or interrupt a manual reload.
  const current = await chrome.webNavigation.getFrame(main);
  if (current?.documentId === frame.documentId && onDashboard(await chrome.tabs.get(tab.id))) {
    await chrome.tabs.remove(tab.id);
  }
});

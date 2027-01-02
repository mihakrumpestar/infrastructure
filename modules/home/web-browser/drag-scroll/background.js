// Only the top frame toggles storage. No permission to read tab URLs is needed.
chrome.action.onClicked.addListener(tab => {
  chrome.tabs.sendMessage(tab.id, "toggle", { frameId: 0 }).catch(() => {
    // Browser-internal pages have no content script.
  });
});

chrome.runtime.onMessage.addListener((message, sender) => {
  if (sender.frameId !== 0 || !sender.tab || message.type !== "status") return;
  const tabId = sender.tab.id;
  const host = new URL(sender.url).hostname;
  const title = `${message.disabled ? "Enable" : "Disable"} Drag Scroll on ${host}`;
  chrome.action.setTitle({ tabId, title });
  chrome.action.setBadgeText({ tabId, text: message.disabled ? "OFF" : "" });
});

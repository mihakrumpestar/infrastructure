// One model shared by all tabs. Native messages are answered in request order.
let port;
let idle;
const pending = [];

function translate(texts, reply) {
  clearTimeout(idle);
  if (!port) {
    port = chrome.runtime.connectNative("org.helium.translate");
    port.onMessage.addListener(result => {
      pending.shift()(result);
      if (!pending.length) idle = setTimeout(() => {
        port.disconnect();
        port = null;
      }, 60000);
    });
    port.onDisconnect.addListener(() => {
      clearTimeout(idle);
      port = null;
      const error = chrome.runtime.lastError?.message || "Translator stopped";
      for (const respond of pending.splice(0)) respond({ error });
    });
  }
  pending.push(reply);
  port.postMessage({ texts });
}

const states = {
  original: ["", "Translate into English"],
  translating: ["…", "Translating locally — click to stop"],
  translated: ["EN", "Show original page"],
  skipped: ["", "Original page — click to translate"],
  error: ["!", "Local translation failed — click to retry"],
};

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (!sender.tab || sender.frameId !== 0) return;
  if (message.type === "translate") {
    translate(message.texts, reply);
    return true;
  }
  if (message.type === "status") {
    const tabId = sender.tab.id;
    const [text, title] = states[message.state];
    chrome.action.setBadgeText({ tabId, text });
    chrome.action.setTitle({ tabId, title });
  }
});

chrome.action.onClicked.addListener(tab => {
  chrome.tabs.sendMessage(tab.id, "toggle").catch(() => {
    // Internal browser pages have no content script.
  });
});

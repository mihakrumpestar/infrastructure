// node --test scripts/kiosk-recovery/retry.test.js
const assert = require("node:assert/strict");
const { test } = require("node:test");
const { readFileSync } = require("node:fs");
const { runInNewContext } = require("node:vm");

const source = readFileSync(require.resolve("./retry.js"), "utf8");
const url = "https://home-assistant.example:443/lovelace?view=home#room";
const tab = { id: 7, status: "complete", url: "https://home-assistant.example/lovelace?view=home" };

function browser({ current = tab, status = 200, native = false, replaced = false } = {}) {
  const events = {};
  const alarms = new Map();
  const closed = [];
  const event = (name) => ({ addListener: (fn) => { events[name] = fn; } });
  let reads = 0;
  const chrome = {
    runtime: { getManifest: () => ({ homepage_url: url }), onExtensionLoaded: event("start") },
    alarms: {
      create: (name, spec) => alarms.set(name, spec),
      onAlarm: event("check"),
    },
    tabs: {
      onUpdated: event("update"),
      query: async () => [current],
      get: async () => current,
      remove: async (id) => closed.push(id),
    },
    webNavigation: {
      getFrame: async ({ tabId, frameId }) => {
        assert.equal(tabId, tab.id);
        assert.equal(frameId, 0);
        return { documentId: replaced && ++reads > 1 ? "new" : "old", errorOccurred: native };
      },
    },
    scripting: {
      executeScript: async ({ target, func }) => {
        assert.equal(native, false);
        assert.equal(target.documentIds[0], "old");
        return [{ result: func() }];
      },
    },
  };
  const performance = { getEntriesByType: (type) => type === "navigation" ? [{ responseStatus: status }] : [] };
  runInNewContext(source, { chrome, URL, performance });
  return { events, alarms, closed };
}

test("startup and a completed dashboard load share one nonpersistent check", () => {
  const { events, alarms } = browser();
  events.update(tab.id, { status: "complete" }, { ...tab, url: tab.url + "&other" });
  assert.equal(alarms.size, 0);
  events.start();
  assert.equal(alarms.size, 1);
  events.update(tab.id, { status: "complete" }, tab);
  assert.equal(alarms.size, 1);
  const [alarm] = alarms.values();
  assert.equal(alarm.delayInMinutes, 1);
  assert.equal(alarm.persistAcrossSessions, false);
});

for (const [name, options, expected] of [
  ["native error page", { native: true }, [tab.id]],
  ["rendered 403", { status: 403 }, [tab.id]],
  ["recovered before the alarm", { status: 200 }, []],
  ["unrelated HTTP status", { status: 404 }, []],
  ["different document at the same URL", { status: 403, replaced: true }, []],
  ["manual reload", { native: true, current: { ...tab, pendingUrl: tab.url } }, []],
  ["another page", { native: true, current: { ...tab, url: tab.url + "&other" } }, []],
]) {
  test(name, async () => {
    const { events, closed } = browser(options);
    await events.check();
    assert.deepEqual(closed, expected);
  });
}

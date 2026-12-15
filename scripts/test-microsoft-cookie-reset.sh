#!/usr/bin/env bash
# Requires Firefox, web-ext, Python 3 and jq. Never use an existing profile.
set -euo pipefail
src="$(dirname "$0")/../modules/home/web-browser/microsoft-cookie-reset"
tmp="$(mktemp -d /tmp/opencode/ms-reset-XXXXXXXX)"
cleanup() {
  if [[ -n ${server:-} ]]; then kill "$server" 2>/dev/null || true; fi
  rm -rf -- "$tmp"
}
trap cleanup EXIT
export TMPDIR="$tmp" MOZ_HEADLESS=1
cp -r "$src" "$tmp/addon"
cd "$tmp"

# Serve synthetic account-picker data on loopback only. No Microsoft requests.
mkdir site
cat > site/index.html <<'HTML'
<!doctype html><title>starting</title>
<script type="module">
  if (location.search === "?seed") {
    localStorage.setItem("account", "fixture");
    await new Promise((resolve, reject) => {
      const request = indexedDB.open("accounts");
      request.onsuccess = () => { request.result.close(); resolve(); };
      request.onerror = reject;
    });
  }
  if (location.search === "?session" || location.search === "?check") {
    if (location.search === "?session") sessionStorage.setItem("account", "fixture");
    document.title = `${location.search}:${sessionStorage.getItem("account")}`;
  } else {
    const saved = (await indexedDB.databases()).some(db => db.name === "accounts");
    document.title = `fixture:${localStorage.getItem("account")}:${saved}`;
  }
</script>
HTML
python3 -u -m http.server 0 --bind 127.0.0.1 --directory site >server.log 2>&1 &
server=$!
touch server.log
for _ in {1..100}; do
  port=$(sed -n 's/.* port \([0-9]*\) .*/\1/p' server.log)
  [[ -n "$port" ]] && break
  sleep 0.05
done
[[ -n "$port" ]]
# Only the disposable copy includes this additional storage target.
sed -i "/^const storageHosts = \\[/i roots.push(\"127.0.0.1\", \"127.0.0.1:$port\");" addon/reset.js
jq '.background = {"page":"fixture.html"} | .permissions += ["tabs", "https://*.example.test/*"]' \
  addon/manifest.json > manifest.json
mv manifest.json addon/manifest.json
sed 's/src="popup.js"/src="fixture.js"/' addon/popup.html > addon/fixture.html
echo "const port = $port;" > addon/fixture.js
cat >> addon/fixture.js <<'JS'
import { preview, clearReviewed } from "./reset.js";

function assert(ok, message) {
  if (!ok) throw new Error(message);
}

async function check() {
  const [work, other] = await browser.contextualIdentities.query({});
  const select = storeId => browser.tabs.create({active: true, url: "about:blank", cookieStoreId: storeId});
  const storeId = work.cookieStoreId;
  const titleOf = async (tab, prefix) => {
    for (let i = 0; i < 120; i++) {
      const {title} = await browser.tabs.get(tab.id);
      if (title?.startsWith(prefix)) return title;
      await new Promise(resolve => setTimeout(resolve, 25));
    }
    throw new Error("storage fixture timed out: " + prefix);
  };
  const storage = async (container, host, seed, expected) => {
    const url = `http://${host}:${port}/${seed ? "?seed" : ""}`;
    const tab = await browser.tabs.create({active: false, cookieStoreId: container, url});
    try {
      const title = await titleOf(tab, "fixture:");
      assert(title === (expected ? "fixture:fixture:true" : "fixture:null:false"),
        `unexpected localStorage/IndexedDB at ${host} in ${container}: ${title}`);
    } finally {
      await browser.tabs.remove(tab.id);
    }
  };
  const retained = [[other.cookieStoreId, "127.0.0.1"], ["firefox-default", "127.0.0.1"], [storeId, "localhost"]];
  const sessions = [];
  for (const [id, host] of [[storeId, "127.0.0.1"], ...retained]) {
    await storage(id, host, true, true);
    const url = `http://${host}:${port}/`;
    const tab = await browser.tabs.create({active: false, cookieStoreId: id, url: url + "?session"});
    assert(await titleOf(tab, "?session:") === "?session:fixture", "session setup failed");
    sessions.push({tab, url, target: id === storeId && host === "127.0.0.1"});
  }
  const target = {storeId, name: "test", url: "https://outlook.office.com/"};
  const selected = [
    target,
    {...target, url: "https://office.com/", domain: ".office.com"},
    {...target, url: "https://outlook.office.com/mail/", path: "/mail/", httpOnly: true},
    {...target, url: "https://tenant.sharepoint.com/"},
    {...target, url: "https://outlook.cloud.microsoft/"},
    {...target, url: "https://login.microsoftonline.com/", partitionKey: {topLevelSite: "https://office.com"}},
  ];
  const controls = [
    {...target, storeId: other.cookieStoreId},
    {...target, storeId: "firefox-default"},
    {...target, url: "https://example.test/"},
    {...target, url: "https://microsoft.com.example.test/"},
  ];
  for (const spec of [...selected, ...controls]) {
    assert(await browser.cookies.set({...spec, value: "fixture", secure: true}), "setup");
  }
  const exists = ({url, storeId, name}) => browser.cookies.get({url, storeId, name});
  await select("firefox-default");
  assert(await preview() === null, "default store must be blocked");
  await select(storeId);
  const review = await preview();
  assert(review.count === selected.length && review.hosts.includes("tenant.sharepoint.com"), "unexpected scope");
  assert(review.hosts.includes("login.live.com") && review.hosts.includes("m365.cloud.microsoft"), "missing storage hosts");
  assert(!review.hosts.some(host => host.endsWith("example.test")), "control in preview");
  await select(other.cookieStoreId);
  assert(await clearReviewed(review) === null, "changed tab must be blocked");
  await select(storeId);
  const stale = await preview();
  const extra = {...target, url: "https://extra.microsoft.com/"};
  await browser.cookies.set({...extra, value: "fixture", secure: true});
  assert(await clearReviewed(stale) === null, "changed domains must be blocked");
  const clear = document.getElementById("clear");
  const status = document.getElementById("status");
  assert(clear.disabled, "clear enabled before preview");
  await import("./popup.js");
  const waitFor = async predicate => {
    for (let i = 0; i < 100; i++) {
      if (predicate()) return;
      await new Promise(resolve => setTimeout(resolve, 25));
    }
    throw new Error("popup timed out: " + status.textContent);
  };
  await waitFor(() => !clear.disabled);
  assert(document.getElementById("container").textContent === work.name, "wrong container");
  const listed = [...document.querySelectorAll("#domains li")].map(li => li.textContent);
  assert(listed.includes("extra.microsoft.com") && listed.includes("login.microsoftonline.com"), "wrong preview");
  await storage(storeId, "127.0.0.1", false, true);
  assert((await preview()).count === 7, "preview deleted cookies");
  clear.click();
  assert(clear.disabled, "duplicate confirmation possible");
  await waitFor(() => !document.getElementById("cancel").disabled);
  assert(status.textContent.includes("reset complete"), status.textContent);
  assert((await preview()).count === 0, "matching cookies left");
  for (const spec of controls) assert(await exists(spec), "control deleted");
  for (const {tab, url, target} of sessions) {
    await browser.tabs.update(tab.id, {url: url + "?check"});
    const title = await titleOf(tab, "?check:");
    assert(title === (target ? "?check:null" : "?check:fixture"), "unexpected sessionStorage: " + title);
    await browser.tabs.remove(tab.id);
  }
  await storage(storeId, "127.0.0.1", false, false);
  await storage(storeId, "127.0.0.1", true, true);
  const empty = await preview();
  assert(empty.count === 0 && empty.hosts.includes("login.microsoftonline.com"), "no-cookie preview");
  assert(await clearReviewed(empty) === 0, "storage-only reset failed");
  await storage(storeId, "127.0.0.1", false, false);
  for (const [id, host] of retained) await storage(id, host, false, true);
}
check().then(
  () => dump("MS_RESET_PASS: 7 cookies removed, local/session storage and IndexedDB cleared, no-cookie reset passed, 4 cookie and 3 storage controls retained, default and stale previews blocked\n"),
  error => dump("MS_RESET_FAIL: " + error.message + " " + error.stack + "\n")
);
JS

# No --firefox-profile: web-ext creates and discards a new, empty profile.
timeout -s INT -k 5s 12s web-ext run --source-dir=addon --no-config-discovery \
  --firefox="$(command -v firefox)" --start-url=about:blank --no-input --no-reload \
  --pref=browser.dom.window.dump.enabled=true --pref=privacy.userContext.enabled=true \
  --verbose > browser.log 2>&1 || [[ $? == 124 ]] || { tail -20 browser.log; exit 1; }
grep -E 'MS_RESET_(PASS|FAIL)' browser.log || { tail -20 browser.log; exit 1; }
grep -q 'MS_RESET_PASS:' browser.log

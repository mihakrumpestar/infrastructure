// Wildcard grants define which cookie domains can be discovered in this container.
const roots = browser.runtime.getManifest().permissions
  .map(permission => permission.match(/^\*:\/\/\*\.([a-z0-9-]+(?:\.[a-z0-9-]+)+)\/\*$/)?.[1])
  .filter(Boolean);

// Firefox's storage API matches exact hosts, not wildcards. Include common
// sign-in and application origins even when there are no cookies to discover.
const storageHosts = [
  ...roots,
  "account.live.com",
  "account.microsoft.com",
  "auth.microsoft.com",
  "ccs.login.microsoftonline.com",
  "device.login.microsoftonline.com",
  "login.live.com",
  "login.microsoft.com",
  "login.microsoftonline-p.com",
  "login.microsoftonline.com",
  "logincert.microsoftonline.com",
  "loginex.microsoftonline.com",
  "m365.cloud.microsoft",
  "myaccount.microsoft.com",
  "office.live.com",
  "onedrive.live.com",
  "outlook.cloud.microsoft",
  "outlook.live.com",
  "outlook.office.com",
  "outlook.office365.com",
  "portal.office.com",
  "teams.cloud.microsoft",
  "teams.microsoft.com",
  "www.microsoft.com",
  "www.microsoft365.com",
  "www.office.com",
];

const isMicrosoftHost = host => roots.some(root => host === root || host.endsWith("." + root));

async function activeContainer() {
  const [tab] = await browser.tabs.query({ active: true, currentWindow: true });
  if (!tab || tab.incognito || !/^firefox-container-[1-9]\d*$/.test(tab.cookieStoreId)) {
    return null;
  }
  const identity = await browser.contextualIdentities.get(tab.cookieStoreId);
  if (!identity?.name || identity.cookieStoreId !== tab.cookieStoreId) return null;
  return { tabId: tab.id, storeId: tab.cookieStoreId, name: identity.name };
}

async function targets(storeId) {
  // Firefox restricts this query to granted hosts. Include partitioned cookies.
  const cookies = await browser.cookies.getAll({ storeId, firstPartyDomain: null, partitionKey: {} });
  const hosts = new Set(storageHosts);
  let count = 0;
  for (const cookie of cookies) {
    const host = cookie.domain.replace(/^\./, "");
    if (!isMicrosoftHost(host)) continue;
    if (cookie.storeId !== storeId || !/^[a-z0-9.-]+$/.test(host)) {
      throw new Error("Unexpected cookie scope");
    }
    hosts.add(host);
    count++;
  }
  return { hosts: [...hosts].sort(), count };
}

export async function preview() {
  const scope = await activeContainer();
  if (!scope) return null;
  const selection = await targets(scope.storeId);
  // browsingData isn't limited by host permissions. Check the full list too.
  if (!selection.hosts.length || !selection.hosts.every(isMicrosoftHost)) {
    throw new Error("Unexpected site scope");
  }
  return { ...scope, ...selection };
}

export async function clearReviewed(review) {
  const current = await preview();
  if (!current || current.tabId !== review.tabId || current.storeId !== review.storeId ||
      current.name !== review.name || current.count !== review.count ||
      !current.hosts.length || current.hosts.length !== review.hosts.length ||
      current.hosts.some((host, index) => host !== review.hosts[index])) return null;

  // Never retry with either filter omitted. Cache and service worker removal
  // cannot be scoped to a Firefox container and must not be added here.
  await browser.browsingData.remove(
    { cookieStoreId: current.storeId, hostnames: current.hosts },
    { cookies: true, localStorage: true, indexedDB: true }
  );
  return (await targets(current.storeId)).count;
}

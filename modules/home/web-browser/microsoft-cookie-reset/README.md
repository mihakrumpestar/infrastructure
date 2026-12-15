# Microsoft Site Reset

Outlook on the web sometimes gets stuck in a sign-out loop in LibreWolf. Sign-in and MFA succeed, but instead of opening the inbox, Outlook displays “Hang on a moment while we sign you out.” Signing in again repeats the loop. [Mozilla bug 1995747](https://bugzilla.mozilla.org/show_bug.cgi?id=1995747) describes the same symptom.

This extension provides a workaround without signing you out of unrelated sites. It clears cookies, local storage, session storage and IndexedDB for the listed Microsoft sites **only in the active container**.

## Reset a work session

1. Save drafts and close Microsoft tabs. The reset can delete unsynced work and sign you out of other Microsoft apps in that container.
2. Open a blank tab in the affected container and click the four-color reset icon.
3. Check the container name and site list, then select **Clear listed site data**. Wait for confirmation before reopening Outlook.

Nothing runs automatically. The extension refuses default and private tabs. It leaves cache and service workers untouched because LibreWolf cannot clear them by container.

The [Home Manager module](../default.nix) bundles the extension with LibreWolf. [manifest.json](manifest.json) defines the Microsoft domains, and [reset.js](reset.js) lists common sign-in and app hosts to reset even when they have no cookies.

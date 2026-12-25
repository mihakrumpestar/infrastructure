# Git

## GitHub authentication

Git uses the configured SSH aliases for authentication and signing. Nix reads owner-specific, read-only tokens for private `github:` inputs from SOPS (see `secrets/README.md`). Neither requires a `gh` login.

For GitHub CLI, unlock KeePassXC and make sure its Secret Service integration exposes an unlocked group. Check the current login before starting a new one:

```sh
gh auth status --hostname github.com --active --no-refresh
```

If needed, sign in from a terminal on each client:

```sh
gh auth login --hostname github.com --web --git-protocol ssh --skip-ssh-key --expiring
gh auth status --hostname github.com --active --no-refresh
```

Confirm the storage location is **keyring**. If `gh` reports plaintext storage, fix Secret Service and revoke the plaintext token before trying again. Leave `gh/config.yml` and `gh/hosts.yml` writable for `gh`. Do not export `GH_TOKEN` or `GITHUB_TOKEN` globally: they override the saved login. OAuth access to organization repositories depends on the signed-in account and organization policy, not the Nix token rules.

## Router submodule

The reusable `nixos-router` repository lives at `lib/router`. The parent tracks a commit, not a branch tip. Keep the Den wrapper, Panix checks, host settings and private site data in infrastructure.

Until the router repository is published, the source for this checkout is the local bare repository at `.git/local/nixos-router.git`. The relative URL in `.gitmodules` is reserved for a future sibling remote. Do not run `git submodule sync` for this path or publish the parent pin while the router commit is local only.

To initialize another trusted local checkout containing the gitlink, point it at the original checkout's bare repository. Replace the example path first:

```sh
git config --local submodule.nixos-router.url /absolute/path/to/infrastructure/.git/local/nixos-router.git
git -c protocol.file.allow=always submodule update --init --checkout -- lib/router
```

Check `git -C lib/router remote -v` before sharing changes. Keep a backup of local-only commits. When the router is published, verify its pinned commit is available from the sibling remote before publishing the infrastructure commit.

## Rewriting history

Overwriting git history for usernames, passwords, and commit signatures:

```sh
git filter-repo --name-callback "return b'<username>'" --email-callback "return b'<email>'" --force

export FILTER_BRANCH_SQUELCH_WARNING=1
git filter-branch -f --commit-filter 'git commit-tree -S "$@"' HEAD

# After that add the origin and force push
git remote add origin git@github.com:<username>/<repo>.git
git push --set-upstream origin main --force
```

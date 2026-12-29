---
name: coding
description: Use when planning, changing, debugging or reviewing code, tests, configuration or infrastructure.
---

# Coding

**Refactor as you go.** Simplify the code you touch. Delete redundant logic rather than making it denser. Report the gain in lines, dependencies or manual steps removed.

Apply and seek these rules proactively.

## Choose the smallest change

Use `search` to trace behavior from source to callers and effective settings. If nothing needs changing, show why and stop. Plans and reviews stay read-only.

- **Fix:** reproduce the user's failure before editing. Compare a working case. If reproduction is blocked, label the diagnosis unconfirmed.
- **Add:** prefer native defaults, then extend existing code. Name the unmet requirement before adding a layer or dependency. Test both default and new behavior.
- **Replace:** migrate consumers, remove obsolete wiring, dependencies, scripts and docs, then check for stale references. Compatibility shims only on request.
- **Automate:** change the generator and verify its output. Derive values from one source. Link to docs instead of copying them.

## Repository conventions

Run `Taskfile.yml` tasks with `devenv shell -- task <name>`. Use `nix shell` for temporary tools and the account's SSH alias for Git authorship and signing.

- **`task ci`:** always run the repo's linter and scan staged changes and history for secrets with redacted output. Include generators and tests where applicable:

  ```yml
  tasks:
    ci:
      desc: Task that runs on CI and before any commit
      cmds:
        - task: generate
        - gitleaks git --redact --staged
        - gitleaks git --redact
        - treefmt
        - deadnix --fail
        - statix check

    update:
      desc: Update flake, devenv and any other input/deps
      cmds:
        - nix flake update
        - devenv update
        - |
          go get -u ./...
          go mod tidy
  ```

- **Pre-commit:** run the same `task ci` as CI. Enable `git-hooks.hooks.ci` in `devenv.nix`:

  ```nix
  git-hooks.hooks.ci = {
    enable = true;
    entry = "task ci";
    language = "system";
    pass_filenames = false;
  };
  ```

  Ignore the generated `.pre-commit-config.yaml` in Git.
- **`task update`:** update flake, devenv and project dependencies together. Prefer the latest compatible stable or supported LTS release.
- **Technologies:** No PHP or Consul.
- **Secrets:** use SOPS with post-quantum encryption. Where it's missing, verify local and remote support before recommending migration or rotation. Never print secrets or publish private configuration.

## Verify the result

Inspect the final diff, including delegated changes. Verify each requirement where the user sees it. **If the broken version would pass, strengthen the check.**

- **Still broken:** replay the exact steps and settings, fix the missed case and retest.
- **Works, but:** protect what works with a regression check before editing.
- **Performance:** target the largest measured cost. Repeat the workload and report before/after values with units and the remaining bottleneck.
- **Nix:** evaluate affected outputs and hosts. Follow repo instructions to build packages or closures without activation.

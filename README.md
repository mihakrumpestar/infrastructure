<div align="center">

# Infrastructure

NixOS configuration repository for managing multiple hosts using flakes.

![GitHub last commit](https://img.shields.io/github/last-commit/mihakrumpestar/panix)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue)](https://github.com/mihakrumpestar/panix/blob/main/LICENSE)
[![NixOS](https://img.shields.io/badge/NIX-5277C3.svg?style=flat&logo=NixOS&logoColor=white)](https://nixos.org)

</div>

## Hosts

| Host | Type | Boot | Root enc. | Login | Secrets | Impermanence | Home Manager |
|:---|:---|:---|:---|:---|:---|:---|:---|
| personal-workstation | Client | Lanzaboote | FIDO2 | FIDO2 | TPM | Default | Full |
| personal-laptop | Client | Lanzaboote | FIDO2 | FIDO2 | TPM | Default | Full |
| vm-01 | Server and VM guest | GRUB | None | Password | SSH key | Disabled | None |
| router-01 | Router and firewall (VM guest) | GRUB | None | Console password, SSH key | SSH key | Disabled | None |
| kiosk-01 | Home Assistant (Cage) | systemd-boot | None | Auto | SSH key | Full | None |

## Build statistics

<!-- FAST_START -->
_Fast tier: refreshed automatically on every commit (pre-commit hook, task generate-fast)._

### Lines of code

11,025 non-blank lines, comments included, Markdown and Git submodules excluded.

![LOC by area chart: non-blank lines of configuration per area](assets/stats/loc-by-area.svg)

<details>
<summary>Lines of code table</summary>

| Component        |   Lines |
|:-----------------|--------:|
| flake.nix        |     156 |
| modules/den.nix  |     126 |
| modules/hosts    |     488 |
| modules/system   |   3,072 |
| modules/home     |   5,284 |
| modules/users    |     185 |
| modules (total)  |   9,155 |
| packages (total) |     938 |
| lib (total)      |     776 |
| **Total**        |  11,025 |

</details>
<!-- FAST_END -->

---

<!-- HEAVY_START -->
_Heavy tier: refreshed manually with `task generate-heavy`, budgeted under 5 minutes; package counts come from the built closures. Last measured 2026-12-27._

### Fleet

One row per host, from the built system and home profiles.

| Host                       | Desktop   |   Closure (GiB) |   System pkgs |   Home pkgs |   Services |   Secrets |
|:---------------------------|:----------|----------------:|--------------:|------------:|-----------:|----------:|
| kiosk-01                   | cage      |            6.18 |           722 |         n/a |         80 |         3 |
| mihakrumpestar-work-laptop | plasma    |           38.81 |         2,895 |       1,995 |        110 |         4 |
| personal-laptop            | plasma    |           38.37 |         2,888 |       1,994 |        109 |         3 |
| personal-workstation       | plasma    |           39.18 |         2,914 |       1,997 |        109 |         4 |
| router-01                  | n/a       |            4.15 |           672 |         n/a |         86 |         6 |
| vm-01                      | n/a       |            6.04 |           689 |         n/a |         74 |         2 |

![Closure footprint chart: store footprint per host in GiB](assets/stats/closure-size.svg)

![Package counts chart: system and home package counts per host, from the built closures](assets/stats/package-counts.svg)

Union closure 41.68 GiB; summing the hosts separately gives 132.72 GiB, so 69% is shared.

### Closure reuse

Share of each row host's closure that also appears in the column host's closure.

![Closure reuse chart: heatmap of shared closure paths between hosts, row share contained in column host](assets/stats/closure-reuse.svg)

<details>
<summary>Reuse matrix</summary>

| Host                       |   kiosk-01 |   mihakrumpestar-work-laptop |   personal-laptop |   personal-workstation |   router-01 |   vm-01 |
|:---------------------------|-----------:|-----------------------------:|------------------:|-----------------------:|------------:|--------:|
| kiosk-01                   |            |                          91% |               91% |                    91% |         81% |     84% |
| mihakrumpestar-work-laptop |        27% |                              |               98% |                    98% |         24% |     26% |
| personal-laptop            |        28% |                          99% |                   |                    99% |         24% |     25% |
| personal-workstation       |        27% |                          98% |               98% |                        |         24% |     25% |
| router-01                  |        83% |                          82% |               82% |                    82% |             |     86% |
| vm-01                      |        88% |                          88% |               88% |                    88% |         88% |         |

</details>
<!-- HEAVY_END -->

## Dependency graph

<!-- DEPS_START -->
```mermaid
%%{init: {
  'theme': 'base',
  'fontFamily': 'system-ui',
  'themeVariables': {
    'fontSize': '14px',
    'lineColor': '#6e7681',
    'textColor': '#6e7681',
    'titleColor': '#6e7681',
    'clusterLabelColor': '#6e7681',
    'clusterBkg': 'transparent',
    'clusterBorder': '#7d8590'
  },
  'flowchart': {
    'nodeSpacing': 3,
    'rankSpacing': 40,
    'padding': 2,
    'diagramPadding': 3
  }
}}%%

flowchart LR

    %% Styles
    classDef input fill:#2563eb,stroke:#60a5fa,stroke-width:1px,color:#ffffff
    classDef local fill:#b45309,stroke:#fbbf24,stroke-width:1px,color:#ffffff
    classDef flake fill:#0e7490,stroke:#22d3ee,stroke-width:1.5px,color:#ecfeff
    classDef hosts fill:#0f766e,stroke:#2dd4bf,stroke-width:1px,color:#f0fdfa
    classDef users fill:#7c3aed,stroke:#a78bfa,stroke-width:1px,color:#f5f3ff
    classDef aspect fill:#e9eff6,stroke:#5a7086,stroke-width:1.5px,color:#1f2328
    classDef config fill:#64748b,stroke:#cbd5e1,stroke-width:1px,color:#ffffff

    subgraph Inputs[Inputs]
        input_archify["archify"]:::input
        input_browser_harness_js["browser-harness-js"]:::input
        input_context7_account_broker["context7-account-broker"]:::input
        input_den["den"]:::input
        input_disko["disko"]:::input
        input_dns_adguard["dns-adguard"]:::input
        input_dns_hagezi["dns-hagezi"]:::input
        input_helium_browser["helium-browser"]:::input
        input_home_manager["home-manager"]:::input
        input_impermanence["impermanence"]:::input
        input_import_tree["import-tree"]:::input
        input_lanzaboote["lanzaboote"]:::input
        input_llm_agents["llm-agents"]:::input
        input_mattpocock_skills["mattpocock-skills"]:::input
        input_multiverse["multiverse"]:::input
        input_nix_index_database["nix-index-database"]:::input
        input_nix_vscode_extensions["nix-vscode-extensions"]:::input
        input_nixpkgs["nixpkgs"]:::input
        input_nur["nur"]:::input
        input_obsidian_extensions["obsidian-extensions"]:::input
        input_openchamber["openchamber"]:::input
        input_plasma_manager["plasma-manager"]:::input
        input_security_audit_skill["security-audit-skill"]:::input
        input_solomd["solomd"]:::input
        input_sops_nix["sops-nix"]:::input
        input_stylix["stylix"]:::input
        input_uiautomator2["uiautomator2"]:::input
        local_mutable_file["./lib/mutable-file"]:::local
        local_nixos_router["lib/router (Git submodule)"]:::local
        local_nomad["./packages/nomad"]:::local
        local_opencode_plugins["./lib/opencode-plugins"]:::local
        local_secrets["secrets (Git submodule)"]:::local
        local_termix["./packages/termix"]:::local
        local_virtualhere["./packages/virtualhere"]:::local
    end

    subgraph Core[Core]
        flake["flake"]:::flake
        den["den"]:::flake
    end

    subgraph SystemAspects[System Aspects]
        sys_core["core"]:::aspect
        sys_disks["disks"]:::aspect
        sys_disks_guest["disks/guest"]:::aspect
        sys_disks_physical["disks/physical"]:::aspect
        sys_impermanence["impermanence"]:::aspect
        sys_locale["locale"]:::aspect
        sys_networking["networking"]:::aspect
        sys_nix_cache["nix-cache"]:::aspect
        sys_nix["nix"]:::aspect
        sys_secrets["secrets"]:::aspect
        sys_shell["shell"]:::aspect
        sys_shell_fonts["shell/fonts"]:::aspect
        sys_shell_packages["shell/packages"]:::aspect
        sys_shell_starship["shell/starship"]:::aspect
        sys_shell_zsh["shell/zsh"]:::aspect
        sys_style["style"]:::aspect
        opt_container_runtime["container-runtime"]:::aspect
        opt_kiosk_session["kiosk-session"]:::aspect
        opt_consul["consul"]:::aspect
        opt_docker["docker"]:::aspect
        opt_kiosk["kiosk"]:::aspect
        opt_nomad["nomad"]:::aspect
        opt_nvidia["nvidia"]:::aspect
        opt_peripherals["peripherals"]:::aspect
        opt_plasma["plasma"]:::aspect
        opt_podman["podman"]:::aspect
        opt_virtualization["virtualization"]:::aspect
        router_tests["_tests"]:::aspect
        router_tests_preflight["_tests/preflight"]:::aspect
        router["router"]:::aspect
        type_client["client"]:::aspect
        type_server["server"]:::aspect
        type_vm_guest["vm-guest"]:::aspect
    end

    subgraph HomeAspects[Home Namespace Aspects]
        home_autostart["autostart"]:::aspect
        home_backup["backup"]:::aspect
        home_clipboard["clipboard"]:::aspect
        home_dead_mens_switch["dead-mens-switch"]:::aspect
        home_common["common"]:::aspect
        home_git["git"]:::aspect
        home_home_apps["home-apps"]:::aspect
        home_ide["ide"]:::aspect
        home_llm_agent["llm/agent"]:::aspect
        home_llm["llm"]:::aspect
        home_llm_t3code["llm/t3code"]:::aspect
        home_llm_ui["llm/ui"]:::aspect
        home_note_taking["note-taking"]:::aspect
        home_password_manager["password-manager"]:::aspect
        home_scripts["scripts"]:::aspect
        home_ssh["ssh"]:::aspect
        home_storage_manager["storage/manager"]:::aspect
        home_storage["storage"]:::aspect
        home_task_app["task-app"]:::aspect
        home_web_browser_local_extensions["web-browser/local-extensions"]:::aspect
        home_web_browser_translator["web-browser/translator"]:::aspect
        home_web_browser["web-browser"]:::aspect
    end

    subgraph Hosts[Hosts]
        host_kiosk_01["kiosk-01"]:::hosts
        host_kiosk_01_hardware["hardware"]:::config
        host_mihakrumpestar_work_laptop["mihakrumpestar-work-laptop"]:::hosts
        host_mihakrumpestar_work_laptop_hardware["hardware"]:::config
        host_personal_laptop["personal-laptop"]:::hosts
        host_personal_laptop_hardware["hardware"]:::config
        host_personal_workstation["personal-workstation"]:::hosts
        host_personal_workstation_hardware["hardware"]:::config
        host_router_01["router-01"]:::hosts
        host_vm_01["vm-01"]:::hosts
    end

    subgraph Users[Users]
        user_admin["admin"]:::users
        user_krumpy_miha["krumpy-miha"]:::users
    end


    den --> host_kiosk_01
    den --> host_mihakrumpestar_work_laptop
    den --> host_personal_laptop
    den --> host_personal_workstation
    den --> host_router_01
    den --> host_vm_01
    den --> opt_peripherals
    den --> opt_plasma
    den --> sys_core
    den --> sys_disks
    den --> sys_impermanence
    den --> sys_locale
    den --> sys_networking
    den --> sys_nix
    den --> sys_nix_cache
    den --> sys_secrets
    den --> sys_shell
    den --> sys_style
    den --> user_admin
    den --> user_krumpy_miha
    flake --> den
    home_llm --> home_llm_agent
    home_llm --> home_llm_t3code
    home_llm --> home_llm_ui
    home_storage --> home_storage_manager
    home_web_browser --> home_web_browser_local_extensions
    host_kiosk_01 --> host_kiosk_01_hardware
    host_kiosk_01 --> opt_kiosk
    host_kiosk_01 --> type_client
    host_mihakrumpestar_work_laptop --> host_mihakrumpestar_work_laptop_hardware
    host_mihakrumpestar_work_laptop --> opt_docker
    host_mihakrumpestar_work_laptop --> opt_nomad
    host_mihakrumpestar_work_laptop --> opt_podman
    host_mihakrumpestar_work_laptop --> opt_virtualization
    host_mihakrumpestar_work_laptop --> type_client
    host_personal_laptop --> host_personal_laptop_hardware
    host_personal_laptop --> opt_docker
    host_personal_laptop --> opt_podman
    host_personal_laptop --> opt_virtualization
    host_personal_laptop --> type_client
    host_personal_workstation --> home_backup
    host_personal_workstation --> home_dead_mens_switch
    host_personal_workstation --> host_personal_workstation_hardware
    host_personal_workstation --> opt_docker
    host_personal_workstation --> opt_podman
    host_personal_workstation --> opt_virtualization
    host_personal_workstation --> type_client
    host_router_01 --> router
    host_router_01 --> type_vm_guest
    host_vm_01 --> opt_nomad
    host_vm_01 --> type_server
    host_vm_01 --> type_vm_guest
    input_archify --> flake
    input_browser_harness_js --> flake
    input_context7_account_broker --> flake
    input_den --> flake
    input_disko --> flake
    input_dns_adguard --> flake
    input_dns_hagezi --> flake
    input_helium_browser --> flake
    input_home_manager --> flake
    input_impermanence --> flake
    input_import_tree --> flake
    input_lanzaboote --> flake
    input_llm_agents --> flake
    input_mattpocock_skills --> flake
    input_multiverse --> flake
    input_nix_index_database --> flake
    input_nix_vscode_extensions --> flake
    input_nixpkgs --> flake
    input_nur --> flake
    input_obsidian_extensions --> flake
    input_openchamber --> flake
    input_plasma_manager --> flake
    input_security_audit_skill --> flake
    input_solomd --> flake
    input_sops_nix --> flake
    input_stylix --> flake
    input_uiautomator2 --> flake
    local_mutable_file --> flake
    local_nixos_router --> flake
    local_nomad --> flake
    local_opencode_plugins --> flake
    local_secrets --> flake
    local_termix --> flake
    local_virtualhere --> flake
    opt_docker --> opt_container_runtime
    opt_nomad --> opt_podman
    opt_podman --> opt_container_runtime
    sys_disks --> sys_disks_guest
    sys_disks --> sys_disks_physical
    sys_shell --> sys_shell_fonts
    sys_shell --> sys_shell_packages
    sys_shell --> sys_shell_starship
    sys_shell --> sys_shell_zsh
    type_client --> opt_peripherals
    type_client --> opt_plasma
    type_server --> user_admin
    type_vm_guest --> user_admin
    user_krumpy_miha --> home_autostart
    user_krumpy_miha --> home_clipboard
    user_krumpy_miha --> home_common
    user_krumpy_miha --> home_git
    user_krumpy_miha --> home_home_apps
    user_krumpy_miha --> home_ide
    user_krumpy_miha --> home_llm
    user_krumpy_miha --> home_note_taking
    user_krumpy_miha --> home_password_manager
    user_krumpy_miha --> home_scripts
    user_krumpy_miha --> home_ssh
    user_krumpy_miha --> home_storage
    user_krumpy_miha --> home_task_app
    user_krumpy_miha --> home_web_browser

```
<!-- DEPS_END -->

## Repository structure

```text
infrastructure/
├── flake.nix, flake.lock          # Flake entry point and pinned inputs
├── secrets/                       # Private site data and SOPS submodule
├── lib/router/                    # nixos-router submodule
├── devenv.nix, Taskfile.yml       # Tooling shell and tasks (generate, ci)
├── modules/                       # Den aspects
│   ├── den.nix                    # Host declarations and aspect composition
│   ├── hosts/                     # Per-host configs and hardware
│   ├── users/                     # User accounts
│   ├── system/                    # default, optional, and type aspects
│   └── home/                      # Home-manager aspects
├── packages/, lib/                # Custom package and library flakes
├── scripts/                       # Stats pipeline and dependency graph
├── assets/                        # Wallpaper and stats charts
├── docs/                          # Operational notes
├── decommissioned/                # Retired host configs
└── generated/                     # Timestamped run artifacts (gitignored)
```

## Clone and update

Fleet builds require `lib/router` (nixos-router) and the private `secrets/` submodule. The router repository is local only for now. See [Git setup](docs/Git.md#router-submodule) before initializing a second checkout.

```sh
# Owner
git clone git@github-personal:mihakrumpestar/infrastructure.git
# Everyone else
git clone https://github.com/mihakrumpestar/infrastructure.git
```

From `infrastructure/`, save local changes in all repositories before updating:

```sh
git pull --ff-only --no-recurse-submodules
git submodule update --init --checkout -- lib/router
# Only with private access, including after a nonrecursive clone
git submodule update --init --checkout -- secrets
```

Panix reads tracked edits directly. Publish submodule commits before their parent pins. No parent `flake.lock` update is needed.

## TODO

- https://saylesss88.github.io/nix/hardening_NixOS.html
- https://github.com/yorukot/superfile
- https://github.com/amadejkastelic/nixos-config/tree/main/hosts/server
- https://docs.nixbuild.net/remote-builds/

## References

Sources:

- https://nixos-and-flakes.thiscute.world
- https://teu5us.github.io/nix-lib.html
- https://nixsearch.thekoppe.com (better Nix packages and options search)

Configs:

- https://github.com/mightyiam/infra: dendritic pattern
- https://github.com/vic/vix: dendritic pattern
- https://github.com/GaetanLepage/nix-config
- https://github.com/raexera/yuki
- https://github.com/wiedzmin/nixos-config
- https://github.com/Zaechus/nixos-config
- https://github.com/erictossell/nixflakes
- https://github.com/etu/nixconfig
- https://codeberg.org/highghlow/nixos-config
- https://github.com/leoank/neusis: Nvidia Datacenter GPU
- https://github.com/pranjalv123/nix-config: VMs
- https://github.com/abehidek/nix-config: VMs

High quality NixOS memes:

- https://github.com/gytis-ivaskevicius/high-quality-nix-content/tree/master/memes

## Theme

Stylix uses the same wallpaper on every host, downscaled from [HDQWalls](https://images.hdqwalls.com/download/nebula-15k-fo-7680x4320.jpg), in repo at `assets/backgrounds/nebula-4k-wallpaper.jpg`.

## License

MIT licensed. See `LICENSE`.

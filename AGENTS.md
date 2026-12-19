# NixOS build verification

Use `nix run github:mihakrumpestar/panix -- build --tags=personal-workstation` for host builds, substituting the target hostname. Use `nix eval` for evaluation-only checks. Coordinate with any build already running for the same target. You are required to use Panix as it contains hook to push new outputs to shared binary cache.

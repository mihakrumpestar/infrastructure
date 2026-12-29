---
name: search
description: Use whenever a task requires locating code or settings, checking behavior, diagnosing failures, comparing options or verifying a claim.
---

# Search

**What fact would change the next step?** Start with the user's evidence and corrections. Search for what's missing, hardest requirement first.

## Choose the source

- **What's active here?** Trace symbols and callers with `codebase-memory`. Use `rg` for literals and unindexed files. Follow overrides to the effective value.
- **What's supported?** Start with `context7` for tools and libraries, `nixos` for Nix packages and options. Check the target version or channel. A merged fix may not have shipped.
- **Why did it fail?** Search the distinctive error fragment with the component and version. Compare a working case and test the difference that would explain the failure.
- **Which option fits?** Search by workflow, not brand. Check whether an existing tool already qualifies. Verify limits and total cost for the exact edition.

## Check the evidence

Keep private details out of external queries. With `keenable`, search independent angles in parallel: official guidance, known limitations and working examples. Read the primary source behind the snippet.

If results are thin, try an older name, an upstream symbol or a shorter error fragment. If sources disagree, check the tagged source or reproduce the behavior. **“Not found” does not mean “unsupported.”**

Once the evidence settles the decision, act on it within scope. Cite the decisive `path:line` or direct link. Flag any uncertainty that could change the result.

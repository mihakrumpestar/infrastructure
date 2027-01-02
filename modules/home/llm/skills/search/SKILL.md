---
name: search
description: Use for web research, X/Twitter lookups, model information, locating code or settings, checking behavior, diagnosing failures, comparing options or verifying a claim.
---

# Search

**What fact would change the next step?** Start with the user's evidence and corrections. Search for what's missing, hardest requirement first.

## Choose the source

- **What's active here?** Trace symbols and callers with `codebase-memory-mcp`. Use `rg` for literals and unindexed files. Follow overrides to the effective value.
- **What's supported?** Use `godoc` for Go APIs, `nixos` for Nix packages and options, `context7` for other library docs and `openrouter` for model availability, pricing and limits. Check the target version or channel. A merged fix may not have shipped.
- **How is it used elsewhere?** Find public code examples with `gh_grep`. Verify them against the target version.
- **What was posted on X?** Use `tweetapi` for posts, profiles and timelines. Check remaining units before a bulk lookup.
- **Why did it fail?** Search the distinctive error fragment with the component and version. Compare a working case and test the difference that would explain the failure.
- **Which option fits?** Search by workflow, not brand. Check whether an existing tool already qualifies. Verify limits and total cost for the exact edition.

## Check the evidence

Keep private details out of external queries. Use `keenable` for web search and page retrieval. Search independent angles in parallel: official guidance, known limitations and working examples. Read the primary source behind the snippet.

If results are thin, try an older name, an upstream symbol or a shorter error fragment. If sources disagree, check the tagged source or reproduce the behavior. **“Not found” does not mean “unsupported.”**

Once the evidence settles the decision, act on it within scope. Cite the decisive `path:line` or direct link. Flag any uncertainty that could change the result.

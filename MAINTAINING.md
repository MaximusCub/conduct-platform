<!-- conduct-platform, authored by Stefan Kovalik <stefan@aurochs.agency>. https://github.com/skovalik/conduct-platform. MIT License (see LICENSE). -->

# Maintaining conduct-platform

This file is for the maintainer. Users run setup; the maintainer edits the canonical source and ships releases.

## The model

- The **source of truth is the maintainer's live workspace**. conduct-platform is a tokenized, name-free projection of it.
- The **rules payload** (operating rules plus the memory corpus) flows one way: **your machine to the repo** (promote). You improve your real setup, then promote the generic changes up to the repo. There is no flow back to your machine.
- A user's **install** consumes a release through the lifecycle update merge (their side, not yours), preserving their local edits. That is how others get changes; it pushes nothing to you.

## Contributions

- **Engine and tooling** (`src/`, docs, CI): normal open source. Contributors open PRs directly to the repo. The promote sync never touches `src/`, so contributed code is never overwritten.
- **Rules and memory corpus** (`.rulesync/`, `payload/memory/`): the source of truth is your workspace. A rule contribution routes through you: adopt it into your own setup, then promote. The promote is a three-way merge, so a rule added on the repo side surfaces as a conflict to resolve, never a silent clobber.

## Shipping a change

1. Edit the canonical source or `src/`. House style: no em-dashes or en-dashes; keep list items on single lines.
2. Add a `## <next version>` section to `CHANGELOG.md`. The release script refuses a version with no changelog section.
3. Commit (single-author, no AI co-author trailer).
4. Run the release helper: `node scripts/release.mjs [patch|minor|major]`. It bumps `package.json`, checks the changelog, runs the tests and typecheck, commits the bump, and tags. `--dry-run` previews.
5. Push (`git push --follow-tags`). CI runs the cross-OS matrix: typecheck, tests, and a real generator emit through the orchestrator that fails if it falls back.

Push is the irreversible moment: before it, make sure only generic, tokenized structure and name-free exemplars go up, never real names, secrets, or real content.

## Verifying the Claude hook fires

`scripts/verify-claude-hook-fires.sh` empirically checks the claim behind the Claude hook's `runtime-verified` confidence stamp (`claudeHook()` in `src/emit/hooks.ts`): that Claude Code actually loads and runs the SessionStart hook conduct-platform writes to `.claude/settings.json`.

Run it: `bash scripts/verify-claude-hook-fires.sh` (needs `node` 22+ and an authenticated `claude` CLI on PATH; that requirement is exactly why it is not in the CI matrix). It builds a throwaway fixture through the real CLI, patches the emitted hook's command to write an unconditional marker file (same matcher, same shape, same config path the shipped hook uses), runs a real `claude -p` session against the fixture, and checks for the marker. A negative control (same fixture, hook removed) rules out anything else producing it. It prints `FIRED`, `DID NOT FIRE`, or `INCONCLUSIVE` and exits `0`, `1`, or `2` respectively; it never reports a result it did not observe.

What it proves: Claude Code loads a SessionStart hook from `.claude/settings.json` at that path, matcher, and shape, and executes its command. What it does not prove: that the shipped `session-start` script's own token-gate logic behaves correctly end to end. That script self-silences once an install's tokens are fully filled (by design), so a normal install produces no observable output from it; the harness sidesteps that by swapping in an unconditional marker command instead. Re-run it after touching `claudeHook()` or its confidence stamp.

## Gotchas

- **Hook scripts must stay LF.** `payload/hooks/*` are run by bash, which breaks on CRLF; `.gitattributes` enforces LF.
- **Credit is the one allowed person reference.** The author name, email, and repo URL are the only person reference that ships; anything else is a mistake.
- **The generator runs through a shell on Windows.** `npx` is a `.cmd` shim; spawning it without `shell:true` throws EINVAL and silently falls back. `runRulesync` and `isPresent` handle this, and the CI generator guard (`scripts/ci-generator-check.mjs`) asserts the real path ran, on every OS.
- **Installs apply through the orchestrator.** `src/setup/orchestrate.ts` (the `conduct-platform` CLI, `bin/cli.mjs`) composes the install; the agent gathers inputs per the bootstrap procedure and runs it. See `docs/cli.md`.
- **Runtime proof is partial.** Generator emission is runtime-verified for Claude and Codex; non-Claude *consumption* awaits the first user. Keep the section-5 coverage matrix honest; do not promote a docs-level row without a real run.
- **`scope` does not drive path selection.** The emitted layout is always project-shaped under `root`; per-harness global layouts are unbuilt. `docs/cli.md` documents project scope as the supported path; treat global-scope support as a design decision to make deliberately, not a quick fix.

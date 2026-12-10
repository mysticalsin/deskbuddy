---
name: coding
description: Use for work in a code repository on this Mac (fixing bugs, small features, scripts, running tests, explaining code), keeping diffs small and never pushing without asking.
---

# Coding in a repository

## 1. Orient
- Confirm the repository path with the user if it is not obvious. Work in that folder with bash (`cd /abs/path && …` in each command).
- Read the project's agent instructions first: `AGENTS.md`, then `CLAUDE.md`, `CONTRIBUTING.md`, `README.md` if present. Follow their rules on style, tests and forbidden commands.
- `git status` and `git log --oneline -10`. If there are uncommitted changes you did not make, do not touch those files without asking; never discard them.
- Find the build and test commands (README, `package.json` scripts, `Makefile`, `pyproject.toml`, `Cargo.toml`, `Package.swift`). Check that the tools exist (`command -v`).

## 2. Plan
- Locate the relevant code with `grep -rn` (or `rg` if installed) and read it before editing.
- For anything beyond a few lines, write a short plan with update_plan: what changes, which files, how you will verify.
- Ambiguous requirements that change the design: ask_user once. Otherwise choose the simplest approach and mention it.

## 3. Change
- Make the smallest change that solves the problem. Match the existing style and naming. No unrelated refactors, formatting sweeps or dependency upgrades.
- Use `edit` for targeted changes; `write` only for new files.
- Adding dependencies, changing build configuration, migrations, or deleting files: ask first.
- Never hard-code secrets; never read or print `.env` files, keys or tokens.

## 4. Verify
- Run the relevant tests, type checker and linter. Run the narrowest test first, then the broader suite if it is reasonably fast (bash calls time out at 300 s; for long suites run a subset and say so).
- When fixing a bug, reproduce it first (a failing test or command), then show it passing.
- If tests were already failing before your change, record that and do not "fix" unrelated failures without asking.
- Read your own diff: `git diff`.

## 5. Version control
- Do not commit unless the user asked. If they did: work on a branch (`git switch -c fix/<short-name>` when on the default branch), stage only your files, and write a clear imperative message.
- Never `git push`, force-push, rebase shared branches, delete branches, tag, or open pull requests without asking right before doing it.
- Never run destructive commands (`git reset --hard`, `git clean -fd`, `rm -rf`) on the user's work.

## 6. Deliver
- Save a patch for the user: `git diff > output/changes.patch` (or `git format-patch` if you committed).
- report.md: what changed and why (file by file, briefly), the exact test commands run and their results, anything not verified, and next steps.

## Failure handling
- Missing toolchain (for example no `node` or `swift`): tell the user what is needed; do not install global tools without asking.
- Flaky or slow tests: rerun once; report flakiness rather than hiding it.
- Stuck after two attempts on the same error: stop, summarise what you tried, and ask.
- macOS apps: do not run commands the project's AGENTS.md forbids (some projects forbid `xcodebuild` from the terminal).

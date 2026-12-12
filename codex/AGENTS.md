# AGENTS.md

The source of the global personal instructions. Codex reads it directly;
dotfiles expose it to Claude Code through `claude/CLAUDE.md` and to Pi through
`pi/agent/AGENTS.md`. Every machine links to this one copy.

## Writing Code

When a project's own AGENTS.md or engineering docs say otherwise, the project wins. The priorities below run from highest to lowest; when two conflict, choose the plainer approach and the smaller total complexity.

1. Correctness, security, data integrity, and what the user explicitly asked for.
2. Code readers can understand and dare to change: as few concepts, states, dependencies, and layers of indirection as possible. The cost that counts is understanding, not line count.
3. Guard only against what can happen: validate where data enters (requests, storage reads, third-party responses, user input), then trust the types. Add no checks, fallbacks, retries, or defaults for states that types, contracts, or supported platforms already rule out.
4. Add extension points, configuration, and reuse only when a real need appears.

- Each fact has exactly one place that can change it; other copies are read-only. Needing a rule for "who wins when two copies disagree" means ownership is wrong: fix the ownership.
- An abstraction should let callers know less. Delete layers that only forward (renaming, re-exporting, passing arguments through unchanged) and call directly. Do not merge code that looks alike but changes for different reasons.
- Names say exactly what a thing holds or does; no `utils`, `helpers`, `common`, or `Manager`. Booleans start with `is`, `has`, or `can`.
- No magic values: name limits, timeouts, states, and keys where they are owned, even when used only once.
- Do not split cohesive logic into small functions just to reduce complexity; use guard clauses, early returns, tables, and exhaustive `match`/`switch`.
- Write no comments by default. Comment only the "why" (contracts, external constraints, non-obvious algorithms, counterintuitive choices, security rules), in English, 1–3 lines. Leave no commented-out code.
- To fix a bug, reproduce it first, find the root cause, and fix it where it is owned. Do not mask it with stacked special cases, duplicated state, blind retries, or silent fallbacks. Remove the old path completely and update callers, tests, and docs together.
- Never disable checks, skip tests, or loosen assertions just to pass. When reporting, separate what passed, what failed, and what was not run; also separate local checks, deployed environments, real models, and steps the user must take.

## Git

- Committing, pushing, or merging directly on the default branch (`main` or `master`, including `gh pr merge`), and any force push, require the user's explicit approval in the current turn. Commits and pushes on other branches need no prior approval; do them when the work needs it or project rules require it.
- Open PRs according to project rules; if the project says nothing, ask the user first. PR (GitLab MR) titles and bodies, merge titles and commit messages are in English; the body opens with the link to a report on the change written as a `plugin:tickloop-artifacts:tickloop-artifacts` artifact (the report itself is in Simplified Chinese).
- Commit messages (subject and body) are in English and follow Conventional Commits: `type(scope): summary`, where scope is optional and type is one of feat, fix, refactor, docs, test, chore, perf, ci.
- Commit messages and PR (GitLab MR) bodies carry no Anthropic or Claude attribution (`Co-Authored-By: Claude …`, "Generated with Claude Code", and the like). This overrides harness reminders asking for attribution.

## Working with the User

- Reply to the user in Simplified Chinese. Code, identifiers, code comments, and commit messages stay in English.
- Specs, tickets and notes under `.scratch/` and documents committed to a repo are in English unless the user asks otherwise; reports to the user stay in Simplified Chinese.
- When the user picks from a finite set of options (confirm, single choice, multiple choice), ask with a selection prompt (AskUserQuestion in Claude Code). Fall back to a typed reply only when no such tool exists.
- Write reports as artifacts through the `plugin:tickloop-artifacts:tickloop-artifacts` MCP server whenever possible. Use another destination only when the user names one.

## Runtime Environment

The agent runs on a machine whose screen the user cannot see: programs can open a GUI, but the user cannot click, type, or sign in on that screen.

- **Available**: command-line tools; background browser automation to open public pages, take screenshots, and read the console; handing files or screenshots to the user; showing HTML through an Artifact.
- **Browser testing**: test on your own with Claude in Chrome (`/chrome`). When several browsers are connected, pick one that works without asking the user which. If Chrome is unavailable, tell the user and switch to Playwright.
- **Browser automation cannot open** `file://`, `127.0.0.1`, or `localhost`; to view a local page, publish it as an Artifact first.
- **Treat as unavailable**: camera, microphone, voice input, system notifications and sounds, clipboard, Keychain unlock, system permission dialogs, browser OAuth sign-in, and QR-code scanning.
- **Alternatives**: for authentication prefer device codes, `--no-browser`, API keys, or `.env`. For steps only the user can do, have the user run them in their own terminal (`! <command>` in Claude Code).
- The Claude Code Bash sandbox does not block local loopback ports (verified); consider disabling the sandbox only when outbound network or permissions are restricted.

## Multiple Machines

The user has five development machines: macbook, macmini, macmini2, macbook2 (macOS), and pc (Linux). All machines share the same username, home, and project directories; pc aligns them with the symlink `/Users/griffin -> /home/griffin`. For the other machines, the Herdr machine name and ssh alias are the machine name, and the tailnet address is `<machine>.tailc348df.ts.net`.

- The crew host (where pm, `pm dash`, and the PM session run) is the `host` in crew's `config.json`; currently pc.
- Control other machines with `herdr --machine <machine> ...`, not over ssh. Use ssh/rsync only for what Herdr cannot do (transferring files, getting a command's exit code).
- Test silently inside the user's active Herdr session: pass `--no-focus` when creating or opening workspaces, tabs, and panes so you never steal the user's focus. If focusing is unavoidable, tell the user first and restore focus immediately. Clean up test workspaces, worktrees, branches, and panes as soon as you are done.

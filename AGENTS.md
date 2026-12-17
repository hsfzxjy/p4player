# Agent instructions

Check Git status and recent commits before editing.

## Tracking

- Write all project documentation, logs, records, and commit messages in English.
- Keep this root `AGENTS.md` tracked. Put all other agent-authored working documents, design notes, plans, logs, progress records, and handoff notes under the root `_private/` directory. This does not apply to user-facing project documentation such as the root README or the license.
- Ensure `/_private/` is in the local `.git/info/exclude` before writing or staging work. This setting is not copied to new checkouts; restore it there before creating local records. Do not put this rule in a tracked `.gitignore`, force-add private files, or commit them. Review the staged paths before every commit.
- Preserve the repository's SHA-256 Git object format and AGPL-3.0-only license.

## Engineering

- Proactively record progress and design ideas under `_private/`, such that other agents can safely recover from agent interruption.
- Design ideas made by agents must be documented with easy-to-understand English for a human to review.
- Any commits made by agents must be annotated by `(agent)` in the second line of commit message, in order to distinguish those from humans.
- Make the minimal change needed for the task. Do not refactor unrelated code, unless requested.
- Do not add backward-compatibility shims, fallback layers, or speculative abstractions unless requested.
- Reuse existing utilities first; prefer standard library/native APIs over new dependencies.
- Do not add unnecessary tests, docstrings, or config knobs.
- Stop and ask before expanding scope or changing public APIs.

- Keep source files focused on one responsibility. Separate playback UI, input, persistence, and app startup when they change independently.
- Never stage or commit generated binaries, APKs, build directories, or other local build output.

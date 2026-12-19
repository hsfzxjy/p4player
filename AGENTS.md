# Agent instructions

Check Git status and recent commits before editing.

## Product and UX principles

- **Unify playback.** P4Player exists to make web video feel like it has one player. When the request leaves room for judgment, prioritize changes that bring more videos into the same reliable, customizable playback experience or make that experience easier to use.
- **Preserve context.** Organize the app around pages. Let users watch where they found the video, move between pages without losing their place, and return to the original page experience when they stop. If takeover cannot work reliably, say so plainly and leave the site player usable.
- **Keep the interface quiet and stable.** Make common actions easy to find without crowding the content. Temporary feedback should never shift the content or move the controls a user is about to touch.
- **Keep behavior consistent, adapt the interaction.** Windows and Android should offer the same capabilities and predictable outcomes, with controls that suit mouse, keyboard, or touch. Make frequent actions immediate, choose sensible defaults, and let users tune the controls and motion that affect how playback feels.

## Documentation

- Write the root README for users. Keep the centered logo, product name, and license notice. Assume the reader has never heard of P4Player: name the kind of app it is, show what using it looks like, and explain why that experience matters. No emoji, feature dump, screenshots for now, or step-by-step tutorials. Leave installation as a TODO until instructions are ready.
- Put durable, public-facing content in `docs/` and link to it from the documentation index. Keep usage guides, build and deployment instructions, and technical references separate. Keep implementation details next to the relevant component when they already have a maintained home. Update the relevant guide or reference with behavior changes rather than duplicating it in the root README.
- Keep this root `AGENTS.md` tracked and concise. Put agent working notes, plans, progress records, and handoffs under `_private/`, not in public documentation.

## Tracking

- Write all project documentation, logs, records, and commit messages in English.
- Ensure `/_private/` is in the local `.git/info/exclude` before writing or staging work. This setting is not copied to new checkouts; restore it there before creating local records. Do not put this rule in a tracked `.gitignore`, force-add private files, or commit them. Review the staged paths before every commit.
- Preserve the repository's SHA-256 Git object format and AGPL-3.0-only license.

## Engineering

- Keep [the web video takeover reference](docs/web-video-takeover.md) current. Update it in the same change whenever video discovery, source selection, playback handoff, restoration, or unsupported cases change. Record the scenario, mechanism, limitations, and verification without committing private test URLs, credentials, or diagnostic logs. Only explicitly approved, publisher-authorized public URLs may be tracked in opt-in regression tests.

- Proactively record progress and design ideas under `_private/`, such that other agents can safely recover from agent interruption.
- Design ideas made by agents must be documented with easy-to-understand English for a human to review.
- Make a focused Git commit whenever the feature you are implementing reaches a coherent, verified, commit-ready boundary. Leave unrelated changes out of the commit.
- Any commits made by agents must be annotated by `(agent)` in the second line of commit message, in order to distinguish those from humans.
- Make the minimal change needed for the task. Do not refactor unrelated code, unless requested.
- Do not add backward-compatibility shims, fallback layers, or speculative abstractions unless requested.
- Reuse existing utilities first; prefer standard library/native APIs over new dependencies.
- Do not add unnecessary tests, docstrings, or config knobs.
- Stop and ask before expanding scope or changing public APIs.

- Keep source files focused on one responsibility. Separate playback UI, input, persistence, and app startup when they change independently.
- Never stage or commit generated binaries, APKs, build directories, or other local build output.

# Agent instructions

- Write all project documentation, logs, records, and commit messages in English.
- Keep this root `AGENTS.md` tracked. Put all other agent-authored working documents, design notes, plans, logs, progress records, and handoff notes under the root `_private/` directory. This does not apply to user-facing project documentation such as the root README or the license.
- Ensure `/_private/` is in the local `.git/info/exclude` before writing or staging work. This setting is not copied to new checkouts; restore it there before creating local records. Do not put this rule in a tracked `.gitignore`, force-add private files, or commit them. Review the staged paths before every commit.
- Preserve the repository's SHA-256 Git object format and AGPL-3.0-only license. Do not create a remote or publish without the owner's request.

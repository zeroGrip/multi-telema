# multitmt

Assetto Corsa CSP Lua app. Use the `csp-lua-sdk` skill for any CSP Lua work: check
`references/Workspace_Rules.md` for the app directory layout, and the `references/api/ac_apps.lib.lua`
definitions for available functions. Never call internal (`_`-prefixed) APIs.

Development tasks are listed in `README.md`. Edit `src/`; `dist/` is a build artifact and is
never edited by hand.

## Docs

Everything committed is in English: code, comments, commit messages, `README.md`, `SPEC.md`,
`GLOSSARY.md` and the ADRs. Tickets under `.scratch/` are local and untracked, so they may be
written in any language.

## Agent skills

### Issue tracker

Issues and specs live as local, untracked markdown under `.scratch/<feature-slug>/`. See
`docs/agents/issue-tracker.md` for the conventions and the status vocabulary.

### Domain docs

Single-context: read `GLOSSARY.md` and the ADRs under `docs/adr/` that touch the area.

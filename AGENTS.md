# multitmt

Assetto Corsa CSP Lua app. Use the `csp-lua-sdk` skill for any CSP Lua work: check
`references/Workspace_Rules.md` for the app directory layout, and the `references/api/ac_apps.lib.lua`
definitions for available functions. Never call internal (`_`-prefixed) APIs.

## Tasks

- `mise run sdk` — link the game's CSP Lua SDK into `.sdk` for LuaLS (one-time, after `AC_APP_DIR`).
- `mise run build` — assemble the shippable app into `dist/` (`manifest.ini`, entry point, `icon.png`, `src/`).
- `mise run package` — build and pack `MultiTelema-<version>.zip` (`apps/lua/MultiTelema/`
  layout for Content Manager). `.github/workflows/build.yml` runs it and optionally creates a
  GitHub Release.
- `mise run sync` — build, then copy `dist/` into the Assetto Corsa folder (`AC_APP_DIR`, Windows via `/mnt/c`).
- `mise run watch` — sync on every change.
- `mise run check` — offline harness (`lua5.1 tests/run.lua`).
- `mise run lint` — selene: Lua 5.1 plus the CSP globals from `csp.yml`.
- `mise run fmt` / `mise run fmt:check` — stylua.

Edit `src/`; `dist/` is a build artifact and is never edited by hand.

## Docs

Everything committed is in English: code, comments, commit messages, `README.md`, `SPEC.md`,
`GLOSSARY.md`, ADRs and checklists. Tickets under `.scratch/` are local and untracked, so they
may be written in any language.

## Agent skills

### Issue tracker

Issues and specs live as local, untracked markdown under `.scratch/<feature-slug>/`. See
`docs/agents/issue-tracker.md` for the conventions and the status vocabulary.

### Domain docs

Single-context: `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.

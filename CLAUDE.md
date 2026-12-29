# CLAUDE.md

Battery log is a KOReader plugin. `README.md` is for its users; `docs/design.md` explains how it works and why.
The repo's root is the plugin folder. There is no build: restart KOReader to load a change.

```bash
tools/check.sh                  # syntax check and all tests, a few seconds
luajit tests/run.lua recorder   # only the tests with "recorder" in their name
tools/build-zip.sh              # dist/batterylog.koplugin.zip, from the last commit
```

The tests use stand-ins for KOReader's modules. They don't cover `bl_draw.lua`, and can't show how a page looks:
check that in KOReader's emulator or on a device.

## Rules

- **Never add a repeating timer.** It would wake the device or keep it from standing by.
- A fault in the plugin must never get in the way of reading: record through `record()` in `main.lua`.
- KOReader catches nothing that fails after a tap. `Page` guards its own handlers; wrap any other callback that reads
  the database in `guard()` from `bl_page.lua`.
- To change a table, raise `VERSION` in `bl_store.lua` and bring older files up to date in `Store:prepare`.
- Take `_` from `bl_gettext`, not from KOReader's `gettext`.
- The pages and the export read the `intervals` SQL view (`bl_store.lua`), not the samples themselves.
- No page may slow down as the records pile up, and a test checks this. Give every new page or query a period, a
  year at most.
- Color must never be the only way to tell two things apart.
- A reading that a device doesn't offer stays empty (`nil`), never 0.
- A new file that isn't needed on the device goes in `.gitattributes`, so it stays out of the release zip.
- The repo is meant to be public. Keep out book titles, addresses and records from a real device, and take
  screenshots with invented data.
- Write the docs plainly: short sentences, active verbs, no word that does no work. Speak to the reader as "you".
  The README opens by saying what the plugin is: no hook, no sales talk.

## Releasing

Set the version in `_meta.lua`, commit, then push a tag with the same version (`v0.6.0`). A GitHub workflow runs
the tests and attaches the zip to a release.

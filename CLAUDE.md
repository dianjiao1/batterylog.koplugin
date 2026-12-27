# CLAUDE.md

Battery log is a KOReader plugin: `README.md` is for its users, `docs/design.md` says how it works and why.
The repo's root is the plugin folder itself. There is no build; KOReader must be restarted to load a change.

```bash
tools/check.sh                  # syntax check and all tests, a few seconds
luajit tests/run.lua recorder   # only the tests with "recorder" in their name
tools/build-zip.sh              # dist/batterylog.koplugin.zip, from the last commit
```

The tests use stand-ins for KOReader's modules. They don't cover `main.lua` (events and menu) or `bl_draw.lua`,
and can't show how a page looks: check that in KOReader's emulator or on a device.

## Rules

- **Never add a repeating timer.** It would wake the device or keep it from standing by.
- A fault in the plugin must never get in the way of reading: record through `record()` in `main.lua`.
- The pages and the export read the `intervals` SQL view (`bl_store.lua`), not the samples themselves.
- No page may do more work as the years of records add up (a test checks this): a new page or query needs a
  period, a year at most.
- Color must never be the only way to tell two things apart.
- A reading that a device doesn't offer stays empty (`nil`), never 0.
- A new file that isn't needed on the device goes in `.gitattributes`, so it stays out of the release zip.
- The repo is meant to be public: no book titles, addresses or records from a real device. Screenshots use
  invented data.

## Releasing

Set the version in `_meta.lua`, commit, then push a tag with the same version (`v0.5.1`). A GitHub workflow runs
the tests and attaches the zip to a release.

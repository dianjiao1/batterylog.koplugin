# Battery log

KOReader plugin. See `docs/design.md` for design decisions.

## Testing

Requires LuaJIT, SQLite and timezone data.

```sh
tools/check.sh                  # Syntax checks and full test suite
luajit tests/run.lua recorder   # Filter by test name
luajit tests/run.lua scale      # Performance regression tests
```

- Run `tools/check.sh` after code changes.
- Tests use real SQLite and mock KOReader. Unexpected `logger.warn` calls
  fail tests. Scale tests count SQLite instructions.
- Tests mock drawing. For UI changes, run
  `KO_DIR=/path/to/emulator python3 tools/check-screenshots.py`.
  This compares Days and Level fixtures against HEAD at two screen sizes.
  Inspect other affected pages separately in KOReader.
- `tools/build-zip.sh` packages HEAD by default and omits uncommitted changes.
  Mark development-only files with `export-ignore` in `.gitattributes`.

## Constraints

- Never add repeating timers. They interfere with device standby.
- Recording failures must never interrupt reading. Use `record()` in
  `main.lua`. For database callbacks outside Page handlers, use `guard()`
  from `batterylog/page.lua`.
- Schema changes require a `VERSION` bump and migration in `Store:prepare`.
- Use the `intervals` view for analysis and export. Bound page queries
  to at most one year.
- Keep missing device readings as `nil`. Zero is a valid reading.
- Use `batterylog/gettext` to keep the interface entirely in English.
- Every visual distinction must work in grayscale.
- Use synthetic data for tests and screenshots. Never commit private
  device records, book titles or addresses.
- Write documentation in plain, concise English. Avoid marketing copy.

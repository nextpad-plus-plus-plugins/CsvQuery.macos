# CqProbe — in-app test package for CsvQuery.macos

Offline engine tests already green: `cmake --build build-rel --target
engine_test && ./build-rel/engine_test` → **91 checks, 0 failures**.

## Run (orchestrator only)

1. Install the plugin: `cmake --install build-rel` (installs the dylib AND
   `toolbar.png`/`toolbar_dark.png` — the icon pair install rule was added
   with this probe; NPPN_TBMODIFICATION passes `"toolbar.png"`).
2. Install the probe (prebuilt universal `probe/CqProbe.dylib`) to
   `plugins/CqProbe/CqProbe.dylib`.
3. ⚠ If DraftSync is also installed, seed its sync folder config first
   (`plugins/Config/DraftSync/DraftSync.ini` — note the SUBFOLDER), or its
   Windows-parity startup modal ("sync folder not found") wedges the slot.
4. `mkdir -p /tmp/claude-502/g08f-probe`; remove stale `cq-probe-done`/`.log`.
   Launch with a keeper tab; wait for `/tmp/claude-502/g08f-probe/cq-probe-done`
   (~15 s), read `cq-probe.log`.

Self-driving: writes its own `cq.csv` fixture (3 data rows), opens it, toggles
the panel, clicks "Read File", checks the auto `SELECT * FROM THIS` grid, runs
a WHERE query via the query box + Execute, toggles the panel away, closes its
tab.

## Expected PASS list (11) — validated 2026-12-28, ALL PASS

- DOOPEN cq.csv
- menu 'Toggle CSV Query window' invoked
- query panel visible (Read File button on screen)
- CqTableView grid present
- grid shows 3 data rows
- grid shows 2 data columns (row numbers are OFF by default — context-menu toggle)
- query box auto-filled with 'SELECT * FROM THIS'
- Execute button found
- WHERE query: 2 rows
- WHERE query: 1 column 'name'
- panel hidden after second toggle

RESULT: ALL PASS

## Cleanup

Remove `plugins/CqProbe/`, `/tmp/claude-502/g08f-probe/cq-*`. The plugin
persists its settings XML via NPPM_GETPLUGINSCONFIGDIR — remove
`plugins/Config/CsvQuery.xml` if present for a pristine state.

## Manual checks for the visual pass

Panel docking side memory, toolbar icon (light/dark), context menu (Copy /
Copy with headers / Create new CSV / Show row numbers), Manual parse settings
dialog, Settings dialog, About.

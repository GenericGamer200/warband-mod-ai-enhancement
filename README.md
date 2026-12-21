# AI Enhancement (WSE2)

An AI combat and tactical enhancement mod for **Mount & Blade: Warband** running on **WSE2**. Inspired by **Doghotel's Brainy Bots**, this project takes a different architectural approach by keeping combat AI and configuration logic in Lua (`main.lua`) rather than relying on invasive Module System `.txt` merges across every mod file.

## Where Should You Be?

- **Players looking to install the mod:** Head back to the [ModDB download page](https://www.moddb.com/mods/your-mod-slug) and use the packaged installer so you get a ready-to-play release.
- **Bug reports:** Open a report in the **Issues** tab with your WSE2 version, target module name, reproduction steps, and `rgl_log.txt` (found in the same directory as the Warband and WSE2 launcher). Diagnostic telemetry is logged automatically even with `debug_messages = false`.
- **Modders & contributors:** You are in the right place. Feel free to inspect, fork, and extend the scripts here.

## Architecture Overview

- **`main.lua`**: Standalone combat and tactical systems (Utility AI planner, action sequences, behavior tree defense/dodging, gang-up limiter, O(N) spatial grid lookup, open-field steering, and anti-standoff watchdog), with auto-detection for module data (`actions.txt`, `mission_templates.txt`), dynamic troop stat calibration, and always-on `rgl_log.txt` diagnostics/error tracking. All settings are configured directly in the `CFG` table at the top of the file.
- **`installer.py`**: Tkinter-based installer utility that auto-detects Warband module folders, optionally backs up existing files (`.bak`), supports updating/removing installs, and deploys `main.lua` and `msfiles/` into `<Module>/lua/`.

## Notes & Compatibility

- Designed for WSE2 module layouts where scripts reside under `<Module>/lua/`.
- Avoids broad `.txt` patching conflicts common to multi-file mergers, though behavior can still vary across heavily customized overhaul modules.
- The Anti-Standoff Watchdog only runs in field battles (`lead_charge` and `quick_battle_battle`) and skips the player's team while the player is alive.
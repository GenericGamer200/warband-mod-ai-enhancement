# AI Enhancement (WSE2)

An AI combat and tactical enhancement mod for **Mount & Blade: Warband** running on **WSE2**. Inspired by **Doghotel's Brainy Bots**, this project takes a different architectural approach by keeping combat AI and configuration logic in Lua (`main.lua`) rather than relying on invasive Module System `.txt` merges across every mod file.

## Where Should You Be?

- **Players looking to install the mod:** Head back to the [ModDB download page](https://www.moddb.com/mods/ai-enhancement-mod) and use the packaged installer so you get a ready-to-play release.
- **Bug reports:** Open a report in the **Issues** tab with your WSE2 version, target module name, reproduction steps, and `rgl_log.txt` (found in the same directory as the Warband and WSE2 launcher). Diagnostic telemetry is logged automatically even with `debug_messages = false`.
- **Modders** You are in the right place. Feel free to inspect, fork, and extend the scripts here.

## Notes & Compatibility

Designed for WSE2 module layouts where scripts reside under `<Module>/lua/`.

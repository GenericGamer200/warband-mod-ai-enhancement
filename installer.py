"""
AI Enhancement Mod Installer (Mount & Blade: Warband - WSE2)
Copies main.lua and gui.lua into <Module>/lua/.
Works both as a standalone Python script and bundled via PyInstaller (--onefile).
"""

import os
import shutil
import sys
from pathlib import Path
import tkinter as tk
from tkinter import filedialog, messagebox, ttk


FILES_TO_INSTALL = ("main.lua", "gui.lua")

COMMON_MODULES_PATHS = [
    r"C:\Program Files (x86)\Steam\steamapps\common\MountBlade Warband\Modules",
    r"C:\Program Files\Steam\steamapps\common\MountBlade Warband\Modules",
    r"D:\Steam\steamapps\common\MountBlade Warband\Modules",
    r"D:\SteamLibrary\steamapps\common\MountBlade Warband\Modules",
    r"E:\Steam\steamapps\common\MountBlade Warband\Modules",
    r"E:\SteamLibrary\steamapps\common\MountBlade Warband\Modules",
]


def resource_path(filename: str) -> Path:
    """Return path to bundled resource (PyInstaller _MEIPASS) or script directory."""
    if getattr(sys, "frozen", False) and hasattr(sys, "_MEIPASS"):
        base = Path(sys._MEIPASS)
    else:
        base = Path(__file__).resolve().parent
    return base / filename


def find_modules_dir() -> Path | None:
    """Auto-detect the Mount & Blade Warband Modules folder."""
    for p in COMMON_MODULES_PATHS:
        path = Path(p)
        if path.is_dir():
            return path
    return None


def list_modules(modules_dir: Path) -> list[str]:
    """List subfolders inside Modules/."""
    if not modules_dir.is_dir():
        return []
    return sorted(
        d.name for d in modules_dir.iterdir()
        if d.is_dir() and not d.name.startswith(".")
    )


class InstallerApp(tk.Tk):
    def __init__(self) -> None:
        super().__init__()
        self.title("AI Enhancement Installer (WSE2)")
        self.geometry("520x270")
        self.resizable(False, False)

        self.modules_dir_var = tk.StringVar()
        self.module_var = tk.StringVar()
        self.backup_var = tk.BooleanVar(value=True)
        self.status_var = tk.StringVar(value="Ready to install.")

        self._build_ui()

        detected = find_modules_dir()
        if detected:
            self.modules_dir_var.set(str(detected))
            self._refresh_modules()

    def _build_ui(self) -> None:
        pad = {"padx": 14, "pady": 6}

        header = ttk.Label(
            self,
            text="AI Enhancement Mod — WSE2 Installer",
            font=("Segoe UI", 12, "bold"),
        )
        header.pack(anchor="w", padx=14, pady=(14, 2))

        sub = ttk.Label(
            self,
            text="Select your Warband Modules folder and target module, then click Install.",
            font=("Segoe UI", 9),
        )
        sub.pack(anchor="w", padx=14, pady=(0, 8))

        # Modules folder picker
        dir_frame = ttk.Frame(self)
        dir_frame.pack(fill="x", **pad)
        ttk.Label(dir_frame, text="Modules folder:").pack(anchor="w")

        row = ttk.Frame(dir_frame)
        row.pack(fill="x", pady=(2, 0))
        ttk.Entry(row, textvariable=self.modules_dir_var).pack(
            side="left", fill="x", expand=True, padx=(0, 6)
        )
        ttk.Button(row, text="Browse...", command=self._browse_modules_dir).pack(
            side="right"
        )

        # Target module dropdown
        mod_frame = ttk.Frame(self)
        mod_frame.pack(fill="x", **pad)
        ttk.Label(mod_frame, text="Target module:").pack(anchor="w")
        self.mod_combo = ttk.Combobox(
            mod_frame, textvariable=self.module_var, state="readonly"
        )
        self.mod_combo.pack(fill="x", pady=(2, 0))

        # Backup option
        ttk.Checkbutton(
            self,
            text="Backup existing main.lua / gui.lua (.bak) before overwriting",
            variable=self.backup_var,
        ).pack(anchor="w", padx=14, pady=(4, 2))

        # Status & buttons
        btn_frame = ttk.Frame(self)
        btn_frame.pack(fill="x", padx=14, pady=(10, 6))
        ttk.Label(btn_frame, textvariable=self.status_var).pack(side="left")
        ttk.Button(btn_frame, text="Install", command=self._install).pack(side="right")

    def _browse_modules_dir(self) -> None:
        selected = filedialog.askdirectory(
            title="Select MountBlade Warband Modules folder"
        )
        if selected:
            self.modules_dir_var.set(selected)
            self._refresh_modules()

    def _refresh_modules(self) -> None:
        modules_dir = Path(self.modules_dir_var.get().strip())
        mods = list_modules(modules_dir)
        self.mod_combo["values"] = mods
        if mods:
            if self.module_var.get() not in mods:
                self.module_var.set(mods[0])
            self.status_var.set(f"Found {len(mods)} module(s).")
        else:
            self.module_var.set("")
            self.status_var.set("No modules found in folder.")

    def _install(self) -> None:
        modules_dir_str = self.modules_dir_var.get().strip()
        mod_name = self.module_var.get().strip()

        if not modules_dir_str or not mod_name:
            messagebox.showwarning(
                "Missing Selection",
                "Please select both the Modules folder and a target module.",
            )
            return

        target_lua_dir = Path(modules_dir_str) / mod_name / "lua"
        if not target_lua_dir.parent.is_dir():
            messagebox.showerror(
                "Invalid Module",
                f"Module folder not found:\n{target_lua_dir.parent}",
            )
            return

        # Verify source files exist (works both bundled and unbundled)
        missing = [f for f in FILES_TO_INSTALL if not resource_path(f).is_file()]
        if missing:
            messagebox.showerror(
                "Missing Files",
                "Could not find required files next to installer:\n"
                + "\n".join(missing),
            )
            return

        try:
            target_lua_dir.mkdir(parents=True, exist_ok=True)
            for filename in FILES_TO_INSTALL:
                src = resource_path(filename)
                dst = target_lua_dir / filename
                if self.backup_var.get() and dst.is_file():
                    shutil.copy2(dst, dst.with_suffix(dst.suffix + ".bak"))
                shutil.copy2(src, dst)
        except Exception as exc:
            messagebox.showerror("Install Failed", str(exc))
            self.status_var.set("Install failed.")
            return

        self.status_var.set(f"Installed to {mod_name}\\lua\\")
        messagebox.showinfo(
            "Install Complete",
            f"AI Enhancement installed successfully!\n\n"
            f"Destination:\n{target_lua_dir}\n\n"
            f"In battle, press Page Down or F7 to open the config menu.",
        )


if __name__ == "__main__":
    app = InstallerApp()
    app.mainloop()

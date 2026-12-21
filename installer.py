"""
AI Enhancement Mod Installer (Mount & Blade: Warband - WSE2)
Copies main.lua and the msfiles/ folder (with all contents) into <Module>/lua/,
detects existing installs, switches Install/Update label, and supports removing the mod.
Works both as a standalone Python script and bundled via PyInstaller (--onefile).
"""

import shutil
import sys
from pathlib import Path
import tkinter as tk
from tkinter import filedialog, messagebox, ttk


FILES_TO_INSTALL = ("main.lua",)
FOLDERS_TO_INSTALL = ("msfiles",)
OPTIONAL_MOD_FILES = ("ai_user_cfg.lua",)

COMMON_MODULES_PATHS = [
    r"C:\Program Files (x86)\Steam\steamapps\common\MountBlade Warband\Modules",
    r"C:\Program Files\Steam\steamapps\common\MountBlade Warband\Modules",
    r"D:\Steam\steamapps\common\MountBlade Warband\Modules",
    r"D:\SteamLibrary\steamapps\common\MountBlade Warband\Modules",
    r"E:\Steam\steamapps\common\MountBlade Warband\Modules",
    r"E:\SteamLibrary\steamapps\common\MountBlade Warband\Modules",
]


def resource_path(rel_path: str) -> Path:
    """Return path to bundled resource (PyInstaller _MEIPASS) or script directory."""
    if getattr(sys, "frozen", False) and hasattr(sys, "_MEIPASS"):
        base = Path(sys._MEIPASS)
    else:
        base = Path(__file__).resolve().parent
    return base / rel_path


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
        self.geometry("540x295")
        self.resizable(False, False)

        self.modules_dir_var = tk.StringVar()
        self.module_var = tk.StringVar()
        self.backup_var = tk.BooleanVar(value=True)
        self.remove_cfg_var = tk.BooleanVar(value=False)
        self.status_var = tk.StringVar(value="Ready to install.")

        self._build_ui()

        detected = find_modules_dir()
        if detected:
            self.modules_dir_var.set(str(detected))
            self._refresh_modules()

    def _build_ui(self) -> None:
        pad = {"padx": 14, "pady": 5}

        header = ttk.Label(
            self,
            text="AI Enhancement Mod — WSE2 Installer",
            font=("Segoe UI", 12, "bold"),
        )
        header.pack(anchor="w", padx=14, pady=(14, 2))

        sub = ttk.Label(
            self,
            text="Select your Warband Modules folder and target module to install, update, or remove.",
            font=("Segoe UI", 9),
        )
        sub.pack(anchor="w", padx=14, pady=(0, 6))

        # Modules folder picker
        dir_frame = ttk.Frame(self)
        dir_frame.pack(fill="x", **pad)
        ttk.Label(dir_frame, text="Modules folder:").pack(anchor="w")

        row = ttk.Frame(dir_frame)
        row.pack(fill="x", pady=(2, 0))
        self.dir_entry = ttk.Entry(row, textvariable=self.modules_dir_var)
        self.dir_entry.pack(side="left", fill="x", expand=True, padx=(0, 6))
        self.dir_entry.bind("<FocusOut>", lambda _e: self._refresh_modules())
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
        self.mod_combo.bind("<<ComboboxSelected>>", lambda _e: self._sync_module_state())

        # Options
        ttk.Checkbutton(
            self,
            text="Backup existing main.lua / msfiles (.bak) before overwriting",
            variable=self.backup_var,
        ).pack(anchor="w", padx=14, pady=(4, 0))

        ttk.Checkbutton(
            self,
            text="Also delete ai_user_cfg.lua when removing the mod",
            variable=self.remove_cfg_var,
        ).pack(anchor="w", padx=14, pady=(2, 4))

        # Status & buttons
        btn_frame = ttk.Frame(self)
        btn_frame.pack(fill="x", padx=14, pady=(10, 6))
        ttk.Label(btn_frame, textvariable=self.status_var).pack(side="left")

        self.remove_btn = ttk.Button(
            btn_frame, text="Remove", command=self._remove_mod, state="disabled"
        )
        self.remove_btn.pack(side="right", padx=(6, 0))

        self.install_btn = ttk.Button(
            btn_frame, text="Install", command=self._install, state="disabled"
        )
        self.install_btn.pack(side="right")

    def _target_lua_dir(self) -> Path | None:
        modules_dir_str = self.modules_dir_var.get().strip()
        mod_name = self.module_var.get().strip()
        if not modules_dir_str or not mod_name:
            return None
        mod_dir = Path(modules_dir_str) / mod_name
        if not mod_dir.is_dir():
            return None
        return mod_dir / "lua"

    def _detect_installed_items(self, lua_dir: Path) -> tuple[list[str], list[str]]:
        if not lua_dir.is_dir():
            return [], []
        files = [f for f in FILES_TO_INSTALL if (lua_dir / f).is_file()]
        folders = [d for d in FOLDERS_TO_INSTALL if (lua_dir / d).is_dir()]
        return files, folders

    def _sync_module_state(self) -> None:
        lua_dir = self._target_lua_dir()
        if lua_dir is None:
            self.install_btn.configure(text="Install", state="disabled")
            self.remove_btn.configure(state="disabled")
            self.status_var.set("Select a valid module.")
            return

        present_files, present_folders = self._detect_installed_items(lua_dir)
        total_present = len(present_files) + len(present_folders)
        total_expected = len(FILES_TO_INSTALL) + len(FOLDERS_TO_INSTALL)
        mod_name = self.module_var.get().strip()

        self.install_btn.configure(state="normal")
        if total_present == total_expected:
            self.install_btn.configure(text="Update")
            self.remove_btn.configure(state="normal")
            self.status_var.set(f"Installed in {mod_name}\\lua\\")
        elif total_present > 0:
            items = present_files + [f"{d}\\" for d in present_folders]
            self.install_btn.configure(text="Update")
            self.remove_btn.configure(state="normal")
            self.status_var.set(f"Partial install ({', '.join(items)})")
        else:
            self.install_btn.configure(text="Install")
            self.remove_btn.configure(state="disabled")
            self.status_var.set(f"Not installed in {mod_name}")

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
        else:
            self.module_var.set("")
        self._sync_module_state()

    def _install(self) -> None:
        modules_dir_str = self.modules_dir_var.get().strip()
        mod_name = self.module_var.get().strip()
        target_lua_dir = self._target_lua_dir()

        if not modules_dir_str or not mod_name or target_lua_dir is None:
            messagebox.showwarning(
                "Missing Selection",
                "Please select both a valid Modules folder and target module.",
            )
            return

        present_files, present_folders = self._detect_installed_items(target_lua_dir)
        was_update = (len(present_files) + len(present_folders)) > 0

        missing_files = [f for f in FILES_TO_INSTALL if not resource_path(f).is_file()]
        missing_folders = [
            f"{d}/" for d in FOLDERS_TO_INSTALL if not resource_path(d).is_dir()
        ]
        missing = missing_files + missing_folders
        if missing:
            messagebox.showerror(
                "Missing Files",
                "Could not find required files/folders next to installer:\n"
                + "\n".join(missing),
            )
            return

        try:
            target_lua_dir.mkdir(parents=True, exist_ok=True)

            # Copy individual files
            for filename in FILES_TO_INSTALL:
                src = resource_path(filename)
                dst = target_lua_dir / filename
                if self.backup_var.get() and dst.is_file():
                    shutil.copy2(dst, dst.with_suffix(dst.suffix + ".bak"))
                shutil.copy2(src, dst)

            # Copy folders and all their contents recursively
            for foldername in FOLDERS_TO_INSTALL:
                src_dir = resource_path(foldername)
                dst_dir = target_lua_dir / foldername
                if dst_dir.is_dir():
                    if self.backup_var.get():
                        bak_dir = target_lua_dir / f"{foldername}.bak"
                        if bak_dir.is_dir():
                            shutil.rmtree(bak_dir)
                        shutil.copytree(dst_dir, bak_dir)
                    shutil.rmtree(dst_dir)
                shutil.copytree(src_dir, dst_dir)
        except Exception as exc:
            messagebox.showerror("Install Failed", str(exc))
            self.status_var.set("Install failed.")
            return

        self._sync_module_state()
        action = "updated" if was_update else "installed"
        messagebox.showinfo(
            "Complete",
            f"AI Enhancement {action} successfully!\n\n"
            f"Destination:\n{target_lua_dir}\n\n"
            f"Installed: main.lua and msfiles\\",
        )

    def _remove_mod(self) -> None:
        mod_name = self.module_var.get().strip()
        target_lua_dir = self._target_lua_dir()
        if not mod_name or target_lua_dir is None or not target_lua_dir.is_dir():
            return

        present_files, present_folders = self._detect_installed_items(target_lua_dir)
        cfg_targets = [
            target_lua_dir / f
            for f in OPTIONAL_MOD_FILES
            if (target_lua_dir / f).is_file()
        ]

        if not present_files and not present_folders and not cfg_targets:
            messagebox.showinfo("Nothing to Remove", "Mod files were not found.")
            self._sync_module_state()
            return

        confirm_lines = [f"Remove AI Enhancement from {mod_name}\\lua\\?"]
        if present_files:
            confirm_lines.append("Files: " + ", ".join(present_files))
        if present_folders:
            confirm_lines.append(
                "Folders: " + ", ".join(f"{d}\\" for d in present_folders)
            )
        if self.remove_cfg_var.get() and cfg_targets:
            confirm_lines.append(
                "Config: " + ", ".join(p.name for p in cfg_targets)
            )

        if not messagebox.askyesno("Confirm Removal", "\n".join(confirm_lines)):
            return

        removed = []
        try:
            for filename in present_files:
                p = target_lua_dir / filename
                p.unlink()
                removed.append(filename)

            for foldername in present_folders:
                d = target_lua_dir / foldername
                shutil.rmtree(d)
                removed.append(f"{foldername}\\")

            if self.remove_cfg_var.get():
                for p in cfg_targets:
                    p.unlink()
                    removed.append(p.name)

            # Clean up lua/ only if nothing remains inside it
            if target_lua_dir.is_dir() and not any(target_lua_dir.iterdir()):
                target_lua_dir.rmdir()
        except Exception as exc:
            messagebox.showerror("Remove Failed", str(exc))
            self.status_var.set("Remove failed.")
            return

        self._sync_module_state()
        messagebox.showinfo(
            "Removed",
            "Removed from " + f"{mod_name}\\lua\\:\n" + "\n".join(removed),
        )


if __name__ == "__main__":
    app = InstallerApp()
    app.mainloop()
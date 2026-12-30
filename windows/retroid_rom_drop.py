"""Retroid ROM Drop for Windows — v1.1.5

Native-feeling dark-mode Windows GUI for copying ROMs to Retroid/Android
handheld SD cards over USB or Wi-Fi ADB, with feature parity to the macOS app.
"""

from __future__ import annotations

import hashlib
import json
import os
import queue as std_queue
import re
import shutil
import subprocess
import sys
import threading
import time
import uuid
from dataclasses import dataclass, field
from pathlib import Path
from tkinter import filedialog, messagebox
import tkinter as tk
from tkinter import ttk

try:
    import customtkinter as ctk
    HAS_CTK = True
except ImportError:
    HAS_CTK = False

APP_VERSION = "1.1.5"
NO_WINDOW = subprocess.CREATE_NO_WINDOW if sys.platform == "win32" else 0

FRIENDLY_NAMES: dict[str, str] = {
    "ps2": "PlayStation 2",
    "psx": "PlayStation (PS1)",
    "psx/ps1": "PlayStation (PS1 / bin-cue)",
    "psp": "PlayStation Portable",
    "gc": "GameCube",
    "wii": "Wii",
    "n64": "Nintendo 64",
    "nds": "Nintendo DS",
    "n3ds": "Nintendo 3DS",
    "snes": "Super Nintendo (SNES)",
    "sfc": "Super Famicom",
    "nes": "Nintendo (NES)",
    "famicom": "Famicom",
    "gba": "Game Boy Advance",
    "gbc": "Game Boy Color",
    "gb": "Game Boy",
    "genesis": "Sega Genesis",
    "megadrive": "Sega Mega Drive",
    "segacd": "Sega CD",
    "gamegear": "Game Gear",
    "dreamcast": "Dreamcast",
    "saturn": "Sega Saturn",
    "mame": "Arcade (MAME)",
    "mame/mame2003": "Arcade (MAME 2003)",
    "neogeo": "Neo Geo",
    "cps1": "Capcom CPS-1",
    "cps2": "Capcom CPS-2",
    "cps3": "Capcom CPS-3",
    "pcengine": "PC Engine / TurboGrafx-16",
    "atarijaguar": "Atari Jaguar",
    "switch": "Nintendo Switch",
    "scummvm": "ScummVM",
    "pico-8": "PICO-8",
}

COMMON_SYSTEMS = list(FRIENDLY_NAMES.keys())

EXT_TO_SYSTEM: dict[str, str] = {
    ".gba": "gba",
    ".gbc": "gbc",
    ".gb": "gb",
    ".sfc": "snes",
    ".smc": "snes",
    ".nes": "nes",
    ".fds": "nes",
    ".n64": "n64",
    ".z64": "n64",
    ".v64": "n64",
    ".nds": "nds",
    ".3ds": "n3ds",
    ".cci": "n3ds",
    ".cia": "n3ds",
    ".rvz": "gc",
    ".gcm": "gc",
    ".wbfs": "wii",
    ".cso": "psp",
    ".pbp": "psx",
    ".cdi": "dreamcast",
    ".gdi": "dreamcast",
    ".md": "genesis",
    ".gen": "genesis",
    ".gg": "gamegear",
    ".pce": "pcengine",
    ".j64": "atarijaguar",
    ".nsp": "switch",
    ".xci": "switch",
    ".p8": "pico-8",
}


def format_bytes(num: int) -> str:
    val = float(num)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if abs(val) < 1024.0 or unit == "TB":
            if unit in ("B", "KB"):
                return f"{val:.0f} {unit}"
            return f"{val:.1f} {unit}"
        val /= 1024.0
    return f"{num} B"


def format_eta(seconds: float) -> str:
    total = int(round(seconds))
    if total <= 1:
        return "almost done"
    if total < 60:
        return f"~{total}s left"
    m, s = divmod(total, 60)
    if m < 60:
        return f"~{m}m {s}s left" if s else f"~{m}m left"
    h, rem_m = divmod(m, 60)
    return f"~{h}h {rem_m}m left"


def is_junk(path: Path) -> bool:
    name = path.name
    return name.startswith("._") or name in (".DS_Store", ".Spotlight-V100", ".Trashes", "Thumbs.db")


def detect_iso_system(path: Path) -> str | None:
    try:
        with path.open("rb") as f:
            data = f.read(0x9000)
        if len(data) < 0x20:
            return None
        if data[0x18:0x1C] == b"\x5D\x1C\x9E\xA3":
            return "wii"
        if data[0x1C:0x20] == b"\xC2\x33\x9F\x3D":
            return "gc"
        if len(data) >= 0x8050:
            pvd = data[0x8000:0x8050].decode("utf-8", errors="ignore").upper()
            if "PSP GAME" in pvd:
                return "psp"
            if "PLAYSTATION" in pvd:
                return "ps2"
    except OSError:
        return None
    return None


def guess_system(path: Path, fallback: str) -> str:
    ext = path.suffix.lower()
    if ext == ".iso":
        return detect_iso_system(path) or fallback
    return EXT_TO_SYSTEM.get(ext, fallback)


def display_label(folder: str) -> str:
    name = FRIENDLY_NAMES.get(folder)
    return f"{name}  ({folder})" if name else folder


def parse_system_from_label(label: str) -> str:
    if not label or label.startswith("—"):
        return ""
    m = re.search(r"\(([^()]+)\)\s*$", label)
    return m.group(1) if m else label


def config_path() -> Path:
    base = Path(os.environ.get("APPDATA") or Path.home() / ".config") / "RetroidROMDrop"
    base.mkdir(parents=True, exist_ok=True)
    return base / "config.json"


def load_config() -> dict:
    p = config_path()
    if p.exists():
        try:
            return json.loads(p.read_text(encoding="utf-8"))
        except Exception:
            pass
    return {}


def save_config(cfg: dict) -> None:
    try:
        config_path().write_text(json.dumps(cfg, indent=2), encoding="utf-8")
    except Exception:
        pass


def find_adb() -> str | None:
    found = shutil.which("adb")
    if found:
        return found
    candidates = [
        Path(os.environ.get("LOCALAPPDATA", "")) / "Android" / "Sdk" / "platform-tools" / "adb.exe",
        Path("C:/platform-tools/adb.exe"),
        Path("C:/adb/adb.exe"),
        Path(os.environ.get("USERPROFILE", "")) / "platform-tools" / "adb.exe",
        Path("/opt/homebrew/bin/adb"),
        Path("/usr/local/bin/adb"),
    ]
    for c in candidates:
        if c.is_file():
            return str(c)
    return None


def local_sha256(path: Path, full: bool = True) -> str | None:
    try:
        h = hashlib.sha256()
        with path.open("rb") as f:
            if full:
                while chunk := f.read(1024 * 1024):
                    h.update(chunk)
            else:
                h.update(f.read(1024 * 1024))
        return h.hexdigest()
    except OSError:
        return None


@dataclass
class ADBDevice:
    serial: str
    model: str
    conn_type: str

    @property
    def display_name(self) -> str:
        return f"{self.model.replace('_', ' ')} ({self.conn_type})"


@dataclass
class StorageInfo:
    sd_root: str
    roms_path: str
    used: str
    free: str
    total: str
    used_pct: str


@dataclass
class QueuedROM:
    id: str
    local_path: Path
    relative_path: str
    size_bytes: int
    target_system: str
    status: str = "queued"  # queued | transferring | done | failed | skipped
    status_detail: str = ""
    progress: float = 0.0
    speed_text: str = ""


class ADBClient:
    def __init__(self) -> None:
        self.adb = find_adb()
        self._active_proc: subprocess.Popen | None = None
        self._lock = threading.Lock()

    def run(self, args: list[str], timeout: int = 30) -> tuple[int, str]:
        if not self.adb:
            return (-1, "adb not found")
        try:
            res = subprocess.run(
                [self.adb, *args],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                encoding="utf-8",
                errors="replace",
                timeout=timeout,
                creationflags=NO_WINDOW,
            )
            return (res.returncode, res.stdout)
        except Exception as e:
            return (-1, str(e))

    def discover_devices(self) -> list[ADBDevice]:
        _, out = self.run(["devices", "-l"])
        devices: list[ADBDevice] = []
        seen_models: set[str] = set()
        for line in out.splitlines():
            t = line.strip()
            if not t or t.startswith("List of") or t.startswith("*"):
                continue
            parts = t.split()
            if len(parts) < 2 or parts[1] != "device":
                continue
            serial = parts[0]
            model = next((p[6:] for p in parts if p.startswith("model:")), "Android_Device")
            is_mdns = "._adb-tls-connect._tcp" in serial
            is_ip = ":" in serial and not is_mdns
            conn_type = "Wi-Fi" if (is_ip or is_mdns) else "USB"
            if is_mdns and f"{model}-wifi" in seen_models:
                continue
            if is_ip:
                seen_models.add(f"{model}-wifi")
            devices.append(ADBDevice(serial, model, conn_type))
        return devices

    def discover_mdns(self) -> list[tuple[str, str, str]]:
        _, out = self.run(["mdns", "services"])
        found: list[tuple[str, str, str]] = []
        for line in out.splitlines():
            t = line.strip()
            if not t or t.startswith("List of"):
                continue
            cols = t.split()
            if len(cols) >= 3:
                kind = "pairing" if "pairing" in cols[1] else "connect"
                found.append((cols[0], kind, cols[2]))
        return found

    def fetch_storage(self, serial: str) -> StorageInfo | None:
        _, out = self.run(["-s", serial, "shell", "ls -1 /storage/ | grep -vE '^(emulated|self)$'"])
        cards = [c.strip() for c in out.splitlines() if c.strip()]
        if not cards:
            return None
        sd_root = f"/storage/{cards[0]}"
        _, roms_out = self.run(["-s", serial, "shell", f"ls -d '{sd_root}/ROMs' '{sd_root}/ROMS' 2>/dev/null | head -n 1"])
        roms_path = roms_out.strip() or f"{sd_root}/ROMs"
        _, df_out = self.run(["-s", serial, "shell", f"df -h '{sd_root}' | tail -n 1"])
        cols = df_out.strip().split()
        total = cols[1] if len(cols) >= 2 else "?"
        used = cols[2] if len(cols) >= 3 else "?"
        free = cols[3] if len(cols) >= 4 else "?"
        pct = cols[4] if len(cols) >= 5 else "?"
        return StorageInfo(sd_root, roms_path, used, free, total, pct)

    def list_systems(self, serial: str, roms_path: str) -> list[str]:
        _, out = self.run(["-s", serial, "shell", f"ls -1 '{roms_path}' 2>/dev/null"])
        existing = {l.strip() for l in out.splitlines() if l.strip() and not l.strip().startswith(".")}
        merged = [s for s in COMMON_SYSTEMS if s.split("/")[0] in existing or not existing]
        for e in sorted(existing):
            if e not in merged:
                merged.append(e)
        return merged or COMMON_SYSTEMS

    def remote_size(self, serial: str, remote_path: str) -> int | None:
        safe = remote_path.replace("'", "'\\''")
        _, out = self.run(["-s", serial, "shell", f"stat -c%s '{safe}' 2>/dev/null"], timeout=15)
        val = out.strip()
        return int(val) if val.isdigit() else None

    def compare_with_remote(self, serial: str, local_path: Path, local_size: int, remote_path: str) -> tuple[bool, int, bool, str]:
        rsize = self.remote_size(serial, remote_path)
        if rsize is None:
            return (False, 0, False, "")
        if rsize != local_size:
            return (True, rsize, False, "Different file size")
        safe = remote_path.replace("'", "'\\''")
        if local_size <= 250 * 1024 * 1024:
            lhash = local_sha256(local_path, full=True)
            _, out = self.run(["-s", serial, "shell", f"sha256sum '{safe}' 2>/dev/null"], timeout=60)
            rhash = out.strip().split()[0] if out.strip() else None
            if lhash and rhash:
                same = lhash == rhash
                return (True, rsize, same, "Exact SHA-256 match" if same else "SHA-256 mismatch")
            return (True, rsize, True, "Same file size")
        lhead = local_sha256(local_path, full=False)
        _, out = self.run(["-s", serial, "shell", f"dd if='{safe}' bs=1048576 count=1 2>/dev/null | sha256sum 2>/dev/null"], timeout=30)
        rhead = out.strip().split()[0] if out.strip() else None
        if lhead and rhead:
            same = lhead == rhead
            return (True, rsize, same, "Same size & 1 MB header SHA-256" if same else "Header checksum mismatch")
        return (True, rsize, True, "Same file size")

    def clean_junk(self, serial: str, dir_path: str) -> int:
        safe = dir_path.replace("'", "'\\''")
        cmd = (
            f"count=$(find '{safe}' -maxdepth 2 -type f \\( -name '._*' -o -name '.DS_Store' \\) 2>/dev/null | wc -l); "
            f"find '{safe}' -maxdepth 2 -type f \\( -name '._*' -o -name '.DS_Store' \\) -print0 2>/dev/null | xargs -0 -P 4 -n 100 rm -f 2>/dev/null; "
            f"echo \"$count\""
        )
        _, out = self.run(["-s", serial, "shell", cmd], timeout=120)
        val = out.strip().splitlines()[-1].strip() if out.strip() else "0"
        return int(val) if val.isdigit() else 0

    def list_files(self, serial: str, dir_path: str) -> list[str]:
        safe = dir_path.replace("'", "'\\''")
        _, out = self.run(["-s", serial, "shell", f"ls -1A '{safe}' 2>/dev/null | grep -vE '^(\\._|\\.DS_Store$)' | head -n 300"])
        return [l.strip() for l in out.splitlines() if l.strip()]

    def cancel_active(self) -> None:
        with self._lock:
            if self._active_proc is not None:
                try:
                    self._active_proc.terminate()
                except Exception:
                    pass
                self._active_proc = None

    def push_file(
        self,
        serial: str,
        local_path: Path,
        expected_bytes: int,
        remote_dir: str,
        remote_file: str,
        on_progress,
    ) -> tuple[int, str]:
        if not self.adb:
            return (-1, "adb not found")
        safe_dir = remote_dir.replace("'", "'\\''")
        self.run(["-s", serial, "shell", f"mkdir -p '{safe_dir}'"])

        stop_poll = threading.Event()
        start_time = time.monotonic()

        def poll() -> None:
            best = 0.0
            while not stop_poll.wait(0.8):
                rbytes = self.remote_size(serial, remote_file)
                if rbytes is not None and expected_bytes > 0:
                    pct = min(max(rbytes / expected_bytes, 0.0), 0.99)
                    if pct >= best:
                        best = pct
                        elapsed = time.monotonic() - start_time
                        on_progress(pct, rbytes, elapsed)

        poller = threading.Thread(target=poll, daemon=True)
        poller.start()

        output_lines: list[str] = []
        rc = -1
        try:
            proc = subprocess.Popen(
                [self.adb, "-s", serial, "push", "-p", str(local_path), remote_file],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                encoding="utf-8",
                errors="replace",
                creationflags=NO_WINDOW,
            )
            with self._lock:
                self._active_proc = proc
            assert proc.stdout is not None
            for line in proc.stdout:
                output_lines.append(line)
            proc.wait()
            rc = proc.returncode
        except Exception as e:
            output_lines.append(str(e))
        finally:
            stop_poll.set()
            with self._lock:
                self._active_proc = None

        if rc == 0:
            on_progress(1.0, expected_bytes, time.monotonic() - start_time)
        return (rc, "".join(output_lines))


class RetroidROMDropApp:
    def __init__(self) -> None:
        self.adb = ADBClient()
        self.cfg = load_config()
        self.ui_queue: std_queue.Queue = std_queue.Queue()

        self.devices: list[ADBDevice] = []
        self.mdns: list[tuple[str, str, str]] = []
        self.selected_serial: str = ""
        self.storage: StorageInfo | None = None
        self.system_folders: list[str] = list(COMMON_SYSTEMS)
        self.items: list[QueuedROM] = []
        self.is_transferring = False
        self.cancel_requested = False
        self.skip_all_identical = False

        if HAS_CTK:
            ctk.set_appearance_mode("dark")
            ctk.set_default_color_theme("blue")
            self.root = ctk.CTk()
        else:
            self.root = tk.Tk()
            self.root.configure(bg="#1E1F24")

        self.root.title(f"Retroid ROM Drop v{APP_VERSION}")
        self.root.geometry("880x600")
        self.root.minsize(780, 520)

        icon_ico = Path(__file__).parent / "app_icon.ico"
        if icon_ico.exists():
            try:
                self.root.iconbitmap(str(icon_ico))
            except Exception:
                pass

        self.ip_var = tk.StringVar(value=self.cfg.get("last_address", ""))
        self.system_var = tk.StringVar(value="— Select a system —")
        self.subfolder_var = tk.StringVar(value="")
        self.auto_detect_var = tk.BooleanVar(value=True)
        self.status_var = tk.StringVar(value="Ready")
        self.device_label_var = tk.StringVar(value="Retroid Not Connected")
        self.device_sub_var = tk.StringVar(value="USB debugging or Wireless debugging")
        self.storage_var = tk.StringVar(value="")
        self.log_visible = False

        self._build_ui()
        self.root.after(100, self._drain_ui_queue)
        self.root.after(200, self.refresh_all)

    def _build_ui(self) -> None:
        # Top Header
        header = ctk.CTkFrame(self.root, corner_radius=0) if HAS_CTK else tk.Frame(self.root, bg="#25272E")
        header.pack(fill="x")

        row1 = ctk.CTkFrame(header, fg_color="transparent") if HAS_CTK else tk.Frame(header, bg="#25272E")
        row1.pack(fill="x", padx=14, pady=(10, 4))

        self.dot = tk.Label(row1, text="●", font=("Segoe UI", 14), fg="#F59E0B", bg="#25272E" if not HAS_CTK else self._frame_bg())
        self.dot.pack(side="left", padx=(0, 8))

        dev_box = ctk.CTkFrame(row1, fg_color="transparent") if HAS_CTK else tk.Frame(row1, bg="#25272E")
        dev_box.pack(side="left")
        self._label(dev_box, textvariable=self.device_label_var, bold=True).pack(anchor="w")
        self._label(dev_box, textvariable=self.device_sub_var, small=True, muted=True).pack(anchor="w")

        self._button(row1, "Refresh", self.refresh_all, width=84).pack(side="right", padx=(6, 0))
        self._button(row1, "Pair Wi-Fi", self.open_pair_dialog, width=92).pack(side="right", padx=(6, 0))
        self.storage_lbl = self._label(row1, textvariable=self.storage_var, small=True)
        self.storage_lbl.pack(side="right", padx=10)

        row2 = ctk.CTkFrame(header, fg_color="transparent") if HAS_CTK else tk.Frame(header, bg="#25272E")
        row2.pack(fill="x", padx=14, pady=(2, 10))

        self._label(row2, text="Local IP:Port", small=True, muted=True).pack(side="left", padx=(0, 6))
        self._entry(row2, self.ip_var, width=180, placeholder="192.168.x.x:port").pack(side="left", padx=(0, 6))
        self._button(row2, "Connect", self.connect_manual, width=80).pack(side="left", padx=(0, 10))

        self._button(row2, "Open ES-DE", self.launch_esde, width=100).pack(side="right", padx=(6, 0))
        self._button(row2, "Clean ._*", self.clean_junk, width=84).pack(side="right", padx=(6, 0))
        self._button(row2, "Browse", self.browse_remote, width=76).pack(side="right", padx=(6, 0))

        # Destination Bar
        dest = ctk.CTkFrame(self.root, corner_radius=0) if HAS_CTK else tk.Frame(self.root, bg="#1E2026")
        dest.pack(fill="x", pady=(1, 0))
        drow = ctk.CTkFrame(dest, fg_color="transparent") if HAS_CTK else tk.Frame(dest, bg="#1E2026")
        drow.pack(fill="x", padx=14, pady=8)

        self._label(drow, text="Target System:", small=True, bold=True).pack(side="left", padx=(0, 8))
        vals = ["— Select a system —"] + [display_label(s) for s in self.system_folders]
        if HAS_CTK:
            self.sys_menu = ctk.CTkOptionMenu(
                drow,
                variable=self.system_var,
                values=vals,
                width=270,
                command=lambda _v: self.auto_assign_unassigned(),
            )
            self.sys_menu.pack(side="left", padx=(0, 8))
        else:
            self.sys_menu = ttk.Combobox(drow, textvariable=self.system_var, values=vals, width=32, state="readonly")
            self.sys_menu.bind("<<ComboboxSelected>>", lambda _e: self.auto_assign_unassigned())
            self.sys_menu.pack(side="left", padx=(0, 8))

        self._entry(drow, self.subfolder_var, width=140, placeholder="Optional subfolder").pack(side="left", padx=(0, 10))
        if HAS_CTK:
            ctk.CTkCheckBox(drow, text="Auto-detect (incl. .iso)", variable=self.auto_detect_var).pack(side="left")
        else:
            tk.Checkbutton(drow, text="Auto-detect (incl. .iso)", variable=self.auto_detect_var, bg="#1E2026", fg="white", selectcolor="#1E2026").pack(side="left")

        self._button(drow, "Apply to Queued", self.apply_system_to_all, width=124).pack(side="right")

        # Queue area
        self.queue_container = ctk.CTkScrollableFrame(self.root) if HAS_CTK else tk.Frame(self.root, bg="#191A1F")
        self.queue_container.pack(fill="both", expand=True, padx=14, pady=10)
        self._render_queue()

        # Collapsible Log Drawer
        self.log_box = ctk.CTkTextbox(self.root, height=110, font=("Consolas", 11)) if HAS_CTK else tk.Text(self.root, height=6, bg="#111216", fg="#A1A1AA", font=("Consolas", 10))

        # Footer Bar
        footer = ctk.CTkFrame(self.root, corner_radius=0) if HAS_CTK else tk.Frame(self.root, bg="#25272E")
        footer.pack(fill="x")
        frow = ctk.CTkFrame(footer, fg_color="transparent") if HAS_CTK else tk.Frame(footer, bg="#25272E")
        frow.pack(fill="x", padx=14, pady=10)

        self.status_lbl = self._label(frow, textvariable=self.status_var, small=True, muted=True)
        self.status_lbl.pack(side="left", fill="x", expand=True)

        self.push_btn = self._button(frow, "Connect Retroid to Push", self.start_transfer, primary=True, width=190)
        self.push_btn.pack(side="right", padx=(6, 0))

        self.cancel_btn = self._button(frow, "Cancel", self.cancel_transfer, danger=True, width=90)
        self.retry_btn = self._button(frow, "Retry Failed", self.retry_failed, width=116)

        self._button(frow, "Clear Done", self.clear_done, width=88).pack(side="right", padx=(6, 0))
        self._button(frow, "Add Files…", self.pick_files, width=92).pack(side="right", padx=(6, 0))
        self._button(frow, "Add Folder…", self.pick_folder, width=98).pack(side="right", padx=(6, 0))
        self._button(frow, "Log", self.toggle_log, width=54).pack(side="right", padx=(6, 0))

        self._update_footer_buttons()

    # Tiny widget helpers (CustomTkinter with Tkinter fallback)
    def _frame_bg(self) -> str:
        return "#2B2B2B"

    def _label(self, parent, text="", textvariable=None, bold=False, small=False, muted=False):
        size = 11 if small else 13
        weight = "bold" if bold else "normal"
        color = "#9CA3AF" if muted else "#F3F4F6"
        if HAS_CTK:
            return ctk.CTkLabel(parent, text=text, textvariable=textvariable, font=("Segoe UI", size, weight), text_color=color)
        return tk.Label(parent, text=text, textvariable=textvariable, font=("Segoe UI", size, weight), fg=color, bg=parent.cget("bg"))

    def _button(self, parent, text, cmd, width=100, primary=False, danger=False):
        if HAS_CTK:
            kwargs = {"text": text, "command": cmd, "width": width}
            if danger:
                kwargs["fg_color"] = "#DC2626"
                kwargs["hover_color"] = "#B91C1C"
            elif not primary:
                kwargs["fg_color"] = "#374151"
                kwargs["hover_color"] = "#4B5563"
            return ctk.CTkButton(parent, **kwargs)
        bg = "#DC2626" if danger else ("#2563EB" if primary else "#374151")
        return tk.Button(parent, text=text, command=cmd, bg=bg, fg="white", relief="flat", padx=8, pady=4)

    def _entry(self, parent, var, width=160, placeholder=""):
        if HAS_CTK:
            return ctk.CTkEntry(parent, textvariable=var, width=width, placeholder_text=placeholder)
        return tk.Entry(parent, textvariable=var, width=max(10, width // 8), bg="#111216", fg="white", insertbackground="white")

    def log(self, msg: str) -> None:
        ts = time.strftime("%H:%M:%S")
        line = f"[{ts}] {msg}\n"
        self.ui_queue.put(("log", line))

    def _drain_ui_queue(self) -> None:
        try:
            while True:
                kind, payload = self.ui_queue.get_nowait()
                if kind == "log":
                    self.log_box.insert("end", payload)
                    self.log_box.see("end")
                elif kind == "fn":
                    payload()
        except std_queue.Empty:
            pass
        self.root.after(80, self._drain_ui_queue)

    def _on_ui(self, fn) -> None:
        self.ui_queue.put(("fn", fn))

    def toggle_log(self) -> None:
        if self.log_visible:
            self.log_box.pack_forget()
        else:
            self.log_box.pack(fill="x", padx=14, pady=(0, 8))
        self.log_visible = not self.log_visible

    def effective_target(self) -> str:
        sys_id = parse_system_from_label(self.system_var.get())
        if not sys_id:
            return ""
        sub = self.subfolder_var.get().strip(" /\\")
        return f"{sys_id}/{sub}" if sub else sys_id

    def refresh_all(self) -> None:
        if not self.adb.adb:
            self.status_var.set("adb not found — install Android Platform Tools and add to PATH.")
            self.log("Error: adb.exe not found on PATH.")
            return

        def worker() -> None:
            devices = self.adb.discover_devices()
            mdns = self.adb.discover_mdns()
            connect_svcs = [s for s in mdns if s[1] == "connect"]
            if not devices and connect_svcs:
                addr = connect_svcs[0][2]
                _, out = self.adb.run(["connect", addr])
                if "connected to" in out.lower() or "already connected" in out.lower():
                    self.log(f"Auto-connected to {addr}")
                    self.cfg["last_address"] = addr
                    save_config(self.cfg)
                    devices = self.adb.discover_devices()

            storage = None
            systems = list(COMMON_SYSTEMS)
            if devices:
                storage = self.adb.fetch_storage(devices[0].serial)
                if storage:
                    systems = self.adb.list_systems(devices[0].serial, storage.roms_path)

            def apply() -> None:
                self.devices = devices
                self.mdns = mdns
                if connect_svcs and not self.ip_var.get().strip():
                    self.ip_var.set(connect_svcs[0][2])
                if devices:
                    d = devices[0]
                    self.selected_serial = d.serial
                    self.dot.configure(fg="#22C55E")
                    self.device_label_var.set(d.display_name)
                    self.device_sub_var.set(d.serial)
                    self.storage = storage
                    if storage:
                        self.storage_var.set(f"SD: {storage.free} free / {storage.total} ({storage.used_pct})")
                        self.system_folders = systems
                        vals = ["— Select a system —"] + [display_label(s) for s in systems]
                        if HAS_CTK:
                            self.sys_menu.configure(values=vals)
                        else:
                            self.sys_menu["values"] = vals
                    self.status_var.set(f"Connected to {d.display_name}")
                else:
                    self.selected_serial = ""
                    self.storage = None
                    self.dot.configure(fg="#F59E0B")
                    self.device_label_var.set("Retroid Not Connected")
                    self.device_sub_var.set("USB debugging or Wireless debugging")
                    self.storage_var.set("")
                    self.status_var.set("No device connected — plug in USB or click Pair Wi-Fi.")
                self._update_footer_buttons()

            self._on_ui(apply)

        threading.Thread(target=worker, daemon=True).start()

    def connect_manual(self) -> None:
        addr = self.ip_var.get().strip()
        if not addr:
            return
        self.status_var.set(f"Connecting to {addr}…")

        def worker() -> None:
            _, out = self.adb.run(["connect", addr])
            self.log(out.strip())
            if "connected to" in out.lower() or "already connected" in out.lower():
                self.cfg["last_address"] = addr
                save_config(self.cfg)
            self._on_ui(self.refresh_all)

        threading.Thread(target=worker, daemon=True).start()

    def open_pair_dialog(self) -> None:
        win = ctk.CTkToplevel(self.root) if HAS_CTK else tk.Toplevel(self.root)
        win.title("Pair Retroid via Wireless Debugging")
        win.geometry("420x250")
        win.grab_set()

        pair_addr_default = next((s[2] for s in self.mdns if s[1] == "pairing"), "")
        addr_var = tk.StringVar(value=pair_addr_default)
        code_var = tk.StringVar()

        pad = ctk.CTkFrame(win, fg_color="transparent") if HAS_CTK else tk.Frame(win, bg="#1E1F24")
        pad.pack(fill="both", expand=True, padx=18, pady=16)

        self._label(pad, text="Pair Retroid via Wireless Debugging", bold=True).pack(anchor="w")
        self._label(pad, text="Settings → Developer options → Wireless debugging → Pair with code", small=True, muted=True).pack(anchor="w", pady=(2, 12))
        self._label(pad, text="Pairing IP:Port", small=True).pack(anchor="w")
        self._entry(pad, addr_var, width=360, placeholder="192.168.x.x:port").pack(fill="x", pady=(2, 8))
        self._label(pad, text="6-digit pairing code", small=True).pack(anchor="w")
        self._entry(pad, code_var, width=360, placeholder="123456").pack(fill="x", pady=(2, 12))

        def do_pair() -> None:
            a, c = addr_var.get().strip(), code_var.get().strip()
            if not a or not c:
                return
            win.destroy()

            def worker() -> None:
                _, out = self.adb.run(["pair", a, c])
                self.log(out.strip())
                self._on_ui(self.refresh_all)

            threading.Thread(target=worker, daemon=True).start()

        self._button(pad, "Pair & Connect", do_pair, primary=True, width=140).pack(anchor="e")

    def pick_files(self) -> None:
        paths = filedialog.askopenfilenames(title="Select ROM files")
        if paths:
            self._add_paths([Path(p) for p in paths])

    def pick_folder(self) -> None:
        folder = filedialog.askdirectory(title="Select ROM folder")
        if folder:
            self._add_paths([Path(folder)])

    def _add_paths(self, paths: list[Path]) -> None:
        fallback = self.effective_target()
        added = 0
        skipped = 0
        for p in paths:
            if p.is_dir():
                for child in sorted(p.rglob("*")):
                    if not child.is_file():
                        continue
                    if is_junk(child):
                        skipped += 1
                        continue
                    rel = str(child.relative_to(p.parent)).replace("\\", "/")
                    target = guess_system(child, fallback) if self.auto_detect_var.get() else fallback
                    self.items.append(QueuedROM(str(uuid.uuid4()), child, rel, child.stat().st_size, target))
                    added += 1
            elif p.is_file():
                if is_junk(p):
                    skipped += 1
                    continue
                target = guess_system(p, fallback) if self.auto_detect_var.get() else fallback
                self.items.append(QueuedROM(str(uuid.uuid4()), p, p.name, p.stat().st_size, target))
                added += 1
        self.log(f"Queued {added} file(s)" + (f" (skipped {skipped} junk file(s))" if skipped else ""))
        self._render_queue()
        self._update_footer_buttons()

    def auto_assign_unassigned(self) -> None:
        target = self.effective_target()
        if not target:
            return
        updated = 0
        for it in self.items:
            if it.status == "queued" and not it.target_system:
                it.target_system = target
                updated += 1
        if updated:
            self.status_var.set(f"Assigned {updated} queued file(s) → ROMs/{target}/")
        self._render_queue()
        self._update_footer_buttons()

    def apply_system_to_all(self) -> None:
        target = self.effective_target()
        if not target:
            self.status_var.set("Pick a Target System first.")
            return
        for it in self.items:
            if it.status == "queued":
                it.target_system = target
        self.status_var.set(f"Set all queued files to ROMs/{target}/")
        self._render_queue()
        self._update_footer_buttons()

    def clear_done(self) -> None:
        self.items = [it for it in self.items if it.status not in ("done", "skipped")]
        self._render_queue()
        self._update_footer_buttons()

    def remove_item(self, item_id: str) -> None:
        self.items = [it for it in self.items if it.id != item_id or it.status == "transferring"]
        self._render_queue()
        self._update_footer_buttons()

    def retry_failed(self) -> None:
        for it in self.items:
            if it.status == "failed":
                it.status = "queued"
                it.status_detail = ""
                it.progress = 0.0
                it.speed_text = ""
        self._render_queue()
        self._update_footer_buttons()
        if not self.is_transferring and self.selected_serial:
            self.start_transfer()

    def cancel_transfer(self) -> None:
        self.cancel_requested = True
        self.adb.cancel_active()

    def _ask_duplicate(self, fname: str, sys_name: str, lsize: int, rsize: int, identical: bool, note: str) -> str:
        ev = threading.Event()
        choice = ["skip"]

        def show() -> None:
            win = ctk.CTkToplevel(self.root) if HAS_CTK else tk.Toplevel(self.root)
            win.title("File Already Exists on SD Card")
            win.geometry("440x240")
            win.grab_set()
            win.protocol("WM_DELETE_WINDOW", lambda: None)

            pad = ctk.CTkFrame(win, fg_color="transparent") if HAS_CTK else tk.Frame(win, bg="#1E1F24")
            pad.pack(fill="both", expand=True, padx=18, pady=16)
            verdict = "✓ Appears identical" if identical else "⚠ File differs from local copy"
            self._label(pad, text=verdict, bold=True).pack(anchor="w")
            self._label(pad, text=f"{fname}\n→ ROMs/{sys_name}/", small=True, muted=True).pack(anchor="w", pady=(4, 10))
            self._label(pad, text=f"Local: {format_bytes(lsize)}   |   SD Card: {format_bytes(rsize)}", small=True).pack(anchor="w")
            self._label(pad, text=note, small=True, muted=True).pack(anchor="w", pady=(2, 16))

            btns = ctk.CTkFrame(pad, fg_color="transparent") if HAS_CTK else tk.Frame(pad, bg="#1E1F24")
            btns.pack(fill="x")

            def pick(val: str) -> None:
                choice[0] = val
                win.destroy()
                ev.set()

            if identical:
                self._button(btns, "Skip All Identical", lambda: pick("skip_all"), width=130).pack(side="left")
            self._button(btns, "Overwrite", lambda: pick("overwrite"), primary=True, width=96).pack(side="right", padx=(6, 0))
            self._button(btns, "Skip", lambda: pick("skip"), width=74).pack(side="right")

        self._on_ui(show)
        ev.wait()
        return choice[0]

    def start_transfer(self) -> None:
        if self.is_transferring or not self.selected_serial or not self.storage:
            return
        if any(it.status == "queued" and not it.target_system for it in self.items):
            self.status_var.set("Select a Target System before pushing.")
            return
        self.is_transferring = True
        self.cancel_requested = False
        self.skip_all_identical = False
        self._update_footer_buttons()

        def worker() -> None:
            serial = self.selected_serial
            storage = self.storage
            assert storage is not None
            while not self.cancel_requested:
                item = next((it for it in self.items if it.status == "queued"), None)
                if item is None:
                    break
                remote_full = f"{storage.roms_path}/{item.target_system}/{item.relative_path}".replace("\\", "/")
                remote_dir = remote_full.rsplit("/", 1)[0]

                self._on_ui(lambda f=item.local_path.name: self.status_var.set(f"Checking if {f} already exists…"))
                exists, rsize, identical, note = self.adb.compare_with_remote(serial, item.local_path, item.size_bytes, remote_full)
                if exists:
                    if identical and self.skip_all_identical:
                        action = "skip"
                    else:
                        action = self._ask_duplicate(item.local_path.name, item.target_system, item.size_bytes, rsize, identical, note)
                    if action == "skip_all":
                        self.skip_all_identical = True
                    if action in ("skip", "skip_all"):
                        item.status = "skipped"
                        item.status_detail = "Identical" if identical else "Exists"
                        self.log(f"Skipped: {item.local_path.name} ({note})")
                        self._on_ui(self._render_queue)
                        continue

                item.status = "transferring"
                item.progress = 0.0
                self.log(f"Pushing {item.local_path.name} ({format_bytes(item.size_bytes)}) → {remote_full}")
                self._on_ui(self._render_queue)

                def on_prog(pct: float, rbytes: int, elapsed: float, it=item) -> None:
                    def upd() -> None:
                        if it.status != "transferring":
                            return
                        it.progress = pct
                        if elapsed >= 1.5 and rbytes > 0:
                            bps = rbytes / elapsed
                            mbps = bps / (1024 * 1024)
                            eta = format_eta(max(it.size_bytes - rbytes, 0) / bps)
                            it.speed_text = f"{mbps:.1f} MB/s · {eta}"
                            self.status_var.set(f"Copying {it.local_path.name} — {format_bytes(rbytes)} / {format_bytes(it.size_bytes)} ({pct*100:.0f}%) · {it.speed_text}")
                        else:
                            self.status_var.set(f"Copying {it.local_path.name} — {pct*100:.0f}%")
                        self._render_queue()

                    self._on_ui(upd)

                rc, out = self.adb.push_file(serial, item.local_path, item.size_bytes, remote_dir, remote_full, on_prog)
                if rc == 0:
                    item.status = "done"
                    item.progress = 1.0
                    self.log(f"Done: {item.local_path.name}")
                elif self.cancel_requested:
                    item.status = "queued"
                    item.progress = 0.0
                    item.speed_text = ""
                    self.log(f"Canceled: {item.local_path.name}")
                else:
                    item.status = "failed"
                    last_err = out.strip().splitlines()[-1] if out.strip() else "Transfer error"
                    item.status_detail = last_err
                    self.log(f"Failed: {item.local_path.name} — {last_err}")
                self._on_ui(self._render_queue)

            def finish() -> None:
                self.is_transferring = False
                self.cancel_requested = False
                self._update_footer_buttons()
                self.refresh_all()

            self._on_ui(finish)

        threading.Thread(target=worker, daemon=True).start()

    def clean_junk(self) -> None:
        target = self.effective_target()
        if not self.selected_serial or not self.storage or not target:
            self.status_var.set("Select a Target System first.")
            return
        path = f"{self.storage.roms_path}/{target}"
        self.status_var.set(f"Cleaning ._* junk in {target}…")

        def worker() -> None:
            cnt = self.adb.clean_junk(self.selected_serial, path)
            self.log(f"Removed {cnt} macOS junk file(s) from {target}")
            self._on_ui(lambda: self.status_var.set(f"Cleaned {cnt} ._* file(s)!" if cnt else f"No ._* junk in {target}."))

        threading.Thread(target=worker, daemon=True).start()

    def browse_remote(self) -> None:
        target = self.effective_target()
        if not self.selected_serial or not self.storage or not target:
            self.status_var.set("Select a Target System first.")
            return
        path = f"{self.storage.roms_path}/{target}"

        def worker() -> None:
            files = self.adb.list_files(self.selected_serial, path)

            def show() -> None:
                win = ctk.CTkToplevel(self.root) if HAS_CTK else tk.Toplevel(self.root)
                win.title(f"SD Card: ROMs/{target}")
                win.geometry("520x420")
                lb = tk.Listbox(win, bg="#111216", fg="#F3F4F6", font=("Consolas", 10))
                lb.pack(fill="both", expand=True, padx=12, pady=12)
                for f in files:
                    lb.insert("end", f)

            self._on_ui(show)

        threading.Thread(target=worker, daemon=True).start()

    def launch_esde(self) -> None:
        if not self.selected_serial:
            return
        threading.Thread(
            target=lambda: self.adb.run(["-s", self.selected_serial, "shell", "monkey -p org.es_de.frontend -c android.intent.category.LAUNCHER 1"]),
            daemon=True,
        ).start()
        self.status_var.set("Launched ES-DE on Retroid!")

    def _update_footer_buttons(self) -> None:
        queued = [it for it in self.items if it.status == "queued"]
        failed = [it for it in self.items if it.status == "failed"]
        unassigned = any(not it.target_system for it in queued)

        if self.is_transferring:
            self.push_btn.pack_forget()
            self.cancel_btn.pack(side="right", padx=(6, 0))
        else:
            self.cancel_btn.pack_forget()
            self.push_btn.pack(side="right", padx=(6, 0))
            if not self.selected_serial:
                self.push_btn.configure(text="Connect Retroid to Push", state="disabled")
            elif unassigned:
                self.push_btn.configure(text="Select Target System", state="disabled")
            elif queued:
                sz = format_bytes(sum(it.size_bytes for it in queued))
                self.push_btn.configure(text=f"Push {len(queued)} File(s) ({sz})", state="normal")
            else:
                self.push_btn.configure(text="Push to Retroid", state="disabled")

        if failed:
            self.retry_btn.configure(text=f"Retry Failed ({len(failed)})")
            self.retry_btn.pack(side="right", padx=(6, 0))
        else:
            self.retry_btn.pack_forget()

    def _render_queue(self) -> None:
        for w in self.queue_container.winfo_children():
            w.destroy()

        if not self.items:
            empty = ctk.CTkFrame(self.queue_container, fg_color="transparent") if HAS_CTK else tk.Frame(self.queue_container, bg="#191A1F")
            empty.pack(expand=True, pady=90)
            self._label(empty, text="Click 'Add Files…' or 'Add Folder…' to queue ROMs", bold=True).pack(pady=(0, 6))
            self._label(empty, text="Supports .iso header auto-detection (Wii, GameCube, PSP, PS2) and duplicate SHA-256 checks.", small=True, muted=True).pack()
            return

        for it in self.items:
            row = ctk.CTkFrame(self.queue_container) if HAS_CTK else tk.Frame(self.queue_container, bg="#23252C")
            row.pack(fill="x", pady=3, padx=2)

            left = ctk.CTkFrame(row, fg_color="transparent") if HAS_CTK else tk.Frame(row, bg="#23252C")
            left.pack(side="left", fill="x", expand=True, padx=10, pady=6)
            self._label(left, text=it.relative_path, bold=True).pack(anchor="w")
            dest_txt = f"{format_bytes(it.size_bytes)}  →  " + (f"ROMs/{it.target_system}/" if it.target_system else "⚠ Select Target System")
            self._label(left, text=dest_txt, small=True, muted=bool(it.target_system)).pack(anchor="w")

            right = ctk.CTkFrame(row, fg_color="transparent") if HAS_CTK else tk.Frame(row, bg="#23252C")
            right.pack(side="right", padx=10, pady=6)

            if it.status == "transferring":
                if HAS_CTK:
                    pb = ctk.CTkProgressBar(right, width=130)
                    pb.set(it.progress)
                    pb.pack(anchor="e")
                lbl = f"{it.progress*100:.0f}%" + (f" · {it.speed_text}" if it.speed_text else "")
                self._label(right, text=lbl, small=True, muted=True).pack(anchor="e")
            elif it.status == "done":
                self._label(right, text="Done ✓", small=True).pack(side="left", padx=6)
            elif it.status == "skipped":
                self._label(right, text=f"Skipped ({it.status_detail})", small=True, muted=True).pack(side="left", padx=6)
            elif it.status == "failed":
                self._label(right, text="Failed", small=True).pack(side="left", padx=6)
                self._button(right, "Retry", lambda i=it: self._retry_one(i), width=62).pack(side="left", padx=3)
            else:
                self._label(right, text="Queued", small=True, muted=True).pack(side="left", padx=6)

            if it.status != "transferring":
                self._button(right, "×", lambda iid=it.id: self.remove_item(iid), width=28).pack(side="left", padx=(4, 0))

    def _retry_one(self, item: QueuedROM) -> None:
        item.status = "queued"
        item.status_detail = ""
        item.progress = 0.0
        item.speed_text = ""
        self._render_queue()
        self._update_footer_buttons()
        if not self.is_transferring and self.selected_serial:
            self.start_transfer()

    def run(self) -> None:
        self.root.mainloop()


if __name__ == "__main__":
    RetroidROMDropApp().run()

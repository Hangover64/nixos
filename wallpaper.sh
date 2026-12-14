#!/usr/bin/env bash
set -euo pipefail

exec python3 - "$@" <<'PYEOF'
import argparse
import hashlib
import json
import math
import os
import random
import shutil
import socket
import struct
import subprocess
import sys
import time
from pathlib import Path

IMAGE_EXTENSIONS = {".jpg", ".jpeg", ".png", ".webp", ".jxl", ".bmp"}
SWAPPED_TRANSFORMS = {1, 3, 5, 7}
CACHE_DIR = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")) / "wallpaper-rotator"
ORIENTED_CACHE_DIR = CACHE_DIR / "oriented"
STATE_DIR = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "wallpaper-rotator"
DIMS_CACHE_FILE = CACHE_DIR / "dims.json"
STATE_FILE = STATE_DIR / "state.json"

# Preferred primary monitor per host (used to drive caelestia's dynamic colour scheme)
HOST_PRIMARY_MONITORS = {
    "nixos-desktop": "DP-1",
    "nixos-laptop": "eDP-1",
}


def log(msg: str) -> None:
    print(f"[wallpaper-rotator] {msg}", flush=True)


def get_hostname() -> str:
    try:
        return Path("/proc/sys/kernel/hostname").read_text().strip()
    except OSError:
        return socket.gethostname()


def get_monitors() -> list[dict]:
    out = subprocess.check_output(["hyprctl", "monitors", "-j"], text=True)
    raw = json.loads(out)
    monitors = []
    for m in raw:
        if m.get("disabled"):
            continue
        w = int(m["width"])
        h = int(m["height"])
        transform = int(m.get("transform", 0))
        if transform in SWAPPED_TRANSFORMS:
            eff_w, eff_h = h, w
        else:
            eff_w, eff_h = w, h
        monitors.append(
            {
                "name": m["name"],
                "width": eff_w,
                "height": eff_h,
                "ratio": eff_w / eff_h,
                "transform": transform,
                "scale": float(m.get("scale", 1.0)),
                "focused": bool(m.get("focused", False)),
            }
        )
    return monitors


def orientation_of(ratio: float) -> str:
    if ratio > 1.05:
        return "landscape"
    if ratio < 0.95:
        return "portrait"
    return "square"


def read_image_size_fast(path: Path) -> tuple[int, int] | None:
    """Fast header-only dimension reader for PNG, JPEG, WEBP, BMP (no subprocess)."""
    try:
        with path.open("rb") as f:
            head = f.read(32)
            if len(head) < 24:
                return None

            # PNG
            if head[:8] == b"\x89PNG\r\n\x1a\n":
                w, h = struct.unpack(">II", head[16:24])
                return (w, h) if w > 0 and h > 0 else None

            # BMP
            if head[:2] == b"BM":
                w, h = struct.unpack("<ii", head[18:26])
                return (abs(w), abs(h)) if w != 0 and h != 0 else None

            # WEBP
            if head[:4] == b"RIFF" and head[8:12] == b"WEBP":
                chunk = head[12:16]
                if chunk == b"VP8X" and len(head) >= 30:
                    w = 1 + int.from_bytes(head[24:27], "little")
                    h = 1 + int.from_bytes(head[27:30], "little")
                    return (w, h)
                if chunk == b"VP8 " and len(head) >= 30:
                    w, h = struct.unpack("<HH", head[26:30])
                    return (w & 0x3FFF, h & 0x3FFF)
                if chunk == b"VP8L" and len(head) >= 25:
                    b0, b1, b2, b3 = head[21:25]
                    w = 1 + (((b1 & 0x3F) << 8) | b0)
                    h = 1 + (((b3 & 0x0F) << 10) | (b2 << 2) | ((b1 & 0xC0) >> 6))
                    return (w, h)

            # JPEG (scan SOF markers; fall back to identify if EXIF orientation might apply)
            if head[:2] == b"\xff\xd8":
                f.seek(2)
                has_exif = False
                while True:
                    byte = f.read(1)
                    if not byte:
                        break
                    if byte != b"\xff":
                        continue
                    while byte == b"\xff":
                        byte = f.read(1)
                    if not byte:
                        break
                    marker = byte[0]
                    if marker in (0xD8, 0xD9, 0x01) or 0xD0 <= marker <= 0xD7:
                        continue
                    length_bytes = f.read(2)
                    if len(length_bytes) < 2:
                        break
                    seg_len = struct.unpack(">H", length_bytes)[0]
                    if marker == 0xE1:
                        has_exif = True
                    if marker in (0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF):
                        if has_exif:
                            # Let ImageMagick inspect EXIF orientation accurately once and cache it
                            return None
                        sof = f.read(5)
                        if len(sof) < 5:
                            break
                        h, w = struct.unpack(">HH", sof[1:5])
                        return (w, h) if w > 0 and h > 0 else None
                    f.seek(seg_len - 2, os.SEEK_CUR)
    except OSError:
        return None
    return None


def read_image_size_identify(path: Path) -> tuple[int, int, bool] | None:
    identify_bin = shutil.which("identify") or shutil.which("magick")
    if not identify_bin:
        return None
    cmd = (
        [identify_bin, "identify"]
        if Path(identify_bin).name == "magick"
        else [identify_bin]
    )
    cmd += ["-ping", "-format", "%w %h %[orientation]\n", "--", str(path)]
    try:
        out = subprocess.check_output(cmd, text=True, stderr=subprocess.DEVNULL)
        first_line = out.strip().splitlines()[0].split()
        w, h = int(first_line[0]), int(first_line[1])
        orient = first_line[2].lower() if len(first_line) > 2 else ""
        needs_orient = orient not in ("", "undefined", "topleft")
        if orient in ("lefttop", "righttop", "rightbottom", "leftbottom"):
            w, h = h, w
        return (w, h, needs_orient) if w > 0 and h > 0 else None
    except (OSError, ValueError, IndexError, subprocess.CalledProcessError):
        return None


def prepare_for_hyprpaper(wall: dict) -> str:
    """Hyprpaper ignores EXIF orientation; materialize an auto-oriented cached copy if needed."""
    src = Path(wall["path"])
    if not wall.get("needs_orient"):
        return wall["path"]

    magick_bin = shutil.which("magick")
    if not magick_bin:
        return wall["path"]

    ORIENTED_CACHE_DIR.mkdir(parents=True, exist_ok=True)
    key = hashlib.sha256(f"{wall['path']}:{wall['mtime_ns']}:{wall['size']}".encode()).hexdigest()[:16]
    ext = src.suffix.lower() if src.suffix.lower() in {".jpg", ".jpeg", ".png", ".webp"} else ".png"
    dst = ORIENTED_CACHE_DIR / f"{key}{ext}"
    if not dst.exists():
        tmp = dst.with_name(f".{dst.name}.tmp")
        res = subprocess.run(
            [magick_bin, str(src), "-auto-orient", str(tmp)],
            capture_output=True,
            text=True,
        )
        if res.returncode == 0 and tmp.exists():
            tmp.replace(dst)
        else:
            tmp.unlink(missing_ok=True)
            return wall["path"]
    return str(dst)


def load_json(path: Path) -> dict:
    try:
        return json.loads(path.read_text())
    except (OSError, json.JSONDecodeError):
        return {}


def save_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=2))
    tmp.replace(path)


def scan_wallpapers(directory: Path) -> list[dict]:
    if not directory.is_dir():
        raise FileNotFoundError(f"Wallpaper directory not found: {directory}")

    cache = load_json(DIMS_CACHE_FILE)
    cache_dirty = False
    wallpapers = []
    seen_keys = set()

    for path in sorted(directory.rglob("*")):
        if not path.is_file() or path.suffix.lower() not in IMAGE_EXTENSIONS:
            continue
        resolved = str(path.resolve())
        seen_keys.add(resolved)
        try:
            st = path.stat()
        except OSError:
            continue

        cached = cache.get(resolved)
        if (
            cached
            and cached.get("mtime_ns") == st.st_mtime_ns
            and cached.get("size") == st.st_size
            and "needs_orient" in cached
        ):
            w, h, needs_orient = cached["w"], cached["h"], bool(cached["needs_orient"])
        else:
            fast = read_image_size_fast(path)
            if fast:
                w, h, needs_orient = fast[0], fast[1], False
            else:
                ident = read_image_size_identify(path)
                if not ident:
                    continue
                w, h, needs_orient = ident
            cache[resolved] = {
                "w": w,
                "h": h,
                "needs_orient": needs_orient,
                "mtime_ns": st.st_mtime_ns,
                "size": st.st_size,
            }
            cache_dirty = True

        wallpapers.append(
            {
                "path": resolved,
                "width": w,
                "height": h,
                "ratio": w / h,
                "orientation": orientation_of(w / h),
                "needs_orient": needs_orient,
                "mtime_ns": st.st_mtime_ns,
                "size": st.st_size,
            }
        )

    stale = [k for k in cache if k not in seen_keys]
    if stale:
        for k in stale:
            del cache[k]
        cache_dirty = True

    if cache_dirty:
        save_json(DIMS_CACHE_FILE, cache)

    return wallpapers


def score_candidate(wall: dict, mon: dict) -> tuple[float, float, float]:
    """
    Return (weight, aspect_distortion, sharpness) for placing `wall` on `mon` with fit_mode=cover.
    - aspect_distortion: >= 1.0 (1.0 = exact aspect match, 1.33 = 33% crop on one axis)
    - sharpness: 0..1.0 (1.0 = native or higher resolution after cover scaling)
    """
    mon_ratio = mon["ratio"]
    img_ratio = wall["ratio"]
    aspect_distortion = max(img_ratio / mon_ratio, mon_ratio / img_ratio)
    aspect_diff = abs(math.log(img_ratio / mon_ratio))

    # Effective resolution coverage under `cover` fit
    cover_scale = max(mon["width"] / wall["width"], mon["height"] / wall["height"])
    sharpness = 1.0 if cover_scale <= 1.0 else (1.0 / cover_scale)

    weight = math.exp(-3.5 * aspect_diff) * (sharpness ** 2)
    return weight, aspect_distortion, sharpness


def build_candidates(
    wallpapers: list[dict],
    mon: dict,
    max_aspect_distortion: float,
    min_sharpness: float,
) -> list[tuple[dict, float, float, float]]:
    mon_ori = orientation_of(mon["ratio"])
    scored = []
    for w in wallpapers:
        weight, dist, sharp = score_candidate(w, mon)
        scored.append((w, weight, dist, sharp))

    # Tier 1: matching orientation + close aspect ratio + sharp enough
    tier1 = [
        item
        for item in scored
        if item[0]["orientation"] == mon_ori
        and item[2] <= max_aspect_distortion
        and item[3] >= min_sharpness
    ]
    if tier1:
        return tier1

    # Tier 2: matching orientation + sharp enough (relax aspect ratio)
    tier2 = [
        item
        for item in scored
        if item[0]["orientation"] == mon_ori and item[3] >= min_sharpness
    ]
    if tier2:
        return tier2

    # Tier 3: matching orientation regardless of resolution
    tier3 = [item for item in scored if item[0]["orientation"] == mon_ori]
    if tier3:
        return tier3

    # Tier 4: fallback to anything available
    return scored


def choose_wallpapers(
    monitors: list[dict],
    wallpapers: list[dict],
    previous: dict[str, str],
    max_aspect_distortion: float,
    min_sharpness: float,
) -> dict[str, tuple[dict, float, float, int]]:
    # Build candidate pools first and allocate most-constrained monitors first
    # (e.g., portrait DP-3 and 1440p DP-1 pick before 1080p DP-2).
    pools = {
        m["name"]: build_candidates(wallpapers, m, max_aspect_distortion, min_sharpness)
        for m in monitors
    }
    ordered_monitors = sorted(
        monitors,
        key=lambda m: (len(pools[m["name"]]), -(m["width"] * m["height"])),
    )

    chosen: dict[str, tuple[dict, float, float, int]] = {}
    used_this_tick: set[str] = set()

    for m in ordered_monitors:
        name = m["name"]
        pool = pools[name]
        if not pool:
            continue

        # Prefer wallpapers not used on another monitor this tick and not the previous wallpaper
        prev_path = previous.get(name)
        filtered = [
            item
            for item in pool
            if item[0]["path"] not in used_this_tick and item[0]["path"] != prev_path
        ]
        if not filtered:
            filtered = [item for item in pool if item[0]["path"] not in used_this_tick]
        if not filtered:
            filtered = [item for item in pool if item[0]["path"] != prev_path]
        if not filtered:
            filtered = pool

        weights = [max(item[1], 1e-6) for item in filtered]
        pick_wall, _weight, dist, sharp = random.choices(filtered, weights=weights, k=1)[0]
        chosen[name] = (pick_wall, dist, sharp, len(pool))
        used_this_tick.add(pick_wall["path"])

    return chosen


def pick_primary_monitor(monitors: list[dict], explicit_primary: str | None) -> str | None:
    names = {m["name"] for m in monitors}
    if explicit_primary and explicit_primary in names:
        return explicit_primary

    host_pref = HOST_PRIMARY_MONITORS.get(get_hostname())
    if host_pref and host_pref in names:
        return host_pref

    landscapes = [m for m in monitors if orientation_of(m["ratio"]) == "landscape"]
    if landscapes:
        return max(landscapes, key=lambda m: m["width"] * m["height"])["name"]

    return monitors[0]["name"] if monitors else None


def wait_for_hyprpaper(timeout: float = 10.0) -> bool:
    sig = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE")
    xdg = os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}")
    if not sig:
        return False
    sock_path = Path(xdg) / "hypr" / sig / ".hyprpaper.sock"
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if sock_path.exists():
            return True
        time.sleep(0.25)
    return sock_path.exists()


def apply_hyprpaper(monitor: str, path: str, fit_mode: str = "cover") -> None:
    # Hyprpaper v0.8+ sets wallpapers directly via hyprctl without preload/unload.
    res = subprocess.run(
        ["hyprctl", "hyprpaper", "wallpaper", f"{monitor},{path},{fit_mode}"],
        capture_output=True,
        text=True,
    )
    if res.returncode != 0 or "error" in res.stdout.lower() or "error" in res.stderr.lower():
        raise RuntimeError(
            f"hyprctl hyprpaper failed for {monitor}: stdout={res.stdout.strip()!r} stderr={res.stderr.strip()!r}"
        )


def sync_caelestia_theme(path: str, no_smart: bool) -> None:
    caelestia_bin = shutil.which("caelestia")
    if not caelestia_bin:
        log("Warning: 'caelestia' not found in PATH; skipping theme sync.")
        return
    cmd = [caelestia_bin, "wallpaper", "-f", path]
    if no_smart:
        cmd.append("--no-smart")
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        log(f"Warning: caelestia theme sync failed: {res.stderr.strip() or res.stdout.strip()}")


def rotate_once(args: argparse.Namespace) -> int:
    wall_dir = Path(args.dir).expanduser()
    monitors = get_monitors()
    if not monitors:
        log("No active Hyprland monitors detected.")
        return 1

    wallpapers = scan_wallpapers(wall_dir)
    if not wallpapers:
        log(f"No supported wallpapers found in {wall_dir}")
        return 1

    state = load_json(STATE_FILE)
    previous = state.get("monitors", {})

    chosen = choose_wallpapers(
        monitors=monitors,
        wallpapers=wallpapers,
        previous=previous,
        max_aspect_distortion=args.max_aspect_distortion,
        min_sharpness=args.min_scale,
    )

    primary_mon = pick_primary_monitor(monitors, args.primary)

    for m in monitors:
        name = m["name"]
        if name not in chosen:
            log(f"{name}: no candidate found")
            continue
        wall, dist, sharp, pool_size = chosen[name]
        ori = orientation_of(m["ratio"])
        tag = " [primary/theme]" if name == primary_mon else ""
        log(
            f"{name} ({m['width']}x{m['height']} {ori}, pool={pool_size}){tag} -> "
            f"{Path(wall['path']).name} ({wall['width']}x{wall['height']}, "
            f"aspect={dist:.2f}x, sharpness={sharp:.0%})"
        )

    if args.dry_run:
        return 0

    if not wait_for_hyprpaper(timeout=args.wait_hyprpaper):
        log("Error: hyprpaper socket not available. Is hyprpaper running?")
        return 1

    new_state = dict(previous)
    primary_render_path: str | None = None
    for m in monitors:
        name = m["name"]
        if name not in chosen:
            continue
        wall = chosen[name][0]
        render_path = prepare_for_hyprpaper(wall)
        apply_hyprpaper(name, render_path, fit_mode="cover")
        new_state[name] = wall["path"]
        if name == primary_mon:
            primary_render_path = render_path

    save_json(STATE_FILE, {"monitors": new_state, "primary": primary_mon})

    if not args.no_theme and primary_render_path:
        sync_caelestia_theme(primary_render_path, no_smart=args.no_smart)

    return 0


def parse_args() -> argparse.Namespace:
    default_dir = os.environ.get("CAELESTIA_WALLPAPERS_DIR", "~/Pictures/Wallpapers")
    parser = argparse.ArgumentParser(
        description="Per-monitor orientation-aware wallpaper rotator for Hyprpaper + Caelestia"
    )
    parser.add_argument(
        "-d",
        "--dir",
        default=default_dir,
        help=f"Wallpaper directory (default: {default_dir})",
    )
    parser.add_argument(
        "--primary",
        default=os.environ.get("WALLPAPER_PRIMARY_MONITOR"),
        help="Monitor whose wallpaper drives Caelestia's dynamic colour scheme",
    )
    parser.add_argument(
        "--max-aspect-distortion",
        type=float,
        default=1.45,
        help="Max allowed aspect-ratio mismatch before fallback (default: 1.45)",
    )
    parser.add_argument(
        "--min-scale",
        type=float,
        default=0.75,
        help="Minimum resolution coverage ratio (0..1) before fallback (default: 0.75)",
    )
    parser.add_argument(
        "--wait-hyprpaper",
        type=float,
        default=10.0,
        help="Seconds to wait for hyprpaper socket on startup (default: 10)",
    )
    parser.add_argument(
        "--no-theme",
        action="store_true",
        help="Do not call 'caelestia wallpaper -f' to sync the dynamic colour scheme",
    )
    parser.add_argument(
        "--no-smart",
        action="store_true",
        help="Pass --no-smart to 'caelestia wallpaper -f'",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Show selected wallpapers without applying them",
    )
    parser.add_argument(
        "--daemon",
        action="store_true",
        help="Loop continuously instead of rotating once",
    )
    parser.add_argument(
        "--interval",
        type=int,
        default=300,
        help="Rotation interval in seconds when using --daemon (default: 300)",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if not args.daemon:
        return rotate_once(args)

    while True:
        try:
            rotate_once(args)
        except Exception as exc:
            log(f"Rotation failed: {exc}")
        time.sleep(args.interval)


if __name__ == "__main__":
    sys.exit(main())
PYEOF

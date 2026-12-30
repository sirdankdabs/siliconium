"""Link game folders and manage temporary direct-connect args in Plutonium's config."""

import json
import os
import re
import sys
import tempfile

_VALID_PMODES = frozenset({"t4mp", "t4sp", "t5mp", "t5sp", "t6mp", "t6zm", "iw5mp"})
_IPV4_PORT_RE = re.compile(r"^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3}):(\d{1,5})$")
_FORBIDDEN_FS_GAME_CHARS = set(':*?"<>|+\\;')


def _valid_connect_address(addr):
    m = _IPV4_PORT_RE.match(addr or "")
    if not m:
        return None
    octets = [int(m.group(i)) for i in range(1, 5)]
    port = int(m.group(5))
    if any(o < 0 or o > 255 for o in octets) or not (1 <= port <= 65535):
        return None
    return f"{octets[0]}.{octets[1]}.{octets[2]}.{octets[3]}:{port}"


def _valid_launcher_fs_game(raw):
    """Validate fs_game against both path safety and plutonium-launcher-win32.exe rules."""
    if not isinstance(raw, str):
        return None
    s = raw.strip()
    if not s or len(s) > 160:
        return None
    if any(ord(c) < 0x20 or ord(c) == 0x7F for c in s):
        return None
    if any(c in _FORBIDDEN_FS_GAME_CHARS for c in s):
        return None
    if "//" in s or "/*" in s:
        return None
    s = s.strip("/")
    parts = s.split("/")
    if len(parts) != 2 or parts[0].lower() != "mods":
        return None
    mod = parts[1]
    if not mod or mod in (".", "..") or mod.startswith(".") or mod.endswith((".", " ", "\t")):
        return None
    return f"mods/{mod}"


def _atomic_write_json(path, obj):
    fd, temporary = tempfile.mkstemp(prefix=".sil-config-", dir=os.path.dirname(path) or ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as file:
            json.dump(obj, file, ensure_ascii=False, separators=(",", ":"))
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def _restore_sidecar_path(config_path):
    return os.path.join(os.path.dirname(config_path) or ".", ".sil-connect-restore.json")


def _apply_restore(config, config_path):
    """Restore any previous temporary +connect edit from sidecar; return True if config changed."""
    sidecar = _restore_sidecar_path(config_path)
    if not os.path.exists(sidecar):
        return False
    try:
        with open(sidecar, encoding="utf-8") as f:
            saved = json.load(f)
    except (OSError, ValueError):
        try:
            os.unlink(sidecar)
        except OSError:
            pass
        return False

    changed = False
    if isinstance(saved, dict):
        pmode = saved.get("pmode")
        had_launch_args = bool(saved.get("hadLaunchArgs"))
        had_key = bool(saved.get("hadKey"))
        prev_val = saved.get("prevValue")
        if isinstance(pmode, str) and pmode in _VALID_PMODES:
            launch_args = config.get("launchArgs")
            if isinstance(launch_args, dict):
                if had_key and isinstance(prev_val, str):
                    if launch_args.get(pmode) != prev_val:
                        launch_args[pmode] = prev_val
                        changed = True
                else:
                    if pmode in launch_args:
                        del launch_args[pmode]
                        changed = True
                    if not had_launch_args and not launch_args:
                        del config["launchArgs"]
                        changed = True
    try:
        os.unlink(sidecar)
    except OSError:
        pass
    return changed


def main():
    action, path, *args = sys.argv[1:]
    try:
        with open(path, encoding="utf-8") as file:
            config = json.load(file)
        if not isinstance(config, dict):
            return 1

        if action == "signed-in":
            token = config.get("token")
            return 0 if isinstance(token, str) and token.strip() else 1

        if action == "restore-connect":
            if _apply_restore(config, path):
                _atomic_write_json(path, config)
            return 0

        if action == "set-connect":
            if len(args) not in (2, 4):
                return 1
            pmode, raw_addr = args[0], args[1]
            fs_game = None
            if len(args) == 4:
                if args[2] != "--fs-game":
                    return 1
                if args[3]:
                    fs_game = _valid_launcher_fs_game(args[3])
                    if not fs_game:
                        return 1
            addr = _valid_connect_address(raw_addr)
            if pmode not in _VALID_PMODES or not addr:
                return 1
            # Self-heal any prior crash leftover before snapshotting original launchArgs
            _apply_restore(config, path)
            had_launch_args = isinstance(config.get("launchArgs"), dict)
            launch_args = dict(config["launchArgs"]) if had_launch_args else {}
            had_key = pmode in launch_args and isinstance(launch_args.get(pmode), str)
            prev_val = launch_args.get(pmode, "") if had_key else ""
            sidecar = _restore_sidecar_path(path)
            _atomic_write_json(sidecar, {
                "pmode": pmode,
                "hadLaunchArgs": had_launch_args,
                "hadKey": had_key,
                "prevValue": prev_val,
            })
            base = prev_val.strip()
            parts = []
            if base:
                parts.append(base)
            if fs_game:
                fs_token = f'"{fs_game}"' if any(c.isspace() for c in fs_game) else fs_game
                parts.append(f"+set fs_game {fs_token}")
            parts.append(f"+connect {addr}")
            launch_args[pmode] = " ".join(parts)
            config["launchArgs"] = launch_args
            _atomic_write_json(path, config)
            return 0

        # Default action: "link"
        restored = _apply_restore(config, path)
        game, folder, *mode = args
        key = game + "Path"
        # The scripts pass the Windows path (kit/tools/winpath.sh maps folders
        # Windows cannot name to a drive letter); a Mac path still works.
        if folder.startswith("/"):
            windows_path = "Z:" + folder.replace("/", "\\")
        else:
            windows_path = folder
        updates = {key: windows_path}
        if mode:
            updates["lastGame"] = mode[0]
        if not restored and all(config.get(k) == value for k, value in updates.items()):
            return 0
        config.update(updates)
        _atomic_write_json(path, config)
    except (OSError, ValueError):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

"""MW2 Campaign Remastered. Inspect local data without opening game archives."""
import errno
import json
import os
from pathlib import Path
import re
import stat
import sys

# Darwin sys/stat.h. Apple's Python 3.9 does not expose this flag.
SF_DATALESS = getattr(stat, "SF_DATALESS", 0x40000000)
CASC = ("Data/data", "Data/config", "Data/indices")
CORE = ("ui_scripts/branding/__init__.lua", "zone/h2_mod_common.ff", "zone/h2_mod_ui.ff",
        "zone/h2_mod_pre_gfx.ff")


def local_file(path, size=None):
    try:
        info = path.stat()
        return (stat.S_ISREG(info.st_mode) and not getattr(info, "st_flags", 0) & SF_DATALESS
                and (info.st_size == size if size is not None else info.st_size > 0))
    except OSError:
        return False


def valid_inventory(sizes):
    return (isinstance(sizes, dict) and all(sizes.get("cdata/" + f, 0) for f in CORE)
            and all(name.startswith("cdata/") and ".." not in name.split("/")
                    and type(size) is int and size >= 0 for name, size in sizes.items()))


def data_ready(appdata, store):
    # The old .cdata-ready marker was shared between both Wine prefixes.
    # An old, working local install must still start without a network request.
    inventory = appdata / ".siliconium-cdata.json"
    data = appdata / "cdata"
    if not inventory.exists():
        return (store / ".cdata-ready").is_file() and all(local_file(data / f) for f in CORE)
    try:
        sizes = json.loads(inventory.read_text())
        return valid_inventory(sizes) and all(local_file(appdata / name, size) for name, size in sizes.items())
    except (OSError, ValueError):
        return False


def language(src, appdata):
    # H2-Mod migrates the old setting on launch. Never change the player's language.
    for path in (src / "players2/default/language", appdata / "config.json"):
        try:
            if local_file(path) and path.stat().st_size < 65536:
                value = path.read_text(encoding="utf-8-sig").strip()
                if path.suffix == ".json":
                    value = json.loads(value).get("language")
                if isinstance(value, str) and re.fullmatch("[a-zA-Z_]{1,40}", value):
                    return value.lower()
        except (OSError, ValueError, AttributeError):
            pass
    return ""


def inspect_game(src, appdata):
    """H2-Mod can load loose fastfiles or Battle.net CASC. Neither proves integrity."""
    lang = language(src, appdata)
    if lang:
        yield f"H2-Mod language · {lang.capitalize()}"
    packed = all((src / folder).is_dir() for folder in CASC)
    # Examine metadata only. Do not read through a cloud placeholder or walk
    # unrelated directories, saves, or the whole game on every launch.
    folders = [src, src / "zone", src / "Data", *(src / d for d in CASC)]
    if lang:
        folders.extend((src / lang, src / "zone" / lang))
    problems = set()
    found = set()
    archives = False
    for folder in folders:
        try:
            if getattr(folder.stat(), "st_flags", 0) & SF_DATALESS:
                problems.add("cloud")
                continue
            with os.scandir(folder) as items:
                for entry in items:
                    name = entry.name.lower()
                    archive = folder == src / "Data/data" and re.fullmatch(r"data\.\d+", name)
                    if archive:
                        archives = True
                    if not (archive or name.endswith((".idx", ".index", ".ff", ".pak", ".icloud"))
                            or name in ("mw2cr.exe", "h2_sp64_bnet_ship.exe", ".build.info")):
                        continue
                    if name.endswith(".icloud"):
                        problems.add("cloud")
                        continue
                    try:
                        info = entry.stat()
                    except OSError:
                        problems.add("unreadable")
                        continue
                    if getattr(info, "st_flags", 0) & SF_DATALESS:
                        problems.add("cloud")
                    elif not info.st_size or not os.access(entry.path, os.R_OK):
                        problems.add("unreadable")
                    elif name.endswith(".ff"):
                        found.add(name)
        except FileNotFoundError:
            if folder.is_symlink():
                problems.add("unreadable")
        except OSError:
            problems.add("unreadable")
    if "cloud" in problems:
        yield "Some game data is online only. In Finder, keep the entire game folder downloaded before disconnecting."
    if "unreadable" in problems:
        yield "Some game files are empty or inaccessible. Check disk access and repair the installation."
    if packed:
        if not archives:
            yield "No local Battle.net data archives found. Finish the download or repair the game in Battle.net."
        else:
            yield "Battle.net archives detected. Use Scan and Repair in Battle.net to verify the campaign and language files inside them."
    elif "fra_trainer.ff" not in found and lang == "french":
        yield "French mission data (fra_trainer) was not found in the usual locations. Check the French installation."
    elif "trainer.ff" not in found:
        yield "First mission data was not found in the usual locations. Check the campaign installation."
    elif not problems:
        yield "Local first mission files detected. This check does not verify their contents."


def stale_directory(target, entry):
    # Old ln -sfn could leave run/zone/zone instead of run/zone. Only clear
    # an empty staging directory or this exact nested link, never user files.
    if entry.name.lower() not in ("data", "zone") or not entry.is_dir() or not target.is_dir():
        return False
    nested = target / entry.name
    if nested.is_symlink() and os.readlink(nested) == str(entry) and list(target.iterdir()) == [nested]:
        nested.unlink()
    try:
        target.rmdir()
        return True
    except OSError:
        return False


def stage(src, run):
    # scandir follows a selected folder symlink. BSD find without -H skipped
    # its entire contents. Never let ln place links inside stale directories.
    src = src.resolve(strict=True)
    dest = run.resolve()
    if run.is_symlink() or dest == src or dest in src.parents or src in dest.parents:
        raise ValueError("Choose the original MW2 Remastered game folder outside Siliconium's H2-Mod runtime.")
    run.mkdir(exist_ok=True)
    # Some older, read-only installations keep saves in the runtime itself.
    saves = run / "players2"
    if not (src / "players2").exists() and not (saves.is_dir() and not saves.is_symlink()):
        try:
            (src / "players2").mkdir(exist_ok=True)
        except OSError as exc:
            if exc.errno not in (errno.EACCES, errno.EROFS, errno.EPERM):
                raise
    targets = {}
    for entry in src.iterdir():
        key = entry.name.lower()
        if key in (".ds_store", "h2-mod.exe", "minidumps", "__h2exe", "__mw2cr") or key.startswith("h2-mod.exe."):
            continue
        target = run / entry.name
        if not target.is_symlink() and target.exists() and not stale_directory(target, entry):
            raise ValueError(f"An existing item in mods/h2mod/run conflicts with {entry.name}. "
                             "Back up the conflicting item and move it out of the runtime before retrying.")
        targets[target] = entry
    for old in run.iterdir():
        if old.is_symlink() and (old not in targets or os.readlink(old) != str(targets[old])):
            old.unlink()
    for target, entry in targets.items():
        if not target.is_symlink():
            target.symlink_to(entry)
        if os.readlink(target) != str(entry):
            raise ValueError("Could not link the selected MW2 Remastered game files.")


if __name__ == "__main__":
    action, source, root, prefix = sys.argv[1:]
    store = Path(root) / "mods/h2mod"
    appdata = Path(prefix) / "drive_c/users/crossover/AppData/Local/h2-mod"
    try:
        if action == "ready":
            sys.exit(0 if data_ready(appdata, store) else 1)
        elif action == "stage":
            stage(Path(source), store / "run")
        elif action == "check":
            if not Path(source).is_dir():
                raise ValueError("MW2 Remastered folder unavailable.")
            lines = list(inspect_game(Path(source), appdata))
            if not local_file(store / "h2-mod.exe") or not data_ready(appdata, store):
                lines.append("H2-Mod setup is incomplete for this launch mode. Launch it once while connected.")
            print("\n\n".join(lines))
        else:
            sys.exit(2)
    except ValueError as error:
        print(error)
        sys.exit(1)
    except OSError as error:
        print(f"Could not access MW2 Remastered files ({error.strerror}). Check the game folder and disk permissions.")
        sys.exit(1)

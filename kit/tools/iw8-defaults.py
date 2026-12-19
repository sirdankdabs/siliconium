"""Install Warzone defaults in the selected game folder, outside Wine's prefixes."""
from contextlib import contextmanager
import errno
import hashlib
import os
from pathlib import Path
import stat
import sys


PAYLOAD = Path(__file__).parent.parent / "payload" / "iw8mod"
CLIENT_SHA256 = "d136413bb6f1ecaec8aba9427ff39612232f8cc769e99bbfad4d560626b6950c"
# Unmodified previous Siliconium stock copies that may be upgraded in place.
# Any file with a different digest is treated as a player customization and kept.
UPGRADEABLE_SHA256 = {
    "Bots.gsc": frozenset({
        "229c4551bfd79a31b98d39e247910ad7b40b57e7ff48c4cb0e5891c4af2a6218",
        "657a7b29d9eb78494ddfaf88d71f5184c181ada4b1b48597541a13745db07449",
        "217ef248137ca9eef9bf3fda3c0764465b04ef323f3b909c93730e854246e71e",
        "550de59cafb1afa19ac40f515f293a8bdf6935b3f5f5f3d2032ed29171854bc4",
        "4e65c377a59dd3935e485dce159d3fa278a3bb03b2efc66f5230ca0041118f71",
        "3cd037996ab91f8423708a5418950f1a6bb994f9e533a2ce30dd71329eb9cc95",
        "e972213c098ebb3d98021186134132fb0b00ec5fe9a507a5645f50105be33763",
        "977c6f549ca548c37439d6c67d7f32fbb2c8672f7434124f47a23ef3cee7fd15",
        "e0d7f6363e8a60e7df0246a930509f398de00b6ebe0d77a5ed54cfbc070f1e78",
    }),
    "LUIRoot.lua": frozenset({
        "3d0b8e587aa636c0bf2dbc3b798dd3570a766654e38b6095b31b229999a897dd",
        "e3d59ad32752de08ee2430b7f8499cdac46a40dfef05fd75f258a7c71a1930bd",
        "b6661da4458baf104b32556ac41e831248732f9d576cde6510efc24742d722ce",
        "07971529e5804781f2fff1504c977e560094f4f3ed711bb44e3d01a7c2fd2075",
        "c8afa9b1ccb8c1f6408a5ad5d3267e9df0cb312d99249cdea65f61176603e13e",
        "7f2208229f13d482eb189f51eb21b97c4a8e5a62cc9bd0330b4139cc8a4c34ad",
        "4c884ff183cdd97a539f68662bce2d72a0ea8fd1b49046cf90d5ff8255be9b94",
        "139e574e07486e8d667a3f790074cc1e6a529aad052b559fe18cbec335d9a408",
    }),
}

# Superseded stock Siliconium LUIStartup.lua copies that were replaced by LUIRoot.lua.
OBSOLETE_LUA_SHA256 = {
    "LUIStartup.lua": frozenset({
        "3c6a303764c6e2c91bf41734390022a957f6cb0189ed6055cae09ad468c72dde",
    }),
}


def local_name(parent, name):
    # Wine treats case variants as the same file, even on a case-sensitive disk.
    matches = [item for item in os.listdir(parent) if item.lower() == name.lower()]
    if len(matches) > 1:
        sys.exit(f"More than one entry matches {name}. Keep only one copy.")
    return matches[0] if matches else name


@contextmanager
def directory(name, parent=None):
    if parent is not None:
        name = local_name(parent, name)
        try:
            os.mkdir(name, dir_fd=parent)
        except FileExistsError:
            pass
    fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
    try:
        yield fd
    finally:
        os.close(fd)


def read_regular_sha256(folder, name):
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=folder)
    with os.fdopen(fd, "rb") as src:
        return hashlib.sha256(src.read()).hexdigest()


def write_new(folder, name, data):
    fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644, dir_fd=folder)
    try:
        with os.fdopen(fd, "wb") as out:
            out.write(data)
    except OSError:
        os.unlink(name, dir_fd=folder)
        raise


def install_default(folder, resource, *, payload_rel=None, repair_empty=False):
    name = local_name(folder, resource)
    replace_in_place = False
    try:
        info = os.stat(name, dir_fd=folder, follow_symlinks=False)
    except FileNotFoundError:
        info = None
    else:
        if not stat.S_ISREG(info.st_mode):
            sys.exit(f"Check {name} in the Warzone folder. It must be a regular file.")
        if info.st_size:
            legacy = UPGRADEABLE_SHA256.get(resource)
            if not legacy or read_regular_sha256(folder, name) not in legacy:
                return  # Keep the player's client and script customizations.
            replace_in_place = True
        elif not repair_empty:
            sys.exit(f"{name} is empty. Move it aside and launch again to install the bundled client.")
        else:
            replace_in_place = True

    source = PAYLOAD / (payload_rel or resource)
    data = source.read_bytes()
    if not data or (resource == "version.dll" and hashlib.sha256(data).hexdigest() != CLIENT_SHA256):
        sys.exit(f"The bundled {resource} is damaged. Reinstall Siliconium.")

    # Publish a complete file without replacing a client that appeared during
    # the copy. The temporary file and its destination share a filesystem.
    tmp = f".sil-{resource}-{os.getpid()}.tmp"
    write_new(folder, tmp, data)
    if replace_in_place:  # Empty scripts or unmodified legacy stock copies only.
        try:
            os.replace(tmp, name, src_dir_fd=folder, dst_dir_fd=folder)
        except OSError:
            os.unlink(tmp, dir_fd=folder)
            raise
        return
    try:
        os.link(tmp, name, src_dir_fd=folder, dst_dir_fd=folder, follow_symlinks=False)
    except OSError as error:
        if error.errno not in (errno.ENOTSUP, errno.EPERM, errno.ENOSYS):
            raise
        # External volumes such as exFAT may not support hard links.
        write_new(folder, name, data)
    finally:
        os.unlink(tmp, dir_fd=folder)


def remove_obsolete(folder, resource):
    legacy = OBSOLETE_LUA_SHA256.get(resource)
    if not legacy:
        return
    name = local_name(folder, resource)
    try:
        info = os.stat(name, dir_fd=folder, follow_symlinks=False)
    except FileNotFoundError:
        return
    if stat.S_ISREG(info.st_mode) and read_regular_sha256(folder, name) in legacy:
        os.unlink(name, dir_fd=folder)


if __name__ == "__main__":
    try:
        with directory(sys.argv[1]) as game:
            # Recheck the selected folder through the same descriptor used for writes.
            exe = local_name(game, "ModernWarfare.exe")
            if not stat.S_ISREG(os.stat(exe, dir_fd=game, follow_symlinks=False).st_mode):
                sys.exit("Select a Warzone folder containing a regular ModernWarfare.exe.")
            install_default(game, "version.dll")
            with directory(".iw8-mod", game) as mod:
                with directory("custom_scripts", mod) as scripts:
                    install_default(scripts, "Bots.gsc", repair_empty=True)
                with directory("assets", mod) as assets, \
                     directory("lua_addon", assets) as lua_addon, \
                     directory("ui", lua_addon) as ui:
                    remove_obsolete(ui, "LUIStartup.lua")
                    install_default(
                        ui,
                        "LUIRoot.lua",
                        payload_rel=Path("lua_addon") / "ui" / "LUIRoot.lua",
                        repair_empty=True,
                    )
    except OSError as error:
        sys.exit(str(error))

#!/bin/bash
# Verify Plutonium MW3 Dedicated Server Depot Downloader (depotdownloader.sh,
# mw3-depot.py, mw3-depot.sh, MW3DownloadSheet.swift, Model.swift,
# PlutoniumLauncherView.swift) covering H2, H5, H6, H7, M12, M13, M14, M15, M16
# in complete isolation without touching any real user files, Steam installs, or network.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}

bash -n "$kit/tools/depotdownloader.sh"
bash -n "$kit/tools/dl-progress.sh"
bash -n "$kit/mw3-depot.sh"
/usr/bin/python3 -m py_compile "$kit/tools/mw3-depot.py"

tmp=$(mktemp -d)
cleanup() {
  chmod -R u+rwx "$tmp" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
# 1. Unit tests: H2 destination containment, stage ownership & transactional
#    rollback + H7 confirmed killpg + M13 incremental free-space + M14 real
#    SteamKit 3.2.0 flags, strict PE32, complete manifests & SHA-1 + M15
#    Plutonium prefix & winpath check + MW3 telemetry baselines.
# ---------------------------------------------------------------------------
/usr/bin/python3 - "$kit/tools/mw3-depot.py" "$kit" "$tmp" <<'PY'
import errno, hashlib, importlib.util, io, json, os, shutil, stat, struct, subprocess, sys, zipfile

mod_path, kit_dir, tmp_dir = sys.argv[1], sys.argv[2], sys.argv[3]
spec = importlib.util.spec_from_file_location("mw3_depot", mod_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


def make_pe(
    machine=0x014C,
    opt_magic=0x010B,
    total_size=8192,
    num_sections=1,
    opt_size=0xE0,
    raw_ptr=0x400,
    raw_size=None,
    size_of_headers=0x400,
    size_of_image=None,
):
    buf = bytearray(total_size)
    buf[0:2] = b"MZ"
    e_lfanew = 0x80
    struct.pack_into("<I", buf, 0x3C, e_lfanew)
    buf[e_lfanew : e_lfanew + 4] = b"PE\x00\x00"
    struct.pack_into("<H", buf, e_lfanew + 4, machine)
    struct.pack_into("<H", buf, e_lfanew + 6, num_sections)
    struct.pack_into("<H", buf, e_lfanew + 20, opt_size)
    struct.pack_into("<H", buf, e_lfanew + 22, 0x2102)
    opt_off = e_lfanew + 24
    if opt_size >= 2 and opt_off + 2 <= total_size:
        struct.pack_into("<H", buf, opt_off, opt_magic)
    if opt_size >= 96 and opt_off + 96 <= total_size:
        img_sz = size_of_image if size_of_image is not None else max(total_size, 0x2000)
        struct.pack_into("<I", buf, opt_off + 32, 0x1000)  # SectionAlignment
        struct.pack_into("<I", buf, opt_off + 36, 0x200)   # FileAlignment
        struct.pack_into("<I", buf, opt_off + 56, img_sz)  # SizeOfImage
        struct.pack_into("<I", buf, opt_off + 60, size_of_headers)  # SizeOfHeaders
        struct.pack_into("<I", buf, opt_off + 92, 16)      # NumberOfRvaAndSizes
    sec_off = opt_off + opt_size
    if num_sections > 0 and sec_off + 40 <= total_size:
        rsz = raw_size if raw_size is not None else max(0, total_size - raw_ptr)
        buf[sec_off : sec_off + 8] = b".text\x00\x00\x00"
        struct.pack_into("<IIII", buf, sec_off + 8, max(rsz, 0x1000), 0x1000, rsz, raw_ptr)
    return bytes(buf)


def make_zip(member="a.txt", payload=b"hello-iw5" * 16):
    bio = io.BytesIO()
    with zipfile.ZipFile(bio, "w", compression=zipfile.ZIP_STORED) as zf:
        zf.writestr(member, payload)
    return bio.getvalue()


def _varint(n):
    out = bytearray()
    while n >= 0x80:
        out.append((n & 0x7F) | 0x80)
        n >>= 7
    out.append(n)
    return bytes(out)


def make_manifest(
    depot_id: int,
    manifest_gid: int,
    entries: list[tuple],
    include_sig: bool = True,
    include_eof: bool = True,
) -> bytes:
    """Build SteamKit 3.2.0 binary DepotManifest. Each entry is (rel, size, flags[, sha_bytes])."""
    payload = bytearray()
    total_size = 0
    for item in entries:
        if len(item) == 4:
            rel, size, flags, sha_b = item
        else:
            rel, size, flags = item
            sha_b = b""
        total_size += size
        rb = rel.encode("utf-8")
        fm = b"\x0a" + _varint(len(rb)) + rb + b"\x10" + _varint(size) + b"\x18" + _varint(flags)
        if sha_b:
            fm += b"\x2a" + _varint(len(sha_b)) + sha_b
        payload += b"\x0a" + _varint(len(fm)) + fm
    meta = (
        b"\x08" + _varint(depot_id)
        + b"\x10" + _varint(manifest_gid)
        + b"\x28" + _varint(total_size)
        + b"\x30" + _varint(total_size)
    )
    out = (
        struct.pack("<II", mod.MANIFEST_PAYLOAD_MAGIC, len(payload))
        + bytes(payload)
        + struct.pack("<II", mod.MANIFEST_METADATA_MAGIC, len(meta))
        + meta
    )
    if include_sig:
        out += struct.pack("<II", mod.MANIFEST_SIGNATURE_MAGIC, 0)
    if include_eof:
        out += struct.pack("<I", mod.MANIFEST_EOF_MAGIC)
    return out


def sha1(data: bytes) -> bytes:
    return hashlib.sha1(data).digest()


# H2: Destination containment checks (case-insensitive steamapps/common, symlinks, system dirs, 64-bit folder)
pfx = os.path.join(tmp_dir, "pfx-steam")
sc_dir = os.path.join(pfx, "drive_c", "Program Files (x86)", "Steam", "SteamApps", "Common")
os.makedirs(sc_dir, exist_ok=True)
ok, _, _ = mod.validate_destination_dir(os.path.join(tmp_dir, "AnySteam", "SteamApps", "Common", "MW3"), pfx)
assert not ok, "Mixed-case SteamApps/Common must be rejected"
ok, _, _ = mod.validate_destination_dir(os.path.join(tmp_dir, "STEAMAPPS", "COMMON", "MW3"), pfx)
assert not ok, "Uppercase STEAMAPPS/COMMON must be rejected"
sym_escape = os.path.join(tmp_dir, "sneaky-link")
os.symlink(sc_dir, sym_escape)
ok, _, _ = mod.validate_destination_dir(os.path.join(sym_escape, "MW3"), pfx)
assert not ok, "Symlink ancestor escaping into steamapps/common must be rejected"
ok, _, _ = mod.validate_destination_dir(sym_escape, pfx)
assert not ok, "Symlink destination must be rejected"
real_parent = os.path.join(tmp_dir, "real-safe-parent")
os.makedirs(real_parent, exist_ok=True)
sym_parent = os.path.join(tmp_dir, "sym-safe-parent")
os.symlink(real_parent, sym_parent)
ok, _, _ = mod.validate_destination_dir(os.path.join(sym_parent, "MW3"), pfx)
assert not ok, "Any non-system symlinked ancestor must be rejected"
for sys_bad in ("/", "/System/MW3", "/Library/MW3", "/Applications/MW3", "/usr/local/mw3", "/etc/mw3", "/Volumes", "/Volumes/MySSD"):
    ok, _, _ = mod.validate_destination_dir(sys_bad, pfx)
    assert not ok, f"System/root path {sys_bad} must be rejected"
x64_dir = os.path.join(tmp_dir, "existing-x64")
os.makedirs(x64_dir, exist_ok=True)
open(os.path.join(x64_dir, "bink2w64.dll"), "wb").write(b"x64")
ok, _, _ = mod.validate_destination_dir(x64_dir, pfx)
assert not ok, "Existing 64-bit MW3 directory must be rejected"

# M14: Real 32-bit PE32 (with section table), ZIP central dir, FastFile, SteamKit 3.2.0 flags, & SHA-1 verification
iw5_dir = os.path.join(tmp_dir, "unit-iw5")
os.makedirs(os.path.join(iw5_dir, "main"), exist_ok=True)
os.makedirs(os.path.join(iw5_dir, "zone", "english"), exist_ok=True)
os.makedirs(os.path.join(iw5_dir, ".DepotDownloader"), exist_ok=True)

mss_bytes = make_pe(0x014C, 0x010B, 8192)
bink_bytes = make_pe(0x014C, 0x010B, 8192)
exe_bytes = make_pe(0x014C, 0x010B, 8192)
iw00_bytes = make_zip("base.txt")
iw01_bytes = make_zip("base2.txt")
loc_iwd_bytes = make_zip("en.txt")
ff_bytes = b"IWffu100" + b"Z" * 4096
ff2_bytes = b"IWffu100" + b"Y" * 4096
loc_txt = b"english\n"

open(os.path.join(iw5_dir, "mss32.dll"), "wb").write(mss_bytes)
open(os.path.join(iw5_dir, "binkw32.dll"), "wb").write(bink_bytes)
open(os.path.join(iw5_dir, "iw5mp.exe"), "wb").write(exe_bytes)
open(os.path.join(iw5_dir, "main", "iw_00.iwd"), "wb").write(iw00_bytes)
open(os.path.join(iw5_dir, "main", "iw_01.iwd"), "wb").write(iw01_bytes)
open(os.path.join(iw5_dir, "main", "localized_english_iw00.iwd"), "wb").write(loc_iwd_bytes)
open(os.path.join(iw5_dir, "zone", "english", "so_survival_mp_dome.ff"), "wb").write(ff_bytes)
open(os.path.join(iw5_dir, "zone", "english", "so_survival_mp_seatown.ff"), "wb").write(ff2_bytes)
open(os.path.join(iw5_dir, "localization.txt"), "wb").write(loc_txt)

m1_entries = [
    ("main", 0, mod.DEPOT_FILE_FLAG_DIRECTORY, b""),
    ("mss32.dll", len(mss_bytes), 0, sha1(mss_bytes)),
    ("binkw32.dll", len(bink_bytes), 0, sha1(bink_bytes)),
    ("iw5mp.exe", len(exe_bytes), mod.DEPOT_FILE_FLAG_EXECUTABLE, sha1(exe_bytes)),
    ("optional_symlink", 0, mod.DEPOT_FILE_FLAG_SYMLINK, b""),
    ("main\\iw_00.iwd", len(iw00_bytes), 0, sha1(iw00_bytes)),
    ("main\\iw_01.iwd", len(iw01_bytes), 0, sha1(iw01_bytes)),
]
m2_entries = [
    ("localization.txt", len(loc_txt), 0, sha1(loc_txt)),
    ("main\\localized_english_iw00.iwd", len(loc_iwd_bytes), 0, sha1(loc_iwd_bytes)),
    ("zone\\english\\so_survival_mp_dome.ff", len(ff_bytes), 0, sha1(ff_bytes)),
    ("zone\\english\\so_survival_mp_seatown.ff", len(ff2_bytes), 0, sha1(ff2_bytes)),
]
m1 = make_manifest(42682, 2661317971072643596, m1_entries)
m2 = make_manifest(42683, 1595601894688570808, m2_entries)
m1_path = os.path.join(iw5_dir, ".DepotDownloader", "42682_2661317971072643596.manifest")
m2_path = os.path.join(iw5_dir, ".DepotDownloader", "42683_1595601894688570808.manifest")
for mp, raw in ((m1_path, m1), (m2_path, m2)):
    open(mp, "wb").write(raw)
    open(mp + ".sha", "wb").write(sha1(raw))

ok, err = mod.verify_iw5_folder(iw5_dir, require_manifests=True)
assert ok, f"Valid 32-bit IW5 fixture (with 0x20 executable + 0x200 symlink + SHA-1) should pass: {err}"

# M14 bypass #1: 1,024-byte PE with zero sections and a 2-byte optional header MUST be rejected!
stub_1k = make_pe(0x014C, 0x010B, total_size=1024, num_sections=0, opt_size=2)
open(os.path.join(iw5_dir, "mss32.dll"), "wb").write(stub_1k)
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=False)
assert not ok, "M14: 1,024-byte zero-section / 2-byte-optional-header PE stub MUST be rejected"

# Larger PE with 0 sections or short optional header or out-of-bounds section MUST be rejected
open(os.path.join(iw5_dir, "mss32.dll"), "wb").write(make_pe(0x014C, 0x010B, total_size=8192, num_sections=0, opt_size=0xE0))
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=False)
assert not ok, "M14: zero-section PE must be rejected"

open(os.path.join(iw5_dir, "mss32.dll"), "wb").write(make_pe(0x014C, 0x010B, total_size=8192, num_sections=1, opt_size=2))
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=False)
assert not ok, "M14: 2-byte optional header PE must be rejected"

open(os.path.join(iw5_dir, "mss32.dll"), "wb").write(make_pe(0x014C, 0x010B, total_size=8192, num_sections=1, opt_size=0xE0, raw_ptr=0x400, raw_size=99999))
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=False)
assert not ok, "M14: out-of-bounds PE section must be rejected"

# 2-byte MZ stub & 64-bit PE32+ MUST be rejected
open(os.path.join(iw5_dir, "mss32.dll"), "wb").write(b"MZ")
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=False)
assert not ok, "2-byte MZ stub mss32.dll must be rejected"

open(os.path.join(iw5_dir, "mss32.dll"), "wb").write(make_pe(0x8664, 0x020B, 8192))
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=False)
assert not ok, "64-bit PE32+ mss32.dll must be rejected"
open(os.path.join(iw5_dir, "mss32.dll"), "wb").write(mss_bytes)

# M14 bypass #2: Correctly identified manifest with MISSING .sha companion MUST be rejected!
os.unlink(m1_path + ".sha")
assert mod.parse_steam_depot_manifest(m1_path) is None, "M14: manifest with missing .sha MUST be rejected"
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=True)
assert not ok, "M14: verify_iw5_folder must reject missing .sha"
open(m1_path + ".sha", "wb").write(sha1(m1))

# M14 bypass #3: Manifest truncated immediately after metadata with empty .sha (and even matching .sha) MUST be rejected!
m1_trunc = make_manifest(42682, 2661317971072643596, m1_entries, include_sig=False, include_eof=False)
open(m1_path, "wb").write(m1_trunc)
open(m1_path + ".sha", "wb").write(b"")
assert mod.parse_steam_depot_manifest(m1_path) is None, "M14: truncated manifest + empty .sha MUST be rejected"
open(m1_path + ".sha", "wb").write(sha1(m1_trunc))
assert mod.parse_steam_depot_manifest(m1_path) is None, "M14: truncated manifest missing EOF framing MUST be rejected"
open(m1_path, "wb").write(m1)
open(m1_path + ".sha", "wb").write(sha1(m1))

# M14 bypass #4: Manifest containing a missing executable (flag 0x20) + valid regular files MUST be rejected!
os.unlink(os.path.join(iw5_dir, "iw5mp.exe"))
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=True)
assert not ok, "M14: missing 0x20 executable MUST be rejected (0x20 is Executable, NOT Symlink!)"
open(os.path.join(iw5_dir, "iw5mp.exe"), "wb").write(exe_bytes)

# M14: Equal-length content corruption MUST be caught by manifest SHA-1 check!
assert len(b"ENGLISX\n") == len(loc_txt)
open(os.path.join(iw5_dir, "localization.txt"), "wb").write(b"ENGLISX\n")
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=True)
assert not ok, "M14: equal-length corrupted file MUST fail SHA-1 content verification"
open(os.path.join(iw5_dir, "localization.txt"), "wb").write(loc_txt)

# M14: Second .iwd archive corrupted while first is valid MUST be rejected!
open(os.path.join(iw5_dir, "main", "iw_01.iwd"), "wb").write(b"PK\x03\x04" + b"X" * 128)
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=False)
assert not ok, "M14: second corrupted .iwd (iw_01.iwd) MUST be rejected even when iw_00.iwd is valid"
open(os.path.join(iw5_dir, "main", "iw_01.iwd"), "wb").write(iw01_bytes)

# M14: Second so_survival_*.ff corrupted while first is valid MUST be rejected!
open(os.path.join(iw5_dir, "zone", "english", "so_survival_mp_seatown.ff"), "wb").write(b"BAD!" + b"Y" * 4096)
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=False)
assert not ok, "M14: second corrupted FastFile MUST be rejected even when first is valid"
open(os.path.join(iw5_dir, "zone", "english", "so_survival_mp_seatown.ff"), "wb").write(ff2_bytes)

# Manifest size mismatch MUST be rejected when require_manifests=True
open(os.path.join(iw5_dir, "localization.txt"), "wb").write(b"english-extra\n")
ok, _ = mod.verify_iw5_folder(iw5_dir, require_manifests=True)
assert not ok, "Manifest size mismatch must be rejected"
open(os.path.join(iw5_dir, "localization.txt"), "wb").write(loc_txt)

# ---------------------------------------------------------------------------
# H2: Stage ownership marker, unrelated staged notes.txt rejection, and
#     transactional mid-merge I/O error rollback!
# ---------------------------------------------------------------------------
def build_owned_stage_fixture(dest_root: str) -> str:
    os.makedirs(dest_root, exist_ok=True)
    ok_st, sdir, st_err = mod.ensure_owned_stage_dir(dest_root)
    assert ok_st, f"ensure_owned_stage_dir failed: {st_err}"
    os.makedirs(os.path.join(sdir, "main"), exist_ok=True)
    os.makedirs(os.path.join(sdir, "zone", "english"), exist_ok=True)
    os.makedirs(os.path.join(sdir, ".DepotDownloader", "staging", "main"), exist_ok=True)
    os.makedirs(os.path.join(sdir, ".DepotDownloader", "staging", "zone", "english"), exist_ok=True)
    open(os.path.join(sdir, ".DepotDownloader", "staging", "main", "part.bin"), "wb").write(b"staging-part")
    for rel, content in (
        ("mss32.dll", mss_bytes),
        ("binkw32.dll", bink_bytes),
        ("iw5mp.exe", exe_bytes),
        (os.path.join("main", "iw_00.iwd"), iw00_bytes),
        (os.path.join("main", "iw_01.iwd"), iw01_bytes),
        (os.path.join("main", "localized_english_iw00.iwd"), loc_iwd_bytes),
        (os.path.join("zone", "english", "so_survival_mp_dome.ff"), ff_bytes),
        (os.path.join("zone", "english", "so_survival_mp_seatown.ff"), ff2_bytes),
        ("localization.txt", loc_txt),
    ):
        open(os.path.join(sdir, rel), "wb").write(content)
    for name, raw in (
        ("42682_2661317971072643596.manifest", m1),
        ("42683_1595601894688570808.manifest", m2),
    ):
        mp = os.path.join(sdir, ".DepotDownloader", name)
        open(mp, "wb").write(raw)
        open(mp + ".sha", "wb").write(sha1(raw))
    return sdir

# (a) Unrelated staged notes.txt MUST be rejected & pre-existing destination notes.txt untouched!
dest_unrel = os.path.join(tmp_dir, "h2-unrelated")
stage_unrel = build_owned_stage_fixture(dest_unrel)
open(os.path.join(dest_unrel, "notes.txt"), "wb").write(b"PERSONAL-NOTES-DO-NOT-TOUCH")
open(os.path.join(stage_unrel, "notes.txt"), "wb").write(b"MALICIOUS-STAGED-OVERWRITE")
ok_m, err_m = mod.merge_stage_to_install(stage_unrel, dest_unrel)
assert not ok_m, "H2: merge_stage_to_install MUST reject unrelated staged notes.txt"
assert open(os.path.join(dest_unrel, "notes.txt"), "rb").read() == b"PERSONAL-NOTES-DO-NOT-TOUCH", \
    "H2: pre-existing destination notes.txt MUST remain untouched"
assert not os.path.exists(os.path.join(dest_unrel, "mss32.dll")), "H2: rejected merge must not move partial files"

# (b) Stage without ownership marker, missing install_dir binding, nested symlink, or symlinked stage/ancestor MUST be rejected!
dest_noown = os.path.join(tmp_dir, "h2-no-owner")
stage_noown = build_owned_stage_fixture(dest_noown)
os.unlink(os.path.join(stage_noown, mod.STAGE_OWNER_FILE))
ok_own, _ = mod.validate_stage_ownership(stage_noown, dest_noown)
assert not ok_own, "H2: missing .siliconium-mw3-owner must be rejected"
ok_m2, _ = mod.merge_stage_to_install(stage_noown, dest_noown)
assert not ok_m2, "H2: merge without valid owner marker must be rejected"

# Owner marker missing install_dir binding must be rejected
open(os.path.join(stage_noown, mod.STAGE_OWNER_FILE), "w", encoding="utf-8").write(
    json.dumps({"owner": "siliconium-mw3-stage", "version": 1, "uid": os.getuid()})
)
ok_own_nobind, _ = mod.validate_stage_ownership(stage_noown, dest_noown)
assert not ok_own_nobind, "H2: owner marker missing install_dir binding must be rejected"

# Nested symlink inside owned stage (including .DepotDownloader/staging/) must be rejected
mod.write_stage_owner_marker(stage_noown, dest_noown)
os.symlink("/etc/hosts", os.path.join(stage_noown, "main", "evil_link"))
ok_own_sym, _ = mod.validate_stage_ownership(stage_noown, dest_noown)
assert not ok_own_sym, "H2: nested symlink inside stage must be rejected"
os.unlink(os.path.join(stage_noown, "main", "evil_link"))

# H2-A: Official .DepotDownloader/staging/ accepted, symlinks inside staging/ rejected, other subdirs rejected!
ok_own_staging, staging_err = mod.validate_stage_ownership(stage_noown, dest_noown)
assert ok_own_staging, f"H2-A: official .DepotDownloader/staging/ layout must be accepted: {staging_err}"
os.symlink("/etc/hosts", os.path.join(stage_noown, ".DepotDownloader", "staging", "bad_link"))
ok_own_st_sym, _ = mod.validate_stage_ownership(stage_noown, dest_noown)
assert not ok_own_st_sym, "H2-A: symlink inside .DepotDownloader/staging/ must be rejected"
os.unlink(os.path.join(stage_noown, ".DepotDownloader", "staging", "bad_link"))
os.makedirs(os.path.join(stage_noown, ".DepotDownloader", "unexpected_dir"), exist_ok=True)
ok_own_bad_dd, _ = mod.validate_stage_ownership(stage_noown, dest_noown)
assert not ok_own_bad_dd, "H2-A: unexpected subdirectory inside .DepotDownloader/ must be rejected"
os.rmdir(os.path.join(stage_noown, ".DepotDownloader", "unexpected_dir"))

# H2-B: Interrupted post-commit cleanup preserves verified install; missing rollback backup refuses mixed rollback; stray .sil-mw3-json-* cleaned!
dest_h2b_commit = os.path.join(tmp_dir, "h2b-committed")
stage_h2b_commit = build_owned_stage_fixture(dest_h2b_commit)
open(os.path.join(dest_h2b_commit, "mss32.dll"), "wb").write(b"OLD-MSS")
ok_mc, err_mc = mod.merge_stage_to_install(stage_h2b_commit, dest_h2b_commit, keep_rollback=True)
assert ok_mc, f"H2-B: merge with keep_rollback failed: {err_mc}"
ok_cm, err_cm = mod.commit_merge_journal(stage_h2b_commit)
assert ok_cm, f"H2-B: commit_merge_journal failed: {err_cm}"
shutil.rmtree(os.path.join(stage_h2b_commit, mod.ROLLBACK_DIR_NAME))
ok_rec_c, err_rec_c = mod.rollback_merge(stage_h2b_commit, dest_h2b_commit)
assert ok_rec_c, f"H2-B: committed cleanup must succeed: {err_rec_c}"
assert open(os.path.join(dest_h2b_commit, "mss32.dll"), "rb").read() == mss_bytes, "H2-B: committed install must stay intact"
assert os.path.isfile(os.path.join(dest_h2b_commit, "localization.txt")), "H2-B: newly installed file must remain after committed cleanup"

dest_h2b_mix = os.path.join(tmp_dir, "h2b-missing-bak")
stage_h2b_mix = build_owned_stage_fixture(dest_h2b_mix)
open(os.path.join(dest_h2b_mix, "mss32.dll"), "wb").write(b"OLD-MSS")
ok_mm, _ = mod.merge_stage_to_install(stage_h2b_mix, dest_h2b_mix, keep_rollback=True)
assert ok_mm
shutil.rmtree(os.path.join(stage_h2b_mix, mod.ROLLBACK_DIR_NAME))
ok_rec_mix, err_rec_mix = mod.rollback_merge(stage_h2b_mix, dest_h2b_mix)
assert not ok_rec_mix and "missing rollback backup" in err_rec_mix, \
    f"H2-B: in-progress journal with missing backup must fail cleanly, got ({ok_rec_mix}, {err_rec_mix})"
assert os.path.isfile(os.path.join(dest_h2b_mix, "localization.txt")), \
    "H2-B: failed rollback must not delete created files into a mixed install"
assert os.path.isfile(os.path.join(stage_h2b_mix, mod.MERGE_JOURNAL_FILE)), \
    "H2-B: failed rollback must preserve journal"

dest_h2b_tmp = os.path.join(tmp_dir, "h2b-stray-json-tmp")
stage_h2b_tmp = build_owned_stage_fixture(dest_h2b_tmp)
open(os.path.join(stage_h2b_tmp, ".sil-mw3-json-interrupted"), "wb").write(b"{partial")
open(os.path.join(stage_h2b_tmp, ".sil-mw3-state-interrupted"), "wb").write(b"{partial")
ok_stray, _, stray_err = mod.ensure_owned_stage_dir(dest_h2b_tmp)
assert ok_stray, f"H2-B: stray .sil-mw3-json-*/.sil-mw3-state-* temp files must be cleaned on admission: {stray_err}"
assert not os.path.lexists(os.path.join(stage_h2b_tmp, ".sil-mw3-json-interrupted"))
assert not os.path.lexists(os.path.join(stage_h2b_tmp, ".sil-mw3-state-interrupted"))

# H2-C: macOS AppleDouble (._* on exFAT/FAT32/SMB) and .DS_Store sidecars in staging
# must NOT block admission/verification/merge or get copied to <dest> or credited as
# reusable game bytes; spoofed non-AppleDouble ._* and symlinks MUST still be rejected!
appledouble_hdr = b"\x00\x05\x16\x07" + b"\x00\x02\x00\x00" + b"\x00" * 4088
dest_ad = os.path.join(tmp_dir, "h2c-appledouble")
stage_ad = build_owned_stage_fixture(dest_ad)
ad_paths = [
    os.path.join(stage_ad, "._.siliconium-mw3-owner"),
    os.path.join(stage_ad, "._.siliconium-iw5-depots.json"),
    os.path.join(stage_ad, ".DS_Store"),
    os.path.join(stage_ad, "main", "._iw_00.iwd"),
    os.path.join(stage_ad, "zone", "english", "._so_survival_mp_dome.ff"),
    os.path.join(stage_ad, ".DepotDownloader", "._42682_2661317971072643596.manifest"),
]
base_alloc_ad = mod.scan_allocated_bytes(stage_ad)
for ap in ad_paths:
    open(ap, "wb").write(b"\x00\x00\x00\x01Bud1" + b"\x00" * 4088 if ap.endswith(".DS_Store") else appledouble_hdr)
assert mod.scan_allocated_bytes(stage_ad) == base_alloc_ad, \
    "H2-C: AppleDouble / .DS_Store files must not be counted as staged game bytes"
ok_ad_adm, _, ad_adm_err = mod.ensure_owned_stage_dir(dest_ad)
assert ok_ad_adm, f"H2-C: genuine AppleDouble/.DS_Store sidecars must pass ensure_owned_stage_dir: {ad_adm_err}"
ok_ad_ent, ad_ent_err = mod.validate_stage_entries(stage_ad, require_all_manifests=True)
assert ok_ad_ent, f"H2-C: genuine AppleDouble/.DS_Store sidecars must pass validate_stage_entries: {ad_ent_err}"

# Spoofed ._* without AppleDouble magic MUST be rejected!
spoof_ad = os.path.join(stage_ad, "._not-appledouble.txt")
open(spoof_ad, "wb").write(b"NOT-APPLEDOUBLE-PAYLOAD")
ok_spoof, spoof_err = mod.validate_stage_entries(stage_ad, require_all_manifests=True)
assert not ok_spoof and "._not-appledouble.txt" in spoof_err, \
    f"H2-C: non-AppleDouble ._* file must still be rejected, got ({ok_spoof}, {spoof_err})"
os.unlink(spoof_ad)

# Symlink disguised as ._.siliconium-mw3-owner MUST be rejected!
os.unlink(os.path.join(stage_ad, "._.siliconium-mw3-owner"))
os.symlink("/etc/hosts", os.path.join(stage_ad, "._.siliconium-mw3-owner"))
ok_sym_ad, _ = mod.validate_stage_entries(stage_ad, require_all_manifests=True)
assert not ok_sym_ad, "H2-C: symlink named ._.siliconium-mw3-owner must be rejected"
os.unlink(os.path.join(stage_ad, "._.siliconium-mw3-owner"))
open(os.path.join(stage_ad, "._.siliconium-mw3-owner"), "wb").write(appledouble_hdr)

# .rollback/ containing ONLY .DS_Store / AppleDouble without a journal must not fail recovery
rb_ad = os.path.join(stage_ad, mod.ROLLBACK_DIR_NAME)
os.makedirs(rb_ad, exist_ok=True)
open(os.path.join(rb_ad, ".DS_Store"), "wb").write(b"\x00\x00\x00\x01Bud1")
open(os.path.join(rb_ad, "._000000.bak"), "wb").write(appledouble_hdr)
ok_rb_ad, rb_ad_err = mod.rollback_merge(stage_ad, dest_ad)
assert ok_rb_ad, f"H2-C: rollback dir with only macOS metadata must recover cleanly: {rb_ad_err}"

# Full merge with genuine AppleDouble sidecars succeeds and NEVER copies them to <dest>
ok_merge_ad, merge_ad_err = mod.merge_stage_to_install(stage_ad, dest_ad)
assert ok_merge_ad, f"H2-C: merge_stage_to_install must succeed with AppleDouble sidecars: {merge_ad_err}"
assert os.path.isfile(os.path.join(dest_ad, "mss32.dll")), "H2-C: manifest files must merge to destination"
assert not os.path.exists(os.path.join(dest_ad, "._.siliconium-mw3-owner")), \
    "H2-C: AppleDouble sidecar must never be merged into destination"
assert not os.path.exists(os.path.join(dest_ad, "main", "._iw_00.iwd")), \
    "H2-C: nested AppleDouble sidecar must never be merged into destination"
assert not os.path.exists(os.path.join(dest_ad, ".DS_Store")), \
    "H2-C: .DS_Store must never be merged into destination"

# M14-A: PE32 section starting inside SizeOfHeaders (after section table) must be rejected!
pe_overlap = bytearray(make_pe(total_size=8192))
struct.pack_into("<I", pe_overlap, 0x80 + 24 + 0xE0 + 20, 0x200)  # raw_ptr=0x200 < SizeOfHeaders(0x400)
pe_overlap_p = os.path.join(tmp_dir, "bad_pe_hdr_overlap.dll")
open(pe_overlap_p, "wb").write(bytes(pe_overlap))
ok_ov_pe, _ = mod.verify_pe32_binary(pe_overlap_p)
assert not ok_ov_pe, "M14-A: PE32 section starting inside SizeOfHeaders must be rejected"

# H7-A: Abandoned session with dead supervisor PID but live downloader pgid MUST be preserved by sweep!
h7_sess_root = os.path.join(tmp_dir, "h7-live-pgid-sessions")
os.makedirs(h7_sess_root, mode=0o700, exist_ok=True)
live_group_proc = subprocess.Popen(["/bin/sleep", "30"], start_new_session=True)
try:
    h7_sess_dir = os.path.join(h7_sess_root, "sess-999999-livepgid")
    os.makedirs(h7_sess_dir, mode=0o700, exist_ok=True)
    mod._write_session_meta(h7_sess_dir, 999999, child_pgid=live_group_proc.pid, unconfirmed=True)
    rm_cnt, sw_errs = mod.sweep_abandoned_sessions(tmp_dir, h7_sess_root)
    assert rm_cnt == 0, f"H7-A: sweep MUST NOT remove session with live child pgid, removed={rm_cnt}"
    assert os.path.isdir(h7_sess_dir), "H7-A: session directory with live child pgid must be preserved"
    assert any("live downloader process group" in e for e in sw_errs), f"H7-A: sweep must report live pgid error: {sw_errs}"
finally:
    mod.terminate_process_group(live_group_proc)
rm_cnt2, sw_errs2 = mod.sweep_abandoned_sessions(tmp_dir, h7_sess_root)
assert rm_cnt2 == 1 and not sw_errs2 and not os.path.exists(h7_sess_dir), \
    f"H7-A: sweep should remove session once child pgid is dead: rm={rm_cnt2} errs={sw_errs2}"

# Symlinked ancestor of stage must be rejected
sym_anc_stage = os.path.join(sym_parent, "h2-sym-anc", mod.STAGE_DIR_NAME)
ok_own_anc, _ = mod.validate_stage_ownership(sym_anc_stage, os.path.join(sym_parent, "h2-sym-anc"))
assert not ok_own_anc, "H2: symlinked ancestor of stage must be rejected"

# (c) Mid-merge crash recovery via ensure_owned_stage_dir() restores journaled files!
dest_crash = os.path.join(tmp_dir, "h2-crash-recover")
stage_crash = build_owned_stage_fixture(dest_crash)
rb_crash = os.path.join(stage_crash, mod.ROLLBACK_DIR_NAME)
os.makedirs(rb_crash, exist_ok=True)
open(os.path.join(rb_crash, "000000.bak"), "wb").write(b"PRE-CRASH-MSS32")
open(os.path.join(dest_crash, "mss32.dll"), "wb").write(mss_bytes)
os.unlink(os.path.join(stage_crash, "mss32.dll"))
open(os.path.join(dest_crash, "localization.txt"), "wb").write(loc_txt)
os.unlink(os.path.join(stage_crash, "localization.txt"))
mod._write_json_durable(
    os.path.join(stage_crash, mod.MERGE_JOURNAL_FILE),
    {
        "version": 1,
        "install_dir": os.path.realpath(dest_crash),
        "status": "in_progress",
        "replaced": [{"rel": "mss32.dll", "backup": "000000.bak", "replaced": False}],
        "created_files": [{"rel": "localization.txt", "created": False}],
        "created_dirs": [],
    },
)
ok_rec, _, err_rec = mod.ensure_owned_stage_dir(dest_crash)
assert ok_rec, f"H2: crash recovery via ensure_owned_stage_dir failed: {err_rec}"
assert open(os.path.join(dest_crash, "mss32.dll"), "rb").read() == b"PRE-CRASH-MSS32", \
    "H2: crash recovery must restore replaced destination file"
assert not os.path.exists(os.path.join(dest_crash, "localization.txt")), \
    "H2: crash recovery must remove newly created destination file"
assert os.path.isfile(os.path.join(stage_crash, "mss32.dll")), \
    "H2: crash recovery must move staged file back to stage"

# (c) Mid-merge I/O error MUST cleanly roll back EVERY previously replaced file AND delete newly created files!
dest_rb = os.path.join(tmp_dir, "h2-rollback")
stage_rb = build_owned_stage_fixture(dest_rb)
open(os.path.join(dest_rb, "binkw32.dll"), "wb").write(b"ORIGINAL-BINKW32-DATA")
open(os.path.join(dest_rb, "mss32.dll"), "wb").write(b"ORIGINAL-MSS32-DATA")
open(os.path.join(dest_rb, "notes.txt"), "wb").write(b"PERSONAL-NOTES")

orig_replace = mod.os.replace
dest_moves = [0]
def failing_replace(src, dst):
    real_dest_rb = os.path.realpath(dest_rb)
    real_stage_rb = os.path.realpath(stage_rb)
    real_rollback_rb = os.path.realpath(os.path.join(stage_rb, mod.ROLLBACK_DIR_NAME))
    real_src = os.path.realpath(src)
    # Fail on the 3rd staged-file move into dest_rb (excluding .rollback/ restores!)
    if real_src.startswith(real_stage_rb + os.sep) and \
       not real_src.startswith(real_rollback_rb + os.sep) and \
       not os.path.realpath(dst).startswith(real_stage_rb + os.sep) and \
       os.path.realpath(os.path.dirname(dst)).startswith(real_dest_rb):
        dest_moves[0] += 1
        if dest_moves[0] == 3:
            raise OSError(errno.EIO, "simulated mid-merge I/O error")
    return orig_replace(src, dst)

mod.os.replace = failing_replace
try:
    ok_rb, err_rb = mod.merge_stage_to_install(stage_rb, dest_rb)
finally:
    mod.os.replace = orig_replace

assert not ok_rb, "H2: mid-merge I/O error must return failure"
assert dest_moves[0] == 3, f"Expected failure on 3rd move, got {dest_moves[0]}"
assert open(os.path.join(dest_rb, "binkw32.dll"), "rb").read() == b"ORIGINAL-BINKW32-DATA", \
    "H2 ROLLBACK VIOLATION: previously replaced binkw32.dll was NOT restored!"
assert open(os.path.join(dest_rb, "mss32.dll"), "rb").read() == b"ORIGINAL-MSS32-DATA", \
    "H2 ROLLBACK VIOLATION: mss32.dll was corrupted or lost!"
assert open(os.path.join(dest_rb, "notes.txt"), "rb").read() == b"PERSONAL-NOTES", \
    "H2 ROLLBACK VIOLATION: unrelated personal notes.txt was modified!"
assert not os.path.exists(os.path.join(dest_rb, "iw5mp.exe")), \
    "H2 ROLLBACK VIOLATION: newly placed iw5mp.exe was NOT removed on rollback!"
assert not os.path.exists(os.path.join(dest_rb, "localization.txt")), \
    "H2 ROLLBACK VIOLATION: newly placed localization.txt was NOT removed on rollback!"
assert not os.path.exists(os.path.join(stage_rb, mod.ROLLBACK_DIR_NAME)), \
    "H2: .rollback dir should be removed after complete rollback"
assert not os.path.exists(os.path.join(stage_rb, mod.MERGE_JOURNAL_FILE)), \
    "H2: merge journal should be removed after complete rollback"

# ---------------------------------------------------------------------------
# H7: terminate_process_group MUST return bool and preserve session dir when
#     a process group survives SIGKILL!
# ---------------------------------------------------------------------------
class _SurvivingGroupProc:
    pid = 424242
    def poll(self):
        return 0  # Exited leader, simulating live orphan child in same pgid!
    def terminate(self):
        pass
    def kill(self):
        pass
    def wait(self, timeout=None):
        return 0

orig_killpg = mod.os.killpg
orig_sleep = mod.time.sleep
def _mock_live_killpg(pgid, sig):
    return None  # Pretend pgid stays alive forever even after SIGKILL
mod.os.killpg = _mock_live_killpg
mod.time.sleep = lambda _t: None
try:
    fake_proc = _SurvivingGroupProc()
    term_res = mod.terminate_process_group(fake_proc, grace_sec=0.05)
    assert term_res is False, f"H7 VIOLATION: surviving process group must return False, got {term_res!r}"
    # Verify cleanup_session_dir preserves session dir rather than racing a live process group!
    fake_sess = os.path.join(tmp_dir, "h7-preserved-sess")
    os.makedirs(fake_sess, exist_ok=True)
    mod.ACTIVE_PROC = fake_proc
    mod.ACTIVE_SESSION_DIR = fake_sess
    clean_res = mod.cleanup_session_dir()
    assert clean_res is False, "H7: cleanup_session_dir must return False when process group survives"
    assert os.path.isdir(fake_sess), "H7: session dir MUST be preserved when process group survives"
finally:
    mod.os.killpg = orig_killpg
    mod.time.sleep = orig_sleep
    mod.ACTIVE_PROC = None
    mod.ACTIVE_PROC_UNCONFIRMED = False
    mod.ACTIVE_SESSION_DIR = None

# H7: Signal deferred during _SPAWN_GUARD_ACTIVE never leaves child unregistered!
import signal as _sig
mod._install_signal_handlers()
mod.TEARDOWN_IN_PROGRESS = False
mod._PENDING_SIGNAL = None
mod._SPAWN_GUARD_ACTIVE = True
try:
    os.kill(os.getpid(), _sig.SIGTERM)
    assert mod._PENDING_SIGNAL == _sig.SIGTERM, "H7: SIGTERM during spawn guard must be recorded in _PENDING_SIGNAL"
    assert mod.TEARDOWN_IN_PROGRESS is False, "H7: spawn guard must defer teardown until ACTIVE_PROC is registered"
finally:
    mod._SPAWN_GUARD_ACTIVE = False
    mod._PENDING_SIGNAL = None
    mod.TEARDOWN_IN_PROGRESS = False
    _sig.signal(_sig.SIGTERM, _sig.SIG_DFL)
    _sig.signal(_sig.SIGINT, _sig.SIG_DFL)
    _sig.signal(_sig.SIGHUP, _sig.SIG_DFL)

# ---------------------------------------------------------------------------
# M13: Resume queue + incremental free-space crediting (8 GB staged on 9 GB free!)
# ---------------------------------------------------------------------------
st_inprog = {
    "depots": {"42682": "2661317971072643596", "42683": "1595601894688570808"},
    "in_progress": ["42683"],
    "last_verify_failed": False,
}
q = mod.build_download_queue(iw5_dir, st_inprog, revalidate=False)
assert [item[0] for item in q] == ["42683"], f"in_progress depot 42683 must be re-queued, got {q}"

st_failed = {
    "depots": {"42682": "2661317971072643596", "42683": "1595601894688570808"},
    "in_progress": [],
    "last_verify_failed": True,
}
q2 = mod.build_download_queue(iw5_dir, st_failed, revalidate=False)
assert [item[0] for item in q2] == ["42682", "42683"], f"last_verify_failed must re-queue all depots, got {q2}"

# M13 incremental free space: interrupted Depot 1 with 8 GB staged on a 9 GB free drive MUST SUCCEED!
m13_dest = os.path.join(tmp_dir, "m13-space")
os.makedirs(m13_dest, exist_ok=True)
ok_s, m13_stage, _ = mod.ensure_owned_stage_dir(m13_dest)
assert ok_s
staged_big = os.path.join(m13_stage, "main", "iw_00.iwd")
os.makedirs(os.path.dirname(staged_big), exist_ok=True)
open(staged_big, "wb").write(b"real-data")

orig_lstat = mod.os.lstat
class _FakeStat:
    def __init__(self, real_st, sz, blocks):
        self.st_mode = real_st.st_mode
        self.st_uid = real_st.st_uid
        self.st_size = sz
        self.st_blocks = blocks
def _fake_lstat_8gb(path):
    st = orig_lstat(path)
    if os.path.abspath(path) == os.path.abspath(staged_big):
        return _FakeStat(st, 8_000_000_000, 8_000_000_000 // 512)
    return st

mod.os.lstat = _fake_lstat_8gb
try:
    ok_sp, avail_sp, req_sp = mod.check_free_space(m13_dest, list(mod.DEPOTS), avail_override=9_000_000_000)
finally:
    mod.os.lstat = orig_lstat

assert ok_sp, f"M13 VIOLATION: 8 GB staged on 9 GB free drive MUST succeed (required={req_sp}, avail={avail_sp})"
assert req_sp < 9_000_000_000, f"M13: expected incremental required < 9 GB, got {req_sp}"

# Fully staged retry (empty queue) only requires MIN_HEADROOM_BYTES (256 MiB)
ok_full, _, req_full = mod.check_free_space(m13_dest, [], avail_override=512 * 1024 * 1024)
assert ok_full and req_full == mod.MIN_HEADROOM_BYTES, f"M13: fully-staged retry should require {mod.MIN_HEADROOM_BYTES}, got {req_full}"

# Sparse 0-block staged file MUST receive ZERO credit!
def _fake_lstat_sparse(path):
    st = orig_lstat(path)
    if os.path.abspath(path) == os.path.abspath(staged_big):
        return _FakeStat(st, 8_000_000_000, 0)
    return st

mod.os.lstat = _fake_lstat_sparse
try:
    ok_sparse, _, req_sparse = mod.check_free_space(m13_dest, list(mod.DEPOTS), avail_override=9_000_000_000)
finally:
    mod.os.lstat = orig_lstat

assert not ok_sparse and req_sparse > 16_000_000_000, f"M13: 0-block sparse file must get 0 credit, got req={req_sparse}"

# M13: Completed Depot 1 files MUST NOT be double-credited against pending Depot 2!
m13_d1done = os.path.join(tmp_dir, "m13-d1-done")
os.makedirs(m13_d1done, exist_ok=True)
ok_s2, m13_stage2, _ = mod.ensure_owned_stage_dir(m13_d1done)
assert ok_s2
os.makedirs(os.path.join(m13_stage2, "main"), exist_ok=True)
os.makedirs(os.path.join(m13_stage2, ".DepotDownloader"), exist_ok=True)
d1_file = os.path.join(m13_stage2, "main", "iw_00.iwd")
open(d1_file, "wb").write(iw00_bytes)
m1_small = make_manifest(42682, 2661317971072643596, [("main\\iw_00.iwd", len(iw00_bytes), 0, sha1(iw00_bytes))])
m1_sp = os.path.join(m13_stage2, ".DepotDownloader", "42682_2661317971072643596.manifest")
open(m1_sp, "wb").write(m1_small)
open(m1_sp + ".sha", "wb").write(sha1(m1_small))

def _fake_lstat_d1_8gb(path):
    st = orig_lstat(path)
    if os.path.abspath(path) == os.path.abspath(d1_file):
        return _FakeStat(st, 8_458_000_000, 8_458_000_000 // 512)
    return st

mod.os.lstat = _fake_lstat_d1_8gb
try:
    # Only Depot 2 pending (7.784 GB), 0 B of Depot 2 staged: MUST require ~8.27 GB (NOT 256 MiB!) and succeed on 9 GB!
    ok_d2, _, req_d2 = mod.check_free_space(m13_d1done, [mod.DEPOTS[1]], avail_override=9_000_000_000)
finally:
    mod.os.lstat = orig_lstat
assert ok_d2 and req_d2 > 7_784_000_000 and req_d2 < 9_000_000_000, \
    f"M13: Depot 1 files must not double-credit Depot 2 (expected ~8.27 GB, got {req_d2})"

# ---------------------------------------------------------------------------
# M15: Plutonium prefix resolution (6 components, NOT drive_c!) + checked winpath.sh
# ---------------------------------------------------------------------------
mock_pfx = os.path.join(tmp_dir, "m15-prefix")
mock_plut = os.path.join(mock_pfx, "drive_c", "users", "crossover", "AppData", "Local", "Plutonium")
os.makedirs(os.path.join(mock_pfx, "dosdevices"), exist_ok=True)
os.makedirs(mock_plut, exist_ok=True)
assert mod._resolve_plutonium_prefix(mock_plut) == os.path.abspath(mock_pfx), \
    f"M15: expected {mock_pfx}, got {mod._resolve_plutonium_prefix(mock_plut)}"

long_dest = os.path.join(tmp_dir, "very-long-parent-folder-name-to-exceed-eighty-windows-chars", "Call of Duty Modern Warfare 3")
os.makedirs(long_dest, exist_ok=True)
open(os.path.join(mock_plut, "config.json"), "w", encoding="utf-8").write('{"token":"t"}\n')
l_state, l_err = mod.link_plutonium_config(kit_dir, mock_plut, long_dest, plutonium_prefix=mock_pfx)
assert l_state == "linked", f"M15: expected linked with real prefix, got {l_state}: {l_err}"
cfg_data = json.load(open(os.path.join(mock_plut, "config.json"), encoding="utf-8"))
assert cfg_data["iw5Path"].startswith("P:\\"), f"M15: long path should map via real prefix dosdevices (P:\\), got {cfg_data['iw5Path']}"
assert os.path.islink(os.path.join(mock_pfx, "dosdevices", "p:")), "M15: dosdevices/p: must exist in real prefix"
assert not os.path.exists(os.path.join(mock_pfx, "drive_c", "dosdevices")), "M15: must NOT create dosdevices inside drive_c"

# M15 negative: failing winpath.sh MUST fail link_plutonium_config and leave config.json untouched!
bad_kit = os.path.join(tmp_dir, "m15-bad-kit")
os.makedirs(os.path.join(bad_kit, "tools"), exist_ok=True)
open(os.path.join(bad_kit, "tools", "winpath.sh"), "w", encoding="utf-8").write("sil_winpath() { return 1; }\n")
open(os.path.join(bad_kit, "tools", "plutonium-config.py"), "w", encoding="utf-8").write(
    open(os.path.join(kit_dir, "tools", "plutonium-config.py"), encoding="utf-8").read()
)
open(os.path.join(mock_plut, "config.json"), "w", encoding="utf-8").write('{"token":"keep"}\n')
l_bad, l_bad_err = mod.link_plutonium_config(bad_kit, mock_plut, long_dest, plutonium_prefix=mock_pfx)
assert l_bad == "error", f"M15: failing winpath.sh MUST return error, got {l_bad}"
assert open(os.path.join(mock_plut, "config.json"), encoding="utf-8").read() == '{"token":"keep"}\n', \
    "M15: config.json must stay untouched when winpath.sh fails"

# M15-A negative: missing dosdevices/z: MUST fail link_plutonium_config when winpath returns Z:\!
z_kit = os.path.join(tmp_dir, "m15-z-kit")
os.makedirs(os.path.join(z_kit, "tools"), exist_ok=True)
open(os.path.join(z_kit, "tools", "winpath.sh"), "w", encoding="utf-8").write(
    'sil_winpath() { printf "Z:%s" "${1//\\//\\\\}"; }\n'
)
open(os.path.join(z_kit, "tools", "plutonium-config.py"), "w", encoding="utf-8").write(
    open(os.path.join(kit_dir, "tools", "plutonium-config.py"), encoding="utf-8").read()
)
z_pfx = os.path.join(tmp_dir, "m15-z-prefix")
z_plut = os.path.join(z_pfx, "drive_c", "users", "crossover", "AppData", "Local", "Plutonium")
os.makedirs(os.path.join(z_pfx, "dosdevices"), exist_ok=True)
os.makedirs(z_plut, exist_ok=True)
open(os.path.join(z_plut, "config.json"), "w", encoding="utf-8").write('{"token":"keep-z"}\n')
l_zbad, l_zerr = mod.link_plutonium_config(z_kit, z_plut, long_dest, plutonium_prefix=z_pfx)
assert l_zbad == "error", f"M15-A: missing dosdevices/z: MUST fail linking, got {l_zbad}: {l_zerr}"
os.symlink("/", os.path.join(z_pfx, "dosdevices", "z:"))
l_zok, l_zok_err = mod.link_plutonium_config(z_kit, z_plut, long_dest, plutonium_prefix=z_pfx)
assert l_zok == "linked", f"M15-A: valid dosdevices/z: should link cleanly, got {l_zok}: {l_zok_err}"

# ---------------------------------------------------------------------------
# MW3 telemetry: per-depot baselines & monotonic overall progress across Depot 1 -> Depot 2
# ---------------------------------------------------------------------------
d1_est = mod.DEPOTS[0][3]
d2_est = mod.DEPOTS[1][3]
tracker = mod.DepotTelemetryTracker(
    first_depot_id="42682",
    first_depot_est=d1_est,
    prior_done_bytes=0,
    overall_est_total=d1_est + d2_est,
    initial_disk_bytes=0,
    initial_net_bytes=0,
)
_, _, d_done, d_tot, ov_done, ov_tot, _ = tracker.sample(now=100.0, cur_net=4_000_000_000, cur_disk=4_000_000_000)
assert d_done == 4_000_000_000 and ov_done == 4_000_000_000
_, _, d_done, _, ov_done, _, _ = tracker.sample(now=110.0, cur_net=d1_est, cur_disk=d1_est)
assert d_done == d1_est and ov_done == d1_est

# Finish Depot 1 and switch to Depot 2 with cumulative process counters still at d1_est!
tracker.on_depot_completed("42682", downloaded_bytes=d1_est, cur_net=d1_est, cur_disk=d1_est)
tracker.on_switch_depot("42683", d2_est, cur_net=d1_est, cur_disk=d1_est)
_, _, d2_start, d2_tot, ov_at_switch, _, _ = tracker.sample(now=111.0, cur_net=d1_est, cur_disk=d1_est)
assert d2_start == 0, f"Telemetry: Depot 2 must start at 0 B (not inherit Depot 1 bytes), got {d2_start}"
assert d2_tot == d2_est
assert ov_at_switch == d1_est, f"Telemetry: overall bytes at Depot 2 start must be {d1_est}, got {ov_at_switch}"

# Depot 2 transfers 1 GB (cumulative = d1_est + 1 GB)
_, mbps2, d2_after, _, ov_after, ov_tot2, eta2 = tracker.sample(
    now=121.0, cur_net=d1_est + 1_000_000_000, cur_disk=d1_est + 1_000_000_000
)
assert d2_after == 1_000_000_000, f"Telemetry: Depot 2 bytes should be 1 GB, got {d2_after}"
assert ov_after == d1_est + 1_000_000_000, f"Telemetry: overall bytes should be Depot1+1GB, got {ov_after}"
assert mbps2 > 1.0 and eta2 > 0, f"Telemetry: expected positive speed/ETA on Depot 2, got mbps={mbps2}, eta={eta2}"

# Upstream DepotDownloader prepares manifests for ALL depots before transferring Depot 1:
# verify on_switch_depot without on_depot_completed NEVER prematurely completes Depot 1!
t_up = mod.DepotTelemetryTracker("42682", d1_est, 0, d1_est + d2_est, 0, 0)
t_up.on_switch_depot("42683", d2_est, cur_net=0, cur_disk=0)
t_up.on_switch_depot("42682", d1_est, cur_net=0, cur_disk=0)
t_up.on_depot_completed("42682", downloaded_bytes=d1_est, cur_net=d1_est, cur_disk=d1_est)
t_up.on_switch_depot("42683", d2_est, cur_net=d1_est, cur_disk=d1_est)
_, _, up_d2, _, up_ov, _, _ = t_up.sample(now=130.0, cur_net=d1_est + 500_000_000, cur_disk=d1_est + 500_000_000)
assert up_d2 == 500_000_000 and up_ov == d1_est + 500_000_000, \
    f"Telemetry: upstream manifest prep must not drop Depot 1 completion (d2={up_d2}, ov={up_ov})"

print("UNIT OK")
PY

# ---------------------------------------------------------------------------
# 2. Integration tests with isolated SIL_HOME (with spaces) and mock
#    DepotDownloader emitting realistic v3.4.0 upstream output (including
#    account-name QR success lines, PE32 binaries, ZIP IWDs, FastFiles, and
#    Steam binary manifests).
# ---------------------------------------------------------------------------
home="$tmp/Siliconium With Spaces"
prefix="$home/prefix-steam"
steamdir="$prefix/drive_c/Program Files (x86)/Steam"
plut_root="$home/prefix/drive_c/users/crossover/AppData/Local/Plutonium"
mock_dd="$tmp/mock-depotdownloader"

mkdir -p "$steamdir/config" "$steamdir/logs" "$plut_root" "$home/prefix/dosdevices" "$home/cache"
ln -s / "$home/prefix/dosdevices/z:"
touch "$steamdir/Steam.exe"
printf '{"token":"plut-test-token"}\n' > "$plut_root/config.json"

UPSTREAM_USER="RealUpstreamUser88"

cat > "$mock_dd" <<'PY'
#!/usr/bin/env python3
import hashlib, io, json, os, stat, struct, subprocess, sys, time, zipfile

args = sys.argv[1:]
home = os.environ.get("HOME", "")

def get_arg(flag):
    if flag in args:
        idx = args.index(flag)
        if idx + 1 < len(args):
            return args[idx + 1]
    return ""

def get_list(flag):
    out = []
    if flag in args:
        idx = args.index(flag) + 1
        while idx < len(args) and not args[idx].startswith("-"):
            out.append(args[idx])
            idx += 1
    return out

app_id = get_arg("-app")
depots = get_list("-depot")
manifests = get_list("-manifest")
out_dir = get_arg("-dir")
use_qr = "-qr" in args

# Record FULL raw argv to assert ZERO -username / account leaks in argv!
log_path = os.environ.get("SIL_MOCK_DD_LOG", "")
if log_path:
    with open(log_path, "a", encoding="utf-8") as f:
        f.write(json.dumps({
            "argv": args,
            "app": app_id,
            "depots": depots,
            "manifests": manifests,
            "qr": use_qr,
            "dir": out_dir,
            "home": home,
        }) + "\n")

# Verify ephemeral HOME permissions are strictly 0700
if home and os.path.isdir(home):
    mode = stat.S_IMODE(os.stat(home).st_mode)
    if mode != 0o700:
        print(f"ERROR: session HOME mode was {oct(mode)}, expected 0o700", flush=True)
        sys.exit(9)

# Simulate Steam3Session.Save() writing account.config into ephemeral HOME
iso_dir = os.path.join(home, "Library", "Application Support", "IsolatedStorage", "AssemFiles")
os.makedirs(iso_dir, exist_ok=True)
fd = os.open(os.path.join(iso_dir, "account.config"), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
os.write(fd, b"dummy-session-token")
os.close(fd)

mode_flag = os.environ.get("SIL_MOCK_DD_MODE", "normal")
fake_user = os.environ.get("SIL_MOCK_UPSTREAM_USER", "RealUpstreamUser88")

if mode_flag == "hang_auth":
    print("Use the Steam Mobile App to sign in with this QR code:", flush=True)
    print("https://s.team/q/1/9999999999", flush=True)
    time.sleep(30)
    sys.exit(0)

if mode_flag == "unrecognized_prompt":
    sys.stdout.write("Enter unexpected secret passphrase: ")
    sys.stdout.flush()
    time.sleep(30)
    sys.exit(0)

if mode_flag == "eof_hang":
    # M16: Close all PTY slave descriptors while remaining alive!
    pid_file = os.environ.get("SIL_MOCK_EOF_PID_FILE", "")
    if pid_file:
        open(pid_file, "w").write(f"{os.getpid()}\n")
    devnull = os.open("/dev/null", os.O_RDWR)
    os.dup2(devnull, 0)
    os.dup2(devnull, 1)
    os.dup2(devnull, 2)
    os.close(devnull)
    time.sleep(30)
    sys.exit(0)

# Emit REAL upstream DepotDownloader v3.4.0 QR login lines including account name!
if use_qr:
    print("Use the Steam Mobile App to sign in with this QR code:", flush=True)
    print("https://s.team/q/1/9999999999", flush=True)
    print(f"Success! Next time you can login with -username {fake_user} -remember-password instead of -qr.", flush=True)
    print(f"Logging '{fake_user}' into Steam3...", flush=True)
    print(f"Logged in as {fake_user}", flush=True)
    print(f"Got session token for {fake_user}", flush=True)
    print("Got 120 licenses for account!", flush=True)

if mode_flag == "stall_after_auth":
    print("Downloading depot 42682", flush=True)
    time.sleep(30)
    sys.exit(0)

if mode_flag == "reject_42750" and app_id == "42750":
    print(f"App {app_id} (MW3 Dedicated Server) is not available from this account.", flush=True)
    sys.exit(1)

def make_pe(machine=0x014C, opt_magic=0x010B, total_size=8192):
    buf = bytearray(total_size)
    buf[0:2] = b"MZ"
    e_lfanew = 0x80
    struct.pack_into("<I", buf, 0x3C, e_lfanew)
    buf[e_lfanew : e_lfanew + 4] = b"PE\x00\x00"
    struct.pack_into("<H", buf, e_lfanew + 4, machine)
    struct.pack_into("<H", buf, e_lfanew + 6, 1)       # NumberOfSections = 1
    struct.pack_into("<H", buf, e_lfanew + 20, 0xE0)   # SizeOfOptionalHeader = 224
    struct.pack_into("<H", buf, e_lfanew + 22, 0x2102)
    opt_off = e_lfanew + 24
    struct.pack_into("<H", buf, opt_off, opt_magic)
    struct.pack_into("<I", buf, opt_off + 32, 0x1000)
    struct.pack_into("<I", buf, opt_off + 36, 0x200)
    struct.pack_into("<I", buf, opt_off + 56, total_size)
    struct.pack_into("<I", buf, opt_off + 60, 0x400)
    struct.pack_into("<I", buf, opt_off + 92, 16)
    sec_off = opt_off + 0xE0
    rsz = total_size - 0x400
    buf[sec_off : sec_off + 8] = b".text\x00\x00\x00"
    struct.pack_into("<IIII", buf, sec_off + 8, rsz, 0x1000, rsz, 0x400)
    return bytes(buf)

def make_zip(member, payload=b"iw5-content" * 32):
    bio = io.BytesIO()
    with zipfile.ZipFile(bio, "w", compression=zipfile.ZIP_STORED) as zf:
        zf.writestr(member, payload)
    return bio.getvalue()

def _varint(n):
    out = bytearray()
    while n >= 0x80:
        out.append((n & 0x7F) | 0x80)
        n >>= 7
    out.append(n)
    return bytes(out)

def write_manifest(dd_meta, dep_id, man_id, entries):
    payload = bytearray()
    total = 0
    for item in entries:
        if len(item) == 4:
            rel, raw_bytes, flags = item[0], item[1], item[2]
        else:
            rel, raw_bytes = item
            flags = 0
        size = len(raw_bytes)
        sha_b = hashlib.sha1(raw_bytes).digest()
        total += size
        rb = rel.encode("utf-8")
        fm = (
            b"\x0a" + _varint(len(rb)) + rb
            + b"\x10" + _varint(size)
            + b"\x18" + _varint(flags)
            + b"\x2a" + _varint(len(sha_b)) + sha_b
        )
        payload += b"\x0a" + _varint(len(fm)) + fm
    meta = b"\x08" + _varint(int(dep_id)) + b"\x10" + _varint(int(man_id)) + b"\x28" + _varint(total) + b"\x30" + _varint(total)
    raw = (
        struct.pack("<II", 0x71F617D0, len(payload))
        + bytes(payload)
        + struct.pack("<II", 0x1F4812BE, len(meta))
        + meta
        + struct.pack("<II", 0x1B81B817, 0)
        + struct.pack("<I", 0x32C415AB)
    )
    mp = os.path.join(dd_meta, f"{dep_id}_{man_id}.manifest")
    open(mp, "wb").write(raw)
    open(mp + ".sha", "wb").write(hashlib.sha1(raw).digest())

dd_meta = os.path.join(out_dir, ".DepotDownloader")
os.makedirs(os.path.join(dd_meta, "staging", "main"), exist_ok=True)
os.makedirs(os.path.join(dd_meta, "staging", "zone", "english"), exist_ok=True)

# Mirror official DepotDownloader v3.4.0 order: prepare all depot manifests first, then download each depot.
for dep_id in depots:
    print(f"Processing depot {dep_id}", flush=True)

for dep_id, man_id in zip(depots, manifests):
    print(f"Downloading depot {dep_id}", flush=True)

    if mode_flag in ("hang_depot2", "hang_depot2_sighup") and dep_id == "42683":
        # Spawn a grandchild process in our process group to verify killpg cleanup (H7)
        grand = subprocess.Popen(["/bin/sleep", "60"])
        gpid_file = os.environ.get("SIL_MOCK_GRANDCHILD_PID_FILE", "")
        if gpid_file:
            open(gpid_file, "w").write(f"{grand.pid}\n")
        # Create an orphan 0-block sparse file inside stage_dir
        sparse_p = os.path.join(out_dir, "main", "orphan_sparse.iwd")
        os.makedirs(os.path.dirname(sparse_p), exist_ok=True)
        with open(sparse_p, "wb") as f:
            f.truncate(1024 * 1024)
        marker = os.environ.get("SIL_MOCK_DD_READY_FILE", "")
        if marker:
            open(marker, "w").write("ready\n")
        time.sleep(30)
        sys.exit(0)

    if dep_id == "42682":
        assert man_id == "2661317971072643596", f"unexpected 42682 manifest {man_id}"
        os.makedirs(os.path.join(out_dir, "main"), exist_ok=True)
        os.makedirs(os.path.join(out_dir, "miles"), exist_ok=True)
        if mode_flag == "corrupt_pe":
            mss = b"MZ" + b"X" * 16  # truncated bad PE to trigger M13/M14 failure
        else:
            mss = make_pe(0x014C, 0x010B, 8192)
        bink = make_pe(0x014C, 0x010B, 8192)
        iw00 = make_zip("iw00.dat")
        iw24_empty = b"PK\x05\x06" + b"\x00" * 18
        asi = make_pe(0x014C, 0x010B, 4096)
        open(os.path.join(out_dir, "mss32.dll"), "wb").write(mss)
        open(os.path.join(out_dir, "binkw32.dll"), "wb").write(bink)
        open(os.path.join(out_dir, "main", "iw_00.iwd"), "wb").write(iw00)
        open(os.path.join(out_dir, "main", "iw_24.iwd"), "wb").write(iw24_empty)
        open(os.path.join(out_dir, "miles", "mssmp3.asi"), "wb").write(asi)
        write_manifest(dd_meta, dep_id, man_id, [
            ("mss32.dll", mss),
            ("binkw32.dll", bink),
            ("main\\iw_00.iwd", iw00),
            ("main\\iw_24.iwd", iw24_empty),
            ("miles\\mssmp3.asi", asi, 0x20, None),
        ])
        print(f"50.00% {os.path.join(out_dir, 'main', 'iw_00.iwd')}", flush=True)
        print(f"100.00% {os.path.join(out_dir, 'mss32.dll')}", flush=True)
        print(f"Depot {dep_id} - Downloaded 8192 bytes (8192 bytes uncompressed)", flush=True)
    elif dep_id == "42683":
        assert man_id == "1595601894688570808", f"unexpected 42683 manifest {man_id}"
        os.makedirs(os.path.join(out_dir, "main"), exist_ok=True)
        os.makedirs(os.path.join(out_dir, "zone", "english"), exist_ok=True)
        loc_txt = b"english\n"
        loc_iwd = make_zip("en00.dat")
        ff = b"IWffu100" + b"Z" * 4096
        open(os.path.join(out_dir, "localization.txt"), "wb").write(loc_txt)
        open(os.path.join(out_dir, "main", "localized_english_iw00.iwd"), "wb").write(loc_iwd)
        open(os.path.join(out_dir, "zone", "english", "so_survival_mp_dome.ff"), "wb").write(ff)
        write_manifest(dd_meta, dep_id, man_id, [
            ("localization.txt", loc_txt),
            ("main\\localized_english_iw00.iwd", loc_iwd),
            ("zone\\english\\so_survival_mp_dome.ff", ff),
        ])
        print(f"50.00% {os.path.join(out_dir, 'zone', 'english', 'so_survival_mp_dome.ff')}", flush=True)
        print(f"100.00% {os.path.join(out_dir, 'localization.txt')}", flush=True)
        print(f"Depot {dep_id} - Downloaded 8192 bytes (8192 bytes uncompressed)", flush=True)
    else:
        print(f"ERROR: unexpected depot {dep_id}", flush=True)
        sys.exit(7)

print(f"Total downloaded: 16384 bytes (16384 bytes uncompressed) from {len(depots)} depots", flush=True)
sys.exit(0)
PY

chmod 700 "$mock_dd"

run_mw3() {
  SIL_HOME="$home" \
    SIL_TEST_MODE=1 \
    SIL_DEPOTDOWNLOADER_TEST_BIN="$mock_dd" \
    SIL_MW3_MIN_FREE_BYTES=1024 \
    SIL_MOCK_UPSTREAM_USER="$UPSTREAM_USER" \
    /bin/bash "$kit/mw3-depot.sh" "$@"
}

# 2a. status before download
st=$(run_mw3 status)
printf '%s\n' "$st" | grep -Fq "depot_downloader=installed"
printf '%s\n' "$st" | grep -Fq "completed_depots=0"

# 2b. H7 early startup sweep BEFORE destination validation + H2 forbidden destinations
mkdir -p "$home/cache/mw3-dl-sessions/sess-999999-early" "$home/cache/mw3-session-early"
printf 'stale-early' > "$home/cache/mw3-dl-sessions/sess-999999-early/account.config"
printf 'legacy-early' > "$home/cache/mw3-session-early/account.config"

for bad_dest in \
  "$steamdir/steamapps/common/Call of Duty Modern Warfare 3" \
  "$tmp/AltSteam/SteamApps/Common/MW3" \
  "/System/Library/MW3" \
  "/Applications/MW3"; do
  if out=$(run_mw3 download "$bad_dest" 2>&1); then
    echo "ERROR: expected rejection for forbidden destination $bad_dest" >&2
    exit 1
  fi
done
# Abandoned sessions MUST already be wiped even though destination validation failed!
[ ! -e "$home/cache/mw3-dl-sessions/sess-999999-early" ]
[ ! -e "$home/cache/mw3-session-early" ]

# 2c. Low free disk space preflight fails with user-friendly ERROR
target_low="$tmp/mw3-low-space"
if out=$(SIL_HOME="$home" SIL_TEST_MODE=1 SIL_DEPOTDOWNLOADER_TEST_BIN="$mock_dd" \
    SIL_MW3_MIN_FREE_BYTES=99999999999999999 /bin/bash "$kit/mw3-depot.sh" download "$target_low" --qr 2>&1); then
  echo "ERROR: expected disk space error" >&2
  exit 1
fi
printf '%s\n' "$out" | grep -Fq "Not enough free disk space"

# 2d. Full end-to-end download + H2 pre-existing file/manifest preservation + H5 zero username in argv/logs + H7 abandoned-session sweep
target_ok="$tmp/MW3 Unified With Spaces"
mkdir -p "$target_ok/.DepotDownloader"
printf 'keep-my-mod\n' > "$target_ok/custom_user_file.txt"
printf 'unrelated-manifest\n' > "$target_ok/.DepotDownloader/99999_111111.manifest"
/usr/bin/python3 -c 'import sys; f=open(sys.argv[1],"wb"); f.truncate(1024*1024); f.close()' "$target_ok/user_preexisting_sparse.bin"

# Plant abandoned stale session dirs (both new mw3-dl-sessions/sess-* and legacy mw3-session-*) for H7 sweep!
mkdir -p "$home/cache/mw3-dl-sessions/sess-999999-abandoned" "$home/cache/mw3-session-legacy99"
printf 'stale-token' > "$home/cache/mw3-dl-sessions/sess-999999-abandoned/account.config"
printf 'legacy-token' > "$home/cache/mw3-session-legacy99/account.config"

dd_log="$tmp/dd-normal.log"
rm -f "$dd_log"
out=$(SIL_MOCK_DD_LOG="$dd_log" run_mw3 download "$target_ok" 2>&1)

printf '%s\n' "$out" | grep -Fq "MW3_EVENT|QR_URL|https://s.team/q/1/9999999999"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|AUTH_OK"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|PROGRESS|1|2|42682|Base Game Content|"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|PROGRESS|2|2|42683|English Language Files|"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|STAGE|verifying|"
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|STAGE|done|Downloaded and linked Modern Warfare 3 game files."
printf '%s\n' "$out" | grep -Fq "MW3_EVENT|COMPLETE|linked"
if printf '%s\n' "$out" | grep -Fqi "ready to play"; then
  echo "ERROR: M15 VIOLATION - Python must not claim 'ready to play' without launcher readiness!" >&2
  exit 1
fi

# H5: Verify ZERO username/account leaks in stdout/stderr, ZERO raw MW3_LOG passthrough, and ZERO -username in child argv!
if printf '%s\n' "$out" | grep -Fqi "$UPSTREAM_USER"; then
  echo "ERROR: H5 VIOLATION - upstream Steam username leaked in output!" >&2
  exit 1
fi
if printf '%s\n' "$out" | grep -Fq "MW3_LOG|"; then
  echo "ERROR: H5 VIOLATION - raw MW3_LOG line was emitted!" >&2
  exit 1
fi
/usr/bin/python3 - "$dd_log" "$UPSTREAM_USER" <<'PY'
import json, sys
records = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()]
assert len(records) == 1, f"Expected single multi-depot QR invocation, got {len(records)}"
rec = records[0]
assert rec["app"] == "42750"
assert rec["depots"] == ["42682", "42683"]
assert rec["manifests"] == ["2661317971072643596", "1595601894688570808"]
assert rec["qr"] is True
argv_low = [a.lower() for a in rec["argv"]]
assert "-username" not in argv_low and "-user" not in argv_low, f"H5 VIOLATION: username flag in argv: {rec['argv']}"
assert sys.argv[2].lower() not in " ".join(argv_low), "H5 VIOLATION: username in argv"
assert rec["dir"].endswith("/.siliconium-mw3-stage"), f"H2 VIOLATION: expected staging dir, got {rec['dir']}"
PY

# H2: Verify unified folder has all verified depot files, stage folder removed, AND all pre-existing user files + unrelated .DepotDownloader preserved!
[ -f "$target_ok/mss32.dll" ]
[ -f "$target_ok/binkw32.dll" ]
[ -f "$target_ok/localization.txt" ]
[ -f "$target_ok/main/iw_00.iwd" ]
[ -f "$target_ok/main/localized_english_iw00.iwd" ]
[ -f "$target_ok/zone/english/so_survival_mp_dome.ff" ]
[ ! -e "$target_ok/.siliconium-mw3-stage" ]
[ -f "$target_ok/custom_user_file.txt" ]
[ -f "$target_ok/user_preexisting_sparse.bin" ]
[ -f "$target_ok/.DepotDownloader/99999_111111.manifest" ]

# M15: Verify canonical IW5_DIR persisted in settings.conf and linked in Plutonium config.json
target_ok_real=$(cd -P -- "$target_ok" && pwd -P)
grep -Fq "IW5_DIR=$target_ok_real" "$home/settings.conf"
grep -Fq '"iw5Path":' "$plut_root/config.json"

# H7: Verify ephemeral session dir AND abandoned stale sessions were wiped!
[ ! -e "$home/cache/mw3-dl-sessions/sess-999999-abandoned" ]
[ ! -e "$home/cache/mw3-session-legacy99" ]
if compgen -G "$home/cache/mw3-dl-sessions/sess-*" >/dev/null; then
  echo "ERROR: ephemeral mw3-dl-sessions dir was not wiped on normal exit" >&2
  exit 1
fi

# 2e. App 42750 -> 42690 fallback (still zero username in argv!)
target_fb="$tmp/MW3 Fallback"
dd_log_fb="$tmp/dd-fb.log"
rm -f "$dd_log_fb"
out_fb=$(SIL_MOCK_DD_MODE="reject_42750" SIL_MOCK_DD_LOG="$dd_log_fb" run_mw3 download "$target_fb" 2>&1)
printf '%s\n' "$out_fb" | grep -Fq "MW3_EVENT|COMPLETE|linked"
grep -Fq '"app": "42750"' "$dd_log_fb"
grep -Fq '"app": "42690"' "$dd_log_fb"

# 2f. H7 + H2 + M13: SIGTERM AND SIGHUP process-group supervision, grandchild cleanup,
#     stage-only sparse cleanup (preserving pre-existing user sparse file!), and safe resume!
for sig_case in TERM HUP; do
  target_sig="$tmp/MW3 Signal $sig_case"
  mkdir -p "$target_sig/.DepotDownloader"
  printf 'keep-me\n' > "$target_sig/keep_existing.txt"
  printf 'keep-manifest\n' > "$target_sig/.DepotDownloader/77777_88888.manifest"
  /usr/bin/python3 -c 'import sys; f=open(sys.argv[1],"wb"); f.truncate(1024*1024); f.close()' "$target_sig/keep_user_sparse.bin"

  dd_log_sig="$tmp/dd-sig-$sig_case.log"
  ready_marker="$tmp/depot2-ready-$sig_case"
  gpid_file="$tmp/grandchild-$sig_case.pid"
  rm -f "$dd_log_sig" "$ready_marker" "$gpid_file"

  SIL_HOME="$home" \
    SIL_TEST_MODE=1 \
    SIL_DEPOTDOWNLOADER_TEST_BIN="$mock_dd" \
    SIL_MW3_MIN_FREE_BYTES=1024 \
    SIL_MOCK_DD_MODE="hang_depot2" \
    SIL_MOCK_DD_LOG="$dd_log_sig" \
    SIL_MOCK_DD_READY_FILE="$ready_marker" \
    SIL_MOCK_GRANDCHILD_PID_FILE="$gpid_file" \
    /bin/bash "$kit/mw3-depot.sh" download "$target_sig" > "$tmp/cancel-$sig_case.out" 2>&1 &
  dl_pid=$!

  for _ in $(seq 1 100); do
    [ -f "$ready_marker" ] && [ -s "$gpid_file" ] && \
      grep -Fq '"42682": "2661317971072643596"' "$target_sig/.siliconium-mw3-stage/.siliconium-iw5-depots.json" 2>/dev/null && break
    /bin/sleep 0.05
  done
  [ -f "$ready_marker" ]
  gpid=$(cat "$gpid_file")
  kill -0 "$gpid"

  kill "-$sig_case" "$dl_pid"
  rc=0
  wait "$dl_pid" || rc=$?
  expected_rc=143
  [ "$sig_case" = "HUP" ] && expected_rc=129
  [ "$rc" -eq "$expected_rc" ]

  # Grandchild process MUST be dead (process-group killpg supervision!)
  if kill -0 "$gpid" 2>/dev/null; then
    kill -9 "$gpid" 2>/dev/null || true
    echo "ERROR: H7 VIOLATION - grandchild PID $gpid survived SIG$sig_case!" >&2
    exit 1
  fi

  # Ephemeral session dir MUST be wiped
  if compgen -G "$home/cache/mw3-dl-sessions/sess-*" >/dev/null; then
    echo "ERROR: H7 VIOLATION - ephemeral session dir survived SIG$sig_case" >&2
    exit 1
  fi

  # Stage orphan sparse file removed, while pre-existing user files + user sparse + unrelated manifest in <dest> are 100% preserved!
  [ ! -e "$target_sig/.siliconium-mw3-stage/main/orphan_sparse.iwd" ]
  [ -f "$target_sig/.siliconium-mw3-stage/.DepotDownloader/42682_2661317971072643596.manifest" ]
  [ -f "$target_sig/.siliconium-mw3-stage/.siliconium-iw5-depots.json" ]
  [ -f "$target_sig/keep_existing.txt" ]
  [ -f "$target_sig/keep_user_sparse.bin" ]
  [ -f "$target_sig/.DepotDownloader/77777_88888.manifest" ]

  # Resume run skips already-verified staged Depot 1 and ONLY queues Depot 2!
  rm -f "$dd_log_sig"
  out_res=$(SIL_MOCK_DD_LOG="$dd_log_sig" run_mw3 download "$target_sig" 2>&1)
  printf '%s\n' "$out_res" | grep -Fq "MW3_EVENT|COMPLETE|linked"
  /usr/bin/python3 - "$dd_log_sig" <<'PY'
import json, sys
recs = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
assert len(recs) == 1 and recs[0]["depots"] == ["42683"], f"Resume should only queue Depot 2, got {recs}"
PY
  [ ! -e "$target_sig/.siliconium-mw3-stage" ]
  [ -f "$target_sig/keep_existing.txt" ]
  [ -f "$target_sig/keep_user_sparse.bin" ]
  [ -f "$target_sig/.DepotDownloader/77777_88888.manifest" ]
done

# 2g. M13: Failed final verification invalidates completed markers so retry repairs instead of empty queue!
target_rep="$tmp/MW3 Repair"
dd_log_rep="$tmp/dd-rep.log"
rm -f "$dd_log_rep"
if out_bad=$(SIL_MOCK_DD_MODE="corrupt_pe" SIL_MOCK_DD_LOG="$dd_log_rep" run_mw3 download "$target_rep" 2>&1); then
  echo "ERROR: expected verification failure on corrupt PE32 binary" >&2
  exit 1
fi
printf '%s\n' "$out_bad" | grep -Fq "failed verification"
# Target dir itself was NOT polluted with corrupt files!
[ ! -e "$target_rep/mss32.dll" ]
# Retry in normal mode MUST re-queue depots (NOT empty queue!) and succeed!
rm -f "$dd_log_rep"
out_rep=$(SIL_MOCK_DD_LOG="$dd_log_rep" run_mw3 download "$target_rep" 2>&1)
printf '%s\n' "$out_rep" | grep -Fq "MW3_EVENT|COMPLETE|linked"
/usr/bin/python3 - "$dd_log_rep" <<'PY'
import json, sys
recs = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
assert len(recs) == 1 and recs[0]["depots"] == ["42682", "42683"], f"Repair retry must re-queue both depots, got {recs}"
PY

# 2h. M15: Strict settings.conf read failure + malformed Plutonium config.json + missing Plutonium config.json!
target_m15="$tmp/MW3 M15"
# (i) Unreadable settings.conf MUST abort and leave original content untouched!
printf 'EXISTING_SETTING=preserve_me\n' > "$home/settings.conf"
chmod 000 "$home/settings.conf"
if out_s=$(run_mw3 download "$target_m15" 2>&1); then
  chmod 600 "$home/settings.conf"
  echo "ERROR: expected failure when settings.conf is unreadable" >&2
  exit 1
fi
chmod 600 "$home/settings.conf"
printf '%s\n' "$out_s" | grep -Fq "ERROR: Modern Warfare 3 files were downloaded and verified, but Siliconium could not save the folder path"
grep -Fq "EXISTING_SETTING=preserve_me" "$home/settings.conf"

# (ii) Malformed Plutonium config.json MUST fail non-zero and preserve malformed JSON untouched!
printf '{malformed-json' > "$plut_root/config.json"
if out_p=$(run_mw3 download "$target_m15" --revalidate 2>&1); then
  echo "ERROR: expected failure when Plutonium config.json is malformed" >&2
  exit 1
fi
printf '%s\n' "$out_p" | grep -Fq "Plutonium config.json could not be updated"
if printf '%s\n' "$out_p" | grep -Fq "MW3_EVENT|COMPLETE"; then
  echo "ERROR: must not emit COMPLETE when Plutonium linking fails" >&2
  exit 1
fi
[ "$(cat "$plut_root/config.json")" = "{malformed-json" ]

# (iii) Absent Plutonium config.json (not set up yet) succeeds honestly with COMPLETE|downloaded
rm -f "$plut_root/config.json"
out_nosetup=$(run_mw3 download "$target_m15" --revalidate 2>&1)
printf '%s\n' "$out_nosetup" | grep -Fq "MW3_EVENT|COMPLETE|downloaded"
printf '{"token":"plut-test-token"}\n' > "$plut_root/config.json"

# 2i. M16: Bounded QR auth timeout, inactivity stall timeout, and unrecognized interactive prompt!
target_to="$tmp/MW3 Timeout"
if out_auth_to=$(SIL_MOCK_DD_MODE="hang_auth" SIL_MW3_AUTH_TIMEOUT_SEC=1 run_mw3 download "$target_to" 2>&1); then
  echo "ERROR: expected QR auth timeout failure" >&2
  exit 1
fi
printf '%s\n' "$out_auth_to" | grep -Fq "Timed out waiting for Steam QR sign-in"
if compgen -G "$home/cache/mw3-dl-sessions/sess-*" >/dev/null; then
  echo "ERROR: session dir leaked after QR auth timeout" >&2
  exit 1
fi

if out_stall=$(SIL_MOCK_DD_MODE="stall_after_auth" SIL_MW3_INACTIVITY_TIMEOUT_SEC=1 run_mw3 download "$target_to" 2>&1); then
  echo "ERROR: expected inactivity stall timeout failure" >&2
  exit 1
fi
printf '%s\n' "$out_stall" | grep -Fq "Download stalled"
if compgen -G "$home/cache/mw3-dl-sessions/sess-*" >/dev/null; then
  echo "ERROR: session dir leaked after stall timeout" >&2
  exit 1
fi

if out_prompt=$(SIL_MOCK_DD_MODE="unrecognized_prompt" SIL_MW3_PROMPT_TIMEOUT_SEC=0.5 run_mw3 download "$target_to" 2>&1); then
  echo "ERROR: expected failure on unrecognized interactive prompt" >&2
  exit 1
fi
printf '%s\n' "$out_prompt" | grep -Fq "unexpected interactive prompt"
if compgen -G "$home/cache/mw3-dl-sessions/sess-*" >/dev/null; then
  echo "ERROR: session dir leaked after unrecognized prompt abort" >&2
  exit 1
fi

# M16: Mocked PTY-EOF hang (child closes PTY slave while remaining alive) MUST NOT hang unbounded!
eof_pid_file="$tmp/eof-hang.pid"
rm -f "$eof_pid_file"
if out_eof=$(SIL_MOCK_DD_MODE="eof_hang" SIL_MOCK_EOF_PID_FILE="$eof_pid_file" SIL_MW3_EOF_WAIT_SEC=1 run_mw3 download "$target_to" 2>&1); then
  echo "ERROR: M16 VIOLATION - expected timeout failure on PTY-EOF hang" >&2
  exit 1
fi
printf '%s\n' "$out_eof" | grep -Fq "closed its terminal output"
[ -s "$eof_pid_file" ]
eof_pid=$(cat "$eof_pid_file")
if kill -0 "$eof_pid" 2>/dev/null; then
  kill -9 "$eof_pid" 2>/dev/null || true
  echo "ERROR: M16 VIOLATION - child PID $eof_pid survived bounded PTY-EOF wait!" >&2
  exit 1
fi
if compgen -G "$home/cache/mw3-dl-sessions/sess-*" >/dev/null; then
  echo "ERROR: session dir leaked after PTY-EOF timeout" >&2
  exit 1
fi

# H7: Prep-phase supervision (mw3-depot.sh SIGTERM during DepotDownloader curl MUST kill & reap curl + progress watcher!)
(
  prep_home="$tmp/prep-cancel-home"
  prep_dest="$tmp/prep-cancel-dest"
  prep_bin="$tmp/prep-fakebin"
  curl_pid_file="$tmp/prep-curl.pid"
  mkdir -p "$prep_home/cache" "$prep_bin"
  cat > "$prep_bin/curl" <<MOCKHANGCURL
#!/bin/bash
printf '%s\n' "\$\$" > "$curl_pid_file"
out=""
while [ "\$#" -gt 0 ]; do
  if [ "\$1" = "-o" ]; then out=\$2; shift 2; continue; fi
  shift
done
: > "\$out"
sleep 30
MOCKHANGCURL
  chmod 700 "$prep_bin/curl"

  PATH="$prep_bin:$PATH" SIL_HOME="$prep_home" SIL_DD_ARCH=arm64 \
    /bin/bash "$kit/mw3-depot.sh" download "$prep_dest" > "$tmp/prep-cancel.out" 2>&1 &
  sh_pid=$!
  for _ in $(seq 1 100); do
    [ -s "$curl_pid_file" ] && break
    /bin/sleep 0.05
  done
  [ -s "$curl_pid_file" ]
  cpid=$(cat "$curl_pid_file")
  kill -0 "$cpid"
  kill -TERM "$sh_pid"
  rc=0
  wait "$sh_pid" || rc=$?
  [ "$rc" -eq 143 ]
  if kill -0 "$cpid" 2>/dev/null; then
    kill -9 "$cpid" 2>/dev/null || true
    echo "ERROR: H7 VIOLATION - background curl PID $cpid survived mw3-depot.sh SIGTERM!" >&2
    exit 1
  fi
  if compgen -G "$prep_home/cache/depotdownloader/DepotDownloader.zip.part.*" >/dev/null; then
    echo "ERROR: H7 VIOLATION - partial DepotDownloader zip survived prep cancellation!" >&2
    exit 1
  fi
)

# 2j. H6: depotdownloader.sh pinned binary SHA-256 verification on EVERY reuse + HTTPS redirect enforcement!
(
  dd_test_home="$tmp/dd-helper-test"
  mkdir -p "$dd_test_home/cache" "$dd_test_home/fakebin"
  curl_args_log="$dd_test_home/curl-args.log"
  cat > "$dd_test_home/fakebin/curl" <<MOCKCURL
#!/bin/bash
printf '%s\n' "\$*" > "$curl_args_log"
out=""
while [ "\$#" -gt 0 ]; do
  if [ "\$1" = "-o" ]; then out=\$2; shift 2; continue; fi
  shift
done
printf 'corrupted-zip-bytes' > "\$out"
MOCKCURL
  chmod 700 "$dd_test_home/fakebin/curl"
  home="$dd_test_home"
  step() { printf '==> %s\n' "$*"; }
  die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
  unset SIL_TEST_MODE SIL_DEPOTDOWNLOADER_TEST_BIN || true
  . "$kit/tools/depotdownloader.sh"

  # H6 test override isolation: SIL_DEPOTDOWNLOADER_TEST_BIN WITHOUT SIL_TEST_MODE=1 MUST be ignored!
  fake_override="$dd_test_home/untrusted-override-bin"
  printf '#!/bin/bash\nexit 0\n' > "$fake_override"
  chmod 755 "$fake_override"
  got_path=$(SIL_DEPOTDOWNLOADER_TEST_BIN="$fake_override" sil_dd_bin_path)
  if [ "$got_path" = "$fake_override" ]; then
    echo "ERROR: H6 VIOLATION - SIL_DEPOTDOWNLOADER_TEST_BIN accepted without SIL_TEST_MODE=1!" >&2
    exit 1
  fi
  if SIL_DEPOTDOWNLOADER_TEST_BIN="$fake_override" sil_dd_is_installed; then
    echo "ERROR: H6 VIOLATION - sil_dd_is_installed accepted test override without SIL_TEST_MODE=1!" >&2
    exit 1
  fi
  if bad_override_out=$(PATH="$dd_test_home/fakebin:$PATH" SIL_DD_ARCH=arm64 SIL_DEPOTDOWNLOADER_TEST_BIN="$fake_override" sil_ensure_depotdownloader 2>&1); then
    echo "ERROR: H6 VIOLATION - sil_ensure_depotdownloader accepted test override without SIL_TEST_MODE=1!" >&2
    exit 1
  fi
  # Even WITH SIL_TEST_MODE=1, test override MUST be refused against the default production Siliconium home (with or without trailing slash)!
  if home="$HOME/Library/Application Support/Siliconium" SIL_TEST_MODE=1 SIL_DEPOTDOWNLOADER_TEST_BIN="$fake_override" _sil_dd_test_override_allowed; then
    echo "ERROR: H6 VIOLATION - test override allowed for production Siliconium home!" >&2
    exit 1
  fi
  if home="$HOME/Library/Application Support/Siliconium/" SIL_TEST_MODE=1 SIL_DEPOTDOWNLOADER_TEST_BIN="$fake_override" _sil_dd_test_override_allowed; then
    echo "ERROR: H6-B VIOLATION - test override allowed for production Siliconium home with trailing slash!" >&2
    exit 1
  fi
  # Explicitly enabled SIL_TEST_MODE=1 with isolated home IS accepted for tests:
  SIL_TEST_MODE=1 SIL_DEPOTDOWNLOADER_TEST_BIN="$fake_override" sil_dd_is_installed

  # Exact pinned ZIP + extracted binary SHA-256 digests for v3.4.0 (arm64 + x86_64)
  [ "$SIL_DD_ARM64_SHA256" = "60e80c7c496f3f9a079cd3c62036b35d088c27bc0149baf38f009eb57a52f6a5" ]
  [ "$SIL_DD_ARM64_BIN_SHA256" = "e5588dff802b7395b22b308ee796dd57bacbbbb2decddb12fd94101cb4f40fa5" ]
  [ "$SIL_DD_X64_SHA256" = "3214b689564d73e9342a8a4aef693de6ad3d293801b0f300a4466f60ec75befb" ]
  [ "$SIL_DD_X64_BIN_SHA256" = "8433ea659f93fffb3c0da3400c2fd71393238db35d7780cf5a449fe8b8b10dba" ]

  # (i) Corrupted ZIP download is rejected AND curl enforces --proto =https --proto-redir =https
  if bad_out=$(PATH="$dd_test_home/fakebin:$PATH" SIL_DD_ARCH=arm64 sil_ensure_depotdownloader 2>&1); then
    echo "ERROR: expected SHA-256 rejection for corrupted DepotDownloader zip" >&2
    exit 1
  fi
  printf '%s\n' "$bad_out" | grep -Fq "failed SHA-256 verification"
  grep -Fq -- "--proto =https --proto-redir =https" "$curl_args_log"
  [ ! -e "$dd_test_home/cache/depotdownloader/DepotDownloader" ]

  # (ii) Tampered cached DepotDownloader in $home/cache/depotdownloader MUST be REJECTED (NOT reused!)
  mkdir -p "$dd_test_home/cache/depotdownloader"
  printf '#!/bin/bash\necho TAMPERED\n' > "$dd_test_home/cache/depotdownloader/DepotDownloader"
  chmod 755 "$dd_test_home/cache/depotdownloader/DepotDownloader"
  if sil_dd_is_installed; then
    echo "ERROR: H6 VIOLATION - sil_dd_is_installed accepted tampered cache binary!" >&2
    exit 1
  fi
  if bad_cache_out=$(PATH="$dd_test_home/fakebin:$PATH" SIL_DD_ARCH=arm64 sil_ensure_depotdownloader 2>&1); then
    echo "ERROR: H6 VIOLATION - sil_ensure_depotdownloader accepted tampered cache binary!" >&2
    exit 1
  fi
  printf '%s\n' "$bad_cache_out" | grep -Fq "failed SHA-256 verification"
  [ ! -e "$dd_test_home/cache/depotdownloader/DepotDownloader" ]

  # (iii) Tampered/fake BO7 cached DepotDownloader MUST be REJECTED (NOT copied or reused!)
  mkdir -p "$dd_test_home/cache/bo7-depotdownloader"
  printf '#!/bin/bash\nexit 0\n' > "$dd_test_home/cache/bo7-depotdownloader/DepotDownloader"
  chmod 755 "$dd_test_home/cache/bo7-depotdownloader/DepotDownloader"
  if SIL_DD_ARCH=arm64 sil_dd_is_installed; then
    echo "ERROR: H6 VIOLATION - sil_dd_is_installed accepted tampered BO7 cache binary!" >&2
    exit 1
  fi
  if bad_bo7_out=$(PATH="$dd_test_home/fakebin:$PATH" SIL_DD_ARCH=arm64 sil_ensure_depotdownloader 2>&1); then
    echo "ERROR: H6 VIOLATION - sil_ensure_depotdownloader reused tampered BO7 cache binary!" >&2
    exit 1
  fi
  [ ! -e "$dd_test_home/cache/depotdownloader/DepotDownloader" ]

  # (iv) Genuine matching-hash BO7 binary IS verified and copied cleanly
  real_stub="$dd_test_home/cache/bo7-depotdownloader/DepotDownloader"
  stub_sha=$(/usr/bin/shasum -a 256 "$real_stub" | awk '{print $1}')
  SIL_DD_ARM64_BIN_SHA256="$stub_sha" SIL_DD_ARCH=arm64 sil_ensure_depotdownloader
  [ -x "$dd_test_home/cache/depotdownloader/DepotDownloader" ]
  [ "$SIL_DD_BIN" = "$dd_test_home/cache/depotdownloader/DepotDownloader" ]
)

# 3. SwiftUI & AppState wiring (M12, M13, M14, H5) + zero em-dash check on ALL 12 owned files.
grep -Fq 'struct MW3DownloadSheet: View' "$root/app/Sources/Siliconium/MW3DownloadSheet.swift"
grep -Fq 'CIFilter.qrCodeGenerator()' "$root/app/Sources/Siliconium/MW3DownloadSheet.swift"
grep -Fq 'Download / Repair Game Files' "$root/app/Sources/Siliconium/PlutoniumLauncherView.swift"
grep -Fq 'MW3 Dedicated Server from Steam (~15 GB)' "$root/app/Sources/Siliconium/PlutoniumLauncherView.swift"
grep -Fq 'private var mw3DownloadOpID: UInt64 = 0' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq '@Published private(set) var mw3DownloadCancelling = false' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'self.mw3DownloadOpID == opID' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'isValidPE32(' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'func startMW3Download(' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'func cancelMW3Download()' "$root/app/Sources/Siliconium/Model.swift"
grep -Fq 'inspectStageSpace(' "$root/app/Sources/Siliconium/MW3DownloadSheet.swift"
grep -Fq 'incrementalRequiredBytes(' "$root/app/Sources/Siliconium/MW3DownloadSheet.swift"

em_dash=$(printf '\xe2\x80\x94')
for f in \
  "$kit/tools/steam-session.sh" \
  "$kit/tools/depotdownloader.sh" \
  "$kit/tools/dl-progress.sh" \
  "$kit/mw3-depot.sh" \
  "$kit/tools/mw3-depot.py" \
  "$root/app/Sources/Siliconium/MW3DownloadSheet.swift" \
  "$root/app/Sources/Siliconium/PlutoniumLauncherView.swift" \
  "$root/tests/steam-console.sh" \
  "$root/tests/steam-logout.sh" \
  "$root/tests/mw3-depot.sh"; do
  if grep -Fq "$em_dash" "$f"; then
    echo "ERROR: em dash found in $f" >&2
    exit 1
  fi
done

echo "PASS mw3 depot H2 staging/containment, H5 zero-argv/log privacy, H6 pinned-binary SHA-256 reuse, H7 killpg+SIGHUP+sweep, M12-M16, and SwiftUI wiring"

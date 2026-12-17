# Siliconium: Modern Warfare 2 Campaign Remastered through H2-Mod
# (h2-mod.exe, github.com/alicealys/h2-mod), sourced by launch.sh.
#
# H2-Mod disables Battle.net authentication and enables offline singleplayer
# via `h2-mod.exe -singleplayer` (skipping the MSHTML launcher UI). Older
# builds (before commit c0bb8af, 2026-10-28) crashed on Wine because
# arxan::store_debug_functions() dereferenced NULL when Wine's ntdll did not
# export DbgPrintReturnControlC. Siliconium fetches the fixed main build from
# H2-Mod's official distribution (h2-mod.alicent.cat) and stages it in a
# zero-space symlink run directory ($home/mods/h2mod/run) pointing into the
# player's MW2 Remastered folder (with players2/ symlinked directly back to
# the game folder so campaign saves and settings stay with the game). That
# keeps the player's own folder untouched and avoids running an outdated
# h2-mod.exe that may already sit beside MW2CR.exe.
#
# On Apple Silicon (Rosetta 2), launch.sh also installs payload/steam/
# h2-dwmapi.dll (tools/h2-dwmapi.c) for h2-mod.exe alone to prevent H2-Mod's
# background motd thread from re-entering MW2CR.exe's Arxan-packed TLS
# callback during unpack (0x180264B30).

# Run the same read-only check from either library. Source-only during Play.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  [ "${1:-}" = check ] && [ -n "${2:-}" ] && [ -n "${3:-}" ] || exit 2
  kit=$(cd "$(dirname "$0")/.." && pwd)
  home=$3
  case "${4:-}" in
    own) prefix="$home/prefix-steam" ;;
    battlenet) prefix="$home/prefix-battlenet" ;;
    *) exit 2 ;;
  esac
  WINEPREFIX="$home/prefix-battlenet"
  . "$kit/tools/battlenet-games.sh"
  bnet_lookup mw2r
  if [ -n "$bnet_folder" ] && [ "$bnet_folder" -ef "$2" ] && [ "$bnet_initial_download" = 1 ]; then
    printf '%s\n\n' "Battle.net has no completed install on record. Finish downloading the campaign and its language pack before going offline."
  fi
  exec /usr/bin/python3 -I "$kit/tools/h2-offline.py" check "$2" "$home" "$prefix"
fi

h2_store="$home/mods/h2mod"
h2_url=https://h2-mod.alicent.cat/data/h2-mod.exe
h2_manifest=https://h2-mod.alicent.cat/files.json
# Pinned main build 697577b (2026-11-09, includes commit c0bb8af Wine fix)
h2_sha256=1b9457dbfae3a76ec79d1053ca47e5db46ad7bf20a6536cb24cac7c944750486
h2_dir=
h2_error=

sil_h2mod_fetch() {
  local f="$h2_store/h2-mod.exe" got want_sha1 got_sha1 want_sz got_sz
  mkdir -p "$h2_store" || { h2_error="Could not create $h2_store."; return 1; }
  if [ -f "$f" ] && [ -s "$f" ]; then
    # Keep a verified binary already cached (either our pinned build or a newer
    # official build updated in place by H2-Mod itself)
    got=$(shasum -a 256 "$f" | cut -d' ' -f1)
    if [ "$got" = "$h2_sha256" ] || [ -f "$h2_store/.verified" ]; then
      return 0
    fi
  fi
  printf '==> %s\n' "Downloading H2-Mod"
  if ! curl -fsSL --proto '=https' --retry 2 --connect-timeout 15 -o "$f.download" "$h2_url"; then
    rm -f "$f.download"
    h2_error="Could not download H2-Mod from h2-mod.alicent.cat: check your internet connection and press Play again."
    return 1
  fi
  got=$(shasum -a 256 "$f.download" | cut -d' ' -f1)
  if [ "$got" != "$h2_sha256" ]; then
    # If upstream published a newer main build, verify exact size + SHA-1
    # against the official manifest over HTTPS.
    read -r want_sz want_sha1 < <(curl -fsSL --proto '=https' --connect-timeout 15 "$h2_manifest" 2>/dev/null |
      /usr/bin/python3 -I -c 'import sys,json
try:
    for row in json.load(sys.stdin):
        if isinstance(row, list) and len(row) >= 3 and row[0] == "h2-mod.exe":
            print(int(row[1]), str(row[2]).lower())
            break
except Exception:
    pass' 2>/dev/null || true)
    got_sz=$(stat -f %z "$f.download" 2>/dev/null || echo 0)
    got_sha1=$(shasum -a 1 "$f.download" | cut -d' ' -f1)
    if [ -z "${want_sha1:-}" ] || [ "$got_sz" != "$want_sz" ] || [ "$got_sha1" != "$want_sha1" ]; then
      rm -f "$f.download"
      h2_error="H2-Mod's download did not match the official checksum."
      return 1
    fi
  fi
  mv -f "$f.download" "$f" && : > "$h2_store/.verified"
}

# Pre-sync H2-Mod's cdata/ assets (~66 MB, 68 files) into Wine's AppData before
# launch so H2-Mod never shows an in-game updater popup or closes & restarts
# itself mid-session. Skipped once verified so offline launches stay instant.
sil_h2mod_sync_cdata() {
  local appdata="$WINEPREFIX/drive_c/users/crossover/AppData/Local/h2-mod"
  if /usr/bin/python3 -I "$kit/tools/h2-offline.py" ready "" "$home" "$WINEPREFIX"; then
    return 0
  fi
  mkdir -p "$appdata" || { h2_error="Could not create $appdata."; return 1; }
  printf '==> %s\n' "Downloading H2-Mod data"
  if ! /usr/bin/python3 -I - "$h2_manifest" "https://h2-mod.alicent.cat/data/" "$appdata" "$kit/tools/h2-offline.py" <<'PY'
import concurrent.futures, hashlib, json, os, runpy, sys, tempfile, urllib.parse, urllib.request

manifest_url, data_base, appdata = sys.argv[1], sys.argv[2], sys.argv[3]
req = urllib.request.Request(manifest_url, headers={"User-Agent": "Siliconium"})
with urllib.request.urlopen(req, timeout=20) as r:
    rows = json.loads(r.read().decode("utf-8"))

todo, sizes = [], {}
for row in rows:
    if not (isinstance(row, list) and len(row) >= 3):
        continue
    rel, want_sz, want_sha1 = str(row[0]), int(row[1]), str(row[2]).lower()
    if not rel.startswith("cdata/"):
        continue
    norm = os.path.normpath(rel)
    if norm != rel or not norm.startswith("cdata/") or norm in sizes or want_sz < 0:
        raise RuntimeError(f"invalid path or size in manifest: {rel}")
    dst = os.path.join(appdata, norm)
    if not os.path.realpath(dst).startswith(os.path.realpath(appdata) + "/cdata/"):
        raise RuntimeError("H2-Mod data path outside cdata")
    sizes[norm] = want_sz
    if os.path.isfile(dst) and os.path.getsize(dst) == want_sz:
        h = hashlib.sha1()
        with open(dst, "rb") as f:
            for chunk in iter(lambda: f.read(65536), b""):
                h.update(chunk)
        if h.hexdigest().lower() == want_sha1:
            continue
    todo.append((rel, dst, want_sz, want_sha1))

def fetch(item):
    rel, dst, want_sz, want_sha1 = item
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    url = data_base + urllib.parse.quote(rel, safe="/")
    tmp = dst + ".part"
    for attempt in range(3):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "Siliconium"})
            h = hashlib.sha1()
            got_sz = 0
            with urllib.request.urlopen(req, timeout=30) as resp, open(tmp, "wb") as out:
                while True:
                    chunk = resp.read(65536)
                    if not chunk:
                        break
                    out.write(chunk)
                    h.update(chunk)
                    got_sz += len(chunk)
            if got_sz != want_sz or h.hexdigest().lower() != want_sha1:
                raise RuntimeError(f"checksum mismatch for {rel}")
            os.replace(tmp, dst)
            return
        except Exception:
            if os.path.exists(tmp):
                try: os.remove(tmp)
                except OSError: pass
            if attempt == 2:
                raise

if not runpy.run_path(sys.argv[4])["valid_inventory"](sizes):
    raise RuntimeError("incomplete H2-Mod data manifest")
if todo:
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
        list(ex.map(fetch, todo))
# Only certify this Wine prefix after successful verification of every file.
with tempfile.NamedTemporaryFile(mode="w", dir=appdata, delete=False) as out:
    json.dump(sizes, out)
os.replace(out.name, os.path.join(appdata, ".siliconium-cdata.json"))
PY
  then
    h2_error="Could not download H2-Mod data from h2-mod.alicent.cat: check your internet connection and press Play again."
    return 1
  fi
  return 0
}

sil_h2mod_prepare() {   # <game folder>
  local src=$1 run="$h2_store/run"
  h2_dir= h2_error=
  if [ -z "$src" ] || [ ! -d "$src" ] ||
     { [ ! -f "$src/MW2CR.exe" ] && [ ! -f "$src/h2_sp64_bnet_ship.exe" ]; }; then
    h2_error="Choose your Modern Warfare 2 Campaign Remastered folder (the one with MW2CR.exe)."
    return 1
  fi
  sil_h2mod_fetch || return 1
  sil_h2mod_sync_cdata || return 1
  if ! h2_error=$(/usr/bin/python3 -I "$kit/tools/h2-offline.py" stage "$src" "$home" "$WINEPREFIX"); then
    h2_error=${h2_error:-"Could not prepare the MW2 Remastered game files."}
    return 1
  fi
  if [ ! -f "$run/h2-mod.exe" ] || [ "$h2_store/h2-mod.exe" -nt "$run/h2-mod.exe" ]; then
    cp -f "$h2_store/h2-mod.exe" "$run/h2-mod.exe.part" && mv -f "$run/h2-mod.exe.part" "$run/h2-mod.exe" || {
      rm -f "$run/h2-mod.exe.part"; h2_error="Could not stage h2-mod.exe in $run."; return 1; }
  fi
  h2_dir=$run
  return 0
}

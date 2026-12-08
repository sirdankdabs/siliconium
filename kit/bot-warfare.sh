#!/bin/bash
# Siliconium: Bot Warfare installer for CoD4X (ineedbots/iw3_bot_warfare +
# callofduty4x/CoD4x_Server) and IW4X (ineedbots/iw4_bot_warfare).
# Every file is downloaded from its official GitHub release and verified
# against its pinned SHA-256; no mod or game binaries are shipped in Siliconium.
#
#   bot-warfare.sh status  cod4x | iw4    installed=<ver> latest=<ver>
#   bot-warfare.sh install cod4x | iw4    download, verify, and install
#   bot-warfare.sh remove  cod4x | iw4    move mod files to the Trash
#
# Progress lines start with "==> "; errors with "ERROR: ".
set -uo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$kit/tools/migrate.sh"
. "$kit/tools/dl-progress.sh"

step() { printf '==> %s\n' "$*"; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Pinned official GitHub releases (SHA-256 verified)
IW3_BW_VER="v2.2.0"
IW3_BW_URL="https://github.com/ineedbots/iw3_bot_warfare/releases/download/v2.2.0/iw3bw220.zip"
IW3_BW_SHA="7b4a65add11b63dd53cad57a51f32efeb48141e314506543909e813f290796ba"

COD4X_SRV_VER="21.3"
COD4X_SRV_URL="https://github.com/callofduty4x/CoD4x_Server/releases/download/21.3/cod4x18_dedrun.exe"
COD4X_SRV_SHA="fb4cb76d3f6f03e2b18c497ba88067038a73d74487652b667a9bc8dd9ed56cc4"

IW4_BW_VER="v2.3.0"
IW4_BW_URL="https://github.com/ineedbots/iw4_bot_warfare/releases/download/v2.3.0/iw4bw230.zip"
IW4_BW_SHA="6ac8708893ac18d2f3fd96d49d95d6135449a50a409811172ef2b38fa94edadc"

bw_root="$home/mods/botwarfare"

read_setting() {   # <key>
  [ -f "$home/settings.conf" ] || return 0
  sed -n "s/^[[:space:]]*$1=//p" "$home/settings.conf" | tail -1
}

iw4_dir() {
  local d
  d=$(read_setting IW4_DIR)
  [ -n "$d" ] || d=$(read_setting OWN_MW2_DIR)
  printf '%s' "$d"
}

sha_ok() {   # <file> <expected sha256>
  [ -f "$1" ] || return 1
  [ "$(/usr/bin/shasum -a 256 "$1" 2>/dev/null | awk '{print $1}')" = "$2" ]
}

trash() {   # <path> <label>
  local p=$1 label=$2 name
  [ -e "$p" ] || return 0
  name="$label (Siliconium $(date '+%Y-%m-%d %H.%M.%S'))"
  mkdir -p "$HOME/.Trash"
  mv "$p" "$HOME/.Trash/$name" || die "Could not move $p to the Trash"
}

fetch_verified() {   # <label> <url> <sha256> <dest>
  local label=$1 url=$2 sha=$3 dest=$4
  mkdir -p "$(dirname -- "$dest")" || die "Could not create download directory"
  if sha_ok "$dest" "$sha"; then return 0; fi
  sil_curl_progress "Downloading $label" 0 "$dest.download" \
    -fsSL --proto '=https' --tlsv1.2 --retry 2 --connect-timeout 15 "$url" || {
      rm -f "$dest.download"
      die "Could not download $label from GitHub: check your internet connection and try again."
    }
  if ! sha_ok "$dest.download" "$sha"; then
    rm -f "$dest.download"
    die "$label failed integrity check (SHA-256 mismatch): Siliconium needs an update."
  fi
  mv -f "$dest.download" "$dest"
}

action=${1:-}
target=${2:-}

case "$target" in
  cod4x)
    c4_bw="$bw_root/cod4x"
    ver_file="$bw_root/cod4x.version"
    case "$action" in
      status)
        inst=
        if [ -f "$c4_bw/cod4x18_dedrun.exe" ] && [ -f "$c4_bw/mods/mp_bots/z_svr_bots.iwd" ]; then
          inst=$(cat "$ver_file" 2>/dev/null || printf '%s' "$IW3_BW_VER")
        fi
        printf 'installed=%s\nlatest=%s\n' "$inst" "$IW3_BW_VER"
        ;;
      install)
        step "Installing Bot Warfare ($IW3_BW_VER) for CoD4X"
        tmp=$(mktemp -d "${TMPDIR:-/tmp}/siliconium-bw-cod4x.XXXXXX") || die "Could not create temp directory"
        trap 'rm -rf "$tmp"' EXIT
        fetch_verified "IW3 Bot Warfare $IW3_BW_VER" "$IW3_BW_URL" "$IW3_BW_SHA" "$bw_root/iw3bw220.zip"
        fetch_verified "CoD4x local server $COD4X_SRV_VER" "$COD4X_SRV_URL" "$COD4X_SRV_SHA" "$bw_root/cod4x18_dedrun.exe"
        step "Extracting Bot Warfare files"
        /usr/bin/bsdtar -xf "$bw_root/iw3bw220.zip" -C "$tmp" || die "Could not extract IW3 Bot Warfare archive"
        src="$tmp/Add to root of CoD4x server"
        [ -f "$src/mods/mp_bots/z_svr_bots.iwd" ] || die "Unexpected IW3 Bot Warfare archive layout"
        mkdir -p "$c4_bw/mods" "$c4_bw/main" || die "Could not create $c4_bw"
        rm -rf "$c4_bw/mods/mp_bots"
        cp -Rp "$src/mods/mp_bots" "$c4_bw/mods/mp_bots" || die "Could not install Bot Warfare mod files"
        cp -f "$bw_root/cod4x18_dedrun.exe" "$c4_bw/cod4x18_dedrun.exe" || die "Could not install CoD4x local server"
        # Keep any player-customized localbotserver.cfg; otherwise create a
        # ready-to-play Combat Training config (bots auto-fill when you join).
        if [ ! -f "$c4_bw/main/localbotserver.cfg" ]; then
          cat > "$c4_bw/main/localbotserver.cfg" <<'CFG'
set sv_hostname "^1Bot ^3War^5fare ^7Local Server"
set sv_punkbuster "0"
set sv_pure "0"
set g_allowVote "1"
set rcon_password "bots"
set bots_main "1"
set bots_main_firstIsHost "1"
set bots_manage_fill "12"
set bots_manage_fill_mode "2"
set bots_manage_fill_watchplayers "1"
set g_gametype "war"
set sv_mapRotation "map mp_crash map mp_crossfire map mp_strike map mp_backlot map mp_shipment map mp_vacant map mp_killhouse map mp_overgrown map mp_broadcast"
CFG
        fi
        printf '%s\n' "$IW3_BW_VER" > "$ver_file"
        step "Bot Warfare $IW3_BW_VER installed for CoD4X"
        ;;
      remove)
        step "Removing Bot Warfare for CoD4X"
        pkill -f 'cod4x18_dedrun\.exe' 2>/dev/null || true
        trash "$c4_bw" "CoD4X Bot Warfare"
        rm -f "$ver_file" "$bw_root/iw3bw220.zip" "$bw_root/cod4x18_dedrun.exe"
        # Clean staged copies inside Siliconium's APFS CoD4X clones (never touch Steam)
        for c in "$home/cod4x"/*; do
          [ -d "$c" ] || continue
          rm -rf "$c/mods/mp_bots" "$c/cod4x18_dedrun.exe" "$c/main/localbotserver.cfg" "$c/usermaps/cod4x_patchv2" 2>/dev/null || true
        done
        step "Bot Warfare removed from CoD4X"
        ;;
      *) die "usage: bot-warfare.sh status | install | remove  cod4x | iw4" ;;
    esac
    ;;
  iw4)
    dir=$(iw4_dir)
    ver_file="$bw_root/iw4.version"
    case "$action" in
      status)
        inst=
        if [ -n "$dir" ] && [ -f "$dir/mods/mp_bots/z_svr_bots.iwd" ]; then
          inst=$(cat "$ver_file" 2>/dev/null || printf '%s' "$IW4_BW_VER")
        fi
        printf 'installed=%s\nlatest=%s\n' "$inst" "$IW4_BW_VER"
        ;;
      install)
        [ -n "$dir" ] && [ -d "$dir" ] || die "Choose the Modern Warfare 2 (IW4X) folder first."
        step "Installing Bot Warfare ($IW4_BW_VER) for IW4X"
        tmp=$(mktemp -d "${TMPDIR:-/tmp}/siliconium-bw-iw4.XXXXXX") || die "Could not create temp directory"
        trap 'rm -rf "$tmp"' EXIT
        fetch_verified "IW4 Bot Warfare $IW4_BW_VER" "$IW4_BW_URL" "$IW4_BW_SHA" "$bw_root/iw4bw230.zip"
        step "Extracting Bot Warfare files into IW4X"
        /usr/bin/bsdtar -xf "$bw_root/iw4bw230.zip" -C "$tmp" || die "Could not extract IW4 Bot Warfare archive"
        src="$tmp/Move files to root of MW2 folder/mods/mp_bots"
        [ -f "$src/z_svr_bots.iwd" ] || die "Unexpected IW4 Bot Warfare archive layout"
        mkdir -p "$dir/mods" "$bw_root" || die "Could not create $dir/mods"
        rm -rf "$dir/mods/mp_bots"
        cp -Rp "$src" "$dir/mods/mp_bots" || die "Could not copy Bot Warfare into $dir/mods/mp_bots"
        printf '%s\n' "$IW4_BW_VER" > "$ver_file"
        step "Bot Warfare $IW4_BW_VER installed for IW4X"
        ;;
      remove)
        step "Removing Bot Warfare for IW4X"
        if [ -n "$dir" ] && [ -d "$dir/mods/mp_bots" ]; then
          trash "$dir/mods/mp_bots" "IW4X Bot Warfare"
        fi
        rm -f "$ver_file" "$bw_root/iw4bw230.zip"
        step "Bot Warfare removed from IW4X"
        ;;
      *) die "usage: bot-warfare.sh status | install | remove  cod4x | iw4" ;;
    esac
    ;;
  *)
    die "usage: bot-warfare.sh status | install | remove  cod4x | iw4"
    ;;
esac

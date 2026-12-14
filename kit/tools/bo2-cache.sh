# DXMT's translated shaders can be merged by key. Metal's binary archives
# cannot. Seed an empty shared archive from a warm client, and keep any
# other local archive intact for rollback. Never replace an unrelated link.
bo2_share_cache() { # <DXMT root> <client exe>
  local root=$1 exe=$2 shared own metal db linked=0 seed quote="'"
  case "$root" in /?*/dxmt) ;; *) return 1 ;; esac
  # Match DXMT's case-insensitive BO2 profile, keeping the real filename
  # for case-sensitive volumes (the default offline campaign is T6SP-Mod).
  case "$(printf '%s' "$exe" | LC_ALL=C tr '[:upper:]' '[:lower:]')" in t6mp.exe|t6zm.exe|t6sp.exe|t6sp-mod.exe) ;; *) return 1 ;; esac
  shared="$root/plutonium-bootstrapper-win32.exe"
  own="$root/$exe"
  metal="$own/com.apple.metal"
  mkdir -p "$shared" "$own" || return 1
  if [ -L "$metal" ]; then
    [ "$(readlink "$metal")" = "$shared/com.apple.metal" ] || return 1
    linked=1
  fi

  for db in "$own"/shaders_*.db; do
    [ -f "$db" ] || continue
    # A prior link marks a completed migration, unless macOS purged
    # the shared database. Never unlink the client on a failed import.
    [ "$linked" = 1 ] && [ -s "$shared/${db##*/}" ] && continue
    /usr/bin/sqlite3 -bail -cmd '.timeout 500' "$shared/${db##*/}" \
      "ATTACH '${db//$quote/$quote$quote}' AS src;
       CREATE TABLE IF NOT EXISTS main.cache_18 (key BLOB PRIMARY KEY, value BLOB NOT NULL);
       INSERT OR IGNORE INTO main.cache_18 SELECT key, value FROM src.cache_18;" || return 1
  done

  seed="$metal"
  [ "$linked" = 0 ] || seed="$metal.sil-local"
  if [ -d "$seed" ] && [ ! -e "$shared/com.apple.metal" ]; then
    # Clone on APFS when available. Preserve the original on failure.
    cp -cRp "$seed" "$shared/com.apple.metal" || return 1
  fi
  if [ "$linked" = 1 ]; then
    mkdir -p "$shared/com.apple.metal"
    return
  fi
  if [ -d "$metal" ]; then
    [ ! -e "$metal.sil-local" ] && [ ! -L "$metal.sil-local" ] || return 1
    mv "$metal" "$metal.sil-local" || return 1
  fi
  if mkdir -p "$shared/com.apple.metal" && ln -s "$shared/com.apple.metal" "$metal"; then
    return 0
  fi
  bo2_restore_cache "$root" "$exe"
  return 1
}

bo2_restore_cache() {
  local metal="$1/$2/com.apple.metal"
  if [ -L "$metal" ]; then
    [ "$(readlink "$metal")" = "$1/plutonium-bootstrapper-win32.exe/com.apple.metal" ] || return 0
    unlink "$metal" || return 1
  fi
  if [ ! -e "$metal" ] && [ -d "$metal.sil-local" ]; then
    mv "$metal.sil-local" "$metal"
  fi
}

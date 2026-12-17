# Sourced by the installer under its exclusive lock. An interruption between
# the two renames must never cost the player the last working installation.
sil_recover_engine() {
  local live=$1
  if [ ! -e "$live" ] && [ -d "$live.old" ]; then
    mv "$live.old" "$live" || return 1
  fi
}

sil_replace_engine() {
  local live=$1 staged=$2 marker=${3:-siliconium.version} loader=${4:-lib/wine/x86_64-unix/wine}
  [ -s "$staged/$marker" ] && [ -x "$staged/$loader" ] || return 1
  sil_recover_engine "$live" || return 1
  if [ -d "$live" ]; then
    rm -rf "$live.old" || return 1
    mv "$live" "$live.old" || return 1
  fi
  if ! mv "$staged" "$live"; then
    sil_recover_engine "$live" || return 1
    return 1
  fi
  rm -rf "$live.old"
}

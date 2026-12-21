# Only for MW2019's private ARM64 engine, after the common Wine overlay.
# The Wine source change is in patches/wine-arm64ec-guest-context.patch.
sil_mw19_original_kernel=e591d3f18699e1bb2b5bc0e8d810eac4d3c3eade6f34fa1f238195c8a7bc49f4
sil_mw19_context_kernel=f7213b6136b97f830d3dab586b63f58286ae8729ef586b36d615b766ef320d3e
sil_mw19_context_delta=71f6a0c085f983cbf546e0995a6a101452c53a54287051cee1219c9de5b20413

sil_mw19_wine_kernel() {  # <game exe> -> expected Wine module digest
  local game_sha=""
  if [[ ${MW19_ARM64EC_CONTEXT:-1} == 1 && -f $1 && ! -L $1 ]]; then
    game_sha=$(sil_digest_file "$1")
    case "$game_sha" in
      "$sil_iw8_mw167_sha256"|"${sil_iw8_mw167_steam_sha256:-}")
        printf '%s\n' "$sil_mw19_context_kernel"
        return 0
        ;;
    esac
  fi
  printf '%s\n' "$sil_mw19_original_kernel"
}

sil_mw19_kernel_matches() {  # <engine> <digest>
  local file="$1/lib/wine/aarch64-windows/ntoskrnl.exe" part
  for part in "$1" "$1/lib" "$1/lib/wine" "${file%/*}"; do
    [[ -d $part && ! -L $part ]] || return 1
  done
  [[ -f $file && ! -L $file ]] && [ "$(sil_digest_file "$file")" = "$2" ]
}

sil_mw19_prefix_dirs() {  # <private prefix> (may not exist on first launch)
  local dir
  for dir in "$1" "$1/drive_c" "$1/drive_c/windows" "$1/drive_c/windows/"{system32,syswow64}; do
    [[ ! -L $dir && ( ! -e $dir || -d $dir ) ]] || return 1
  done
}

# Do not follow an existing link or overwrite a file shared via hard links.
sil_mw19_sync_module() (  # <source> <destination>
  local temp
  [[ -f $1 && ! -L $2 && ( ! -e $2 || -f $2 ) ]] || return 1
  cmp -s "$1" "$2" && return 0
  temp=$(mktemp "${2%/*}/.mw19-module.XXXXXX") || return 1
  trap 'rm -f "$temp"' EXIT
  cp -p "$1" "$temp" && cmp -s "$1" "$temp" && mv -f "$temp" "$2"
)

sil_mw19_stage_wine_context() (  # <staged engine> <delta>
  local stage=${1%/*} dir="$1/lib/wine/aarch64-windows" work
  [[ ${stage##*/} == mw19-crossarch-engine.tmp.?????? && ! -L $stage &&
     ${1##*/} != . && ${1##*/} != .. && -n ${1##*/} && -f $2 && ! -L $2 ]] || return 1
  sil_mw19_kernel_matches "$1" "$sil_mw19_original_kernel" || return 1
  [ "$(sil_digest_file "$2")" = "$sil_mw19_context_delta" ] || return 1
  work=$(/usr/bin/mktemp -d "$dir/.context.XXXXXX") || return 1
  trap '/bin/rm -rf "$work"' EXIT
  /usr/bin/bspatch "$dir/ntoskrnl.exe" "$work/ntoskrnl.exe" "$2" || return 1
  [ "$(sil_digest_file "$work/ntoskrnl.exe")" = "$sil_mw19_context_kernel" ] || return 1
  /bin/chmod 700 "$work/ntoskrnl.exe" && /bin/mv -f "$work/ntoskrnl.exe" "$dir/"
)

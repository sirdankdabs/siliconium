# macOS ships a native digest implementation. Preserve the two-space shasum
# file format so existing registry and engine signatures remain valid.
sil_digest_files() {
  local output f
  for f in "$@"; do
    case "$f" in *\\*|*$'\n'*) /usr/bin/shasum -a 256 "$@"; return $? ;; esac
  done
  if output=$(/usr/bin/openssl dgst -sha256 -r "$@" 2>/dev/null) &&
     [[ "$output" =~ ^[0-9a-f]{64}\ \* ]]; then
    printf '%s\n' "$output" | LC_ALL=C /usr/bin/sed 's/ \*/  /'
  else
    /usr/bin/shasum -a 256 "$@"
  fi
}

sil_digest_file() {
  local output
  if output=$(/usr/bin/openssl dgst -sha256 -r "$1" 2>/dev/null) &&
     [[ "${output%% *}" =~ ^[0-9a-f]{64}$ ]]; then
    printf '%s\n' "${output%% *}"
  else
    output=$(/usr/bin/shasum -a 256 < "$1") || return 1
    printf '%s\n' "${output%% *}"
  fi
}

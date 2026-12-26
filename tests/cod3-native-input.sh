#!/bin/bash
# Exercise the native key map without a game, SDL window or installed profile.
set -euo pipefail
base=$(cd "$(dirname "$0")/.." && pwd)
. "${KIT:-$base/kit}/cod3-native-input.sh"

fresh=$(cod3_native_input < /dev/null)
for binding in 'mouse_stick = right' 'mouse_speed = 0.44' 'mouse_deadzone = 16' \
    'left_up = W' 'left_left = A' 'left_down = S' 'left_right = D' \
    'right_up = I' 'right_left = J' 'right_down = K' 'right_right = L' \
    'r1 = Left Mouse, Z' 'l1 = Right Mouse, X' 'r3 = Middle Mouse, V' \
    'square = R, F' 'roll = none' 'rage = none' 'menu = Esc, P'; do
    grep -Fxq "$binding" <<< "$fresh"
done
for preset in precision:0.28 balanced:0.44 fast:0.72; do
    tuned=$(cod3_native_input "${preset%:*}" <<< "$fresh")
    grep -Fxq "mouse_speed = ${preset#*:}" <<< "$tuned"
    [ "$(cod3_native_input balanced <<< "$tuned")" = "$fresh" ]
done
if cod3_native_input invalid < /dev/null 2>/dev/null; then exit 1; fi
if cod3_native_input 0.05 < /dev/null 2>/dev/null; then exit 1; fi
if cod3_native_input 2.50 < /dev/null 2>/dev/null; then exit 1; fi
if cod3_native_input balanced invalid < /dev/null 2>/dev/null; then exit 1; fi

# Numeric sensitivity and Y-axis inversion support
numeric=$(cod3_native_input 0.56 1 <<< "$fresh")
grep -Fxq 'mouse_speed = 0.56' <<< "$numeric"
grep -Fxq 'mouse_invert = y' <<< "$numeric"
reverted=$(cod3_native_input balanced 0 <<< "$numeric")
[ "$reverted" = "$fresh" ]

# Only the last active assignment changes. Keep the rest byte-for-byte.
custom_keys() {
    printf 'mouse_speed = 1\r\nleft_up = T\r\nmouse_stick = off\r\n'
    printf 'Mouse Speed=%s # tuned\r\n# mouse_speed = 4\r\nlook = soft_edges' "$1"
}
custom_keys 2 | cod3_native_input precision | cmp - <(custom_keys 0.28)
printf 'scale = 3' | cod3_native_input fast | cmp - <(printf 'scale = 3\nmouse_speed = 0.72\n')
printf 'scale = 3' | cod3_native_input 0.60 1 | cmp - <(printf 'scale = 3\nmouse_speed = 0.60\nmouse_invert = y\n')
# Comma-decimal locales (e.g. es_ES.UTF-8) must still emit dot-decimal keys.ini values
es_out=$(LC_ALL=es_ES.UTF-8 cod3_native_input 0.50 1 <<< "$fresh")
grep -Fxq 'mouse_speed = 0.50' <<< "$es_out"
grep -Fxq 'mouse_invert = y' <<< "$es_out"
echo "Call of Duty 3 native input checks passed."

#!/bin/bash
# Filter a new or existing private INI. PCSX2 v2.7.73.1 adds Pointer*DeadZone
# to every nonzero delta in InputManager::GenerateRelativeMouseEvents. Lower
# that initial jump and discard excess motion each poll. Leave the shared
# DualShock 2 sensitivity and every keyboard, mouse and SDL binding alone.
cod3_mouse_profile() {
  local speed
  case "${1:-balanced}" in
    precision) speed=14 ;;
    balanced)  speed=22 ;;
    fast)      speed=36 ;;
    *)
      if [[ "${1:-}" =~ ^[0-9]+(\.[0-9]+)?$ ]] &&
         LC_ALL=C awk -v v="$1" 'BEGIN { exit !(v >= 0.10 && v <= 2.00) }'; then
        speed=$(LC_ALL=C awk -v v="$1" 'BEGIN { s = int(v * 50 + 0.5); if (s < 5) s = 5; if (s > 100) s = 100; print s }')
      else
        echo "ERROR: Invalid PS2 mouse sensitivity." >&2
        return 1
      fi
      ;;
  esac
  LC_ALL=C awk -v speed="$speed" '
    function emit_mouse() {
      print "PointerXSpeed = " speed
      print "PointerYSpeed = " speed
      print "PointerXDeadZone = 12"
      print "PointerYDeadZone = 12"
      print "PointerInertia = 0"
    }
    /^[[:space:]]*\[/ {
      pad = tolower($0) ~ /^[[:space:]]*\[pad\][[:space:]]*$/
      print
      if (pad && !seen) { emit_mouse(); seen=1 }
      next
    }
    pad && tolower($0) ~ /^[[:space:]]*pointer([xy](speed|deadzone)|inertia)[[:space:]]*=/ { next }
    { print }
    END { if (!seen) { print "\n[Pad]"; emit_mouse() } }
  '
}

# First-run bindings for the PS2 game's default layout (US manual pp. 3, 6–8).
# PCSX2 reads repeated keys as alternatives. Keep Space and Tab out of its
# emulator hotkeys so jumping and checking objectives never pause or speed up play.
# Preserve key order. The ARM build's SimpleIni GetAllValues starts at
# multimap::find, which can skip earlier alternatives on Apple libc++.
# This order preserves every binding through load and save on v2.7.73.1.
cod3_input() {
  cod3_mouse_profile "${1:-balanced}" <<'INI'
[InputSources]
Keyboard = true
Mouse = true
SDL = true

[Hotkeys]
ToggleFullscreen = Keyboard/F11
TogglePause = Keyboard/P
OpenPauseMenu = Keyboard/Escape
OpenPauseMenu = SDL-0/Guide

[Pad]

[Pad1]
R2 = Keyboard/G
R2 = SDL-0/+RightTrigger
L2 = Keyboard/E
L2 = SDL-0/+LeftTrigger
Select = Keyboard/Tab
Select = SDL-0/Back
Up = Keyboard/Up
Up = SDL-0/DPadUp
Down = Keyboard/Down
Down = SDL-0/DPadDown
Left = Keyboard/Left
Left = SDL-0/DPadLeft
Right = Keyboard/Right
Right = SDL-0/DPadRight
LUp = Keyboard/W
LUp = SDL-0/-LeftY
LDown = Keyboard/S
LDown = SDL-0/+LeftY
LLeft = Keyboard/A
LLeft = SDL-0/-LeftX
LRight = Keyboard/D
LRight = SDL-0/+LeftX
RUp = Pointer-0/Y-
RUp = Keyboard/I
RUp = SDL-0/-RightY
RDown = Pointer-0/Y+
RDown = Keyboard/K
RDown = SDL-0/+RightY
Type = DualShock2
RRight = Pointer-0/X+
RRight = Keyboard/L
RRight = SDL-0/+RightX
Cross = Keyboard/Space
Cross = SDL-0/FaceSouth
Circle = Keyboard/C
Circle = SDL-0/FaceEast
Triangle = Keyboard/Q
Triangle = SDL-0/FaceNorth
Square = Keyboard/R
Square = Keyboard/F
Square = SDL-0/FaceWest
L1 = Pointer-0/RightButton
L1 = Keyboard/X
L1 = SDL-0/LeftShoulder
R1 = Pointer-0/LeftButton
R1 = Keyboard/Z
R1 = SDL-0/RightShoulder
RLeft = Pointer-0/X-
RLeft = Keyboard/J
RLeft = SDL-0/-RightX
Start = Keyboard/Return
Start = SDL-0/Start
L3 = Keyboard/Shift
L3 = SDL-0/LeftStick
R3 = Keyboard/V
R3 = Pointer-0/MiddleButton
R3 = SDL-0/RightStick
LargeMotor = SDL-0/LargeMotor
SmallMotor = SDL-0/SmallMotor
INI
}

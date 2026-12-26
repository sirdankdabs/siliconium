#!/bin/bash
# ps2-native-recomp reads keys.ini through host/keymap.cpp. SDL gamepads
# are handled separately, so this file only maps the keyboard and mouse.
cod3_native_input() {
  local speed invert=""
  # host/window.cpp converts mouse counts/ms to stick units at 60 * speed.
  # Accept named presets or an explicit numeric speed in [0.10, 2.00].
  case "${1:-balanced}" in
    precision) speed=0.28 ;;
    balanced)  speed=0.44 ;;
    fast)      speed=0.72 ;;
    *)
      if [[ "${1:-}" =~ ^[0-9]+(\.[0-9]+)?$ ]] &&
         LC_ALL=C awk -v v="$1" 'BEGIN { exit !(v >= 0.10 && v <= 2.00) }'; then
        speed=$(LC_ALL=C awk -v v="$1" 'BEGIN { printf "%.2f", v }')
      else
        echo "ERROR: Invalid PS2 mouse sensitivity." >&2
        return 1
      fi
      ;;
  esac
  if [ "$#" -ge 2 ]; then
    case "$2" in
      0|off) invert=off ;;
      1|y)   invert=y ;;
      *) echo "ERROR: Invalid PS2 mouse invert setting." >&2; return 1 ;;
    esac
  fi
  PERL5LIB= PERL5OPT= /usr/bin/perl -e '
    use strict;
    use warnings;
    my ($speed, $invert) = @ARGV;
    my @lines = <STDIN>;
    if (!@lines) {
      my $inv = $invert ne "" ? $invert : "off";
      print <<"INI";
# Call of Duty 3 (PS2)
# F1 opens the quick menu. F11 toggles fullscreen.
# Siliconium updates mouse_speed when you launch the game.
mouse_stick = right
mouse_speed = $speed
mouse_invert = $inv
mouse_deadzone = 16

left_up = W
left_down = S
left_left = A
left_right = D
right_up = I
right_down = K
right_left = J
right_right = L
dpad_up = Up
dpad_down = Down
dpad_left = Left
dpad_right = Right

cross = Space
circle = C
triangle = Q
square = R, F
l1 = Right Mouse, X
r1 = Left Mouse, Z
l2 = E
r2 = G
l3 = Left Shift, Right Shift
r3 = Middle Mouse, V
start = Enter
select = Tab
menu = Esc, P
roll = none
rage = none
INI
      exit 0;
    }

    sub set_key {
      my ($rows, $target, $canonical, $val) = @_;
      for my $line (reverse @$rows) {
        next if $line =~ /^\s*[#;\[]/;
        my ($key, $value) = split /=/, $line, 2;
        next unless defined $value;
        (my $name = lc($key)) =~ s/[^a-z0-9]//g;
        next unless $name eq $target;
        my ($prefix) = $value =~ /^([ \t]*)/;
        my ($suffix) = $value =~ /([ \t]+#.*|\s*)\z/s;
        $line = "$key=$prefix$val$suffix";
        return;
      }
      my $nl = $rows->[0] =~ /\r\n$/ ? "\r\n" : "\n";
      $rows->[-1] .= $nl unless $rows->[-1] =~ /\n$/;
      push @$rows, "$canonical = $val$nl";
    }

    # As in keymap::parse, the last assignment wins. Keep the original
    # key spelling, inline comments, line endings and all other rows intact.
    set_key(\@lines, "mousespeed", "mouse_speed", $speed);
    set_key(\@lines, "mouseinvert", "mouse_invert", $invert) if $invert ne "";
    print @lines;
  ' "$speed" "$invert"
}

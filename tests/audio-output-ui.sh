#!/bin/bash
# Unit tests for BO3 audio output selection, CoreAudio enumeration safety,
# settings.conf UID/whitespace preservation, and SwiftUI BO3 wiring.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/audio-output-ui.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# 1. Pure Foundation unit tests (no CoreAudio/AppKit/SwiftUI required).
swiftc "$root/app/Sources/Siliconium/AudioOutputSelection.swift" \
       "$root/tests/audio-output-ui.swift" \
       -o "$tmp/audio-output-ui"
"$tmp/audio-output-ui"

# 2. Settings.conf raw-whitespace & CR/LF sanitization + live CoreAudio enumerator test.
cat > "$tmp/settings-and-hal.swift" <<'SWIFT'
import Foundation

@main
struct SettingsAndHALTests {
    static func main() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TEST_TMP"]!, isDirectory: true)
        let conf = dir.appendingPathComponent("settings.conf")

        // Preserves '#', ':', ',', quotes, backslashes, and trailing spaces in BO3_AUDIO_DEVICE and BO3_AUDIO_DEVICE_NAME.
        var s = Settings()
        let trickyUID = #"AppleUSBAudioEngine:Focusrite "Pro"\Lab:Scarlett 2i2 #2:14200000:1,2 "#
        let trickyName = #"Focusrite "Pro"\Scarlett #2 "#
        s[AudioOutputSettings.bo3DeviceKey] = trickyUID
        s[AudioOutputSettings.bo3DeviceNameKey] = trickyName
        s["MAXFPS"] = " 120 "
        s["OTHER_KEY"] = "val1\r\nFAKE_KEY=injected"
        s.save(to: conf)

        let rawDisk = try String(contentsOf: conf, encoding: .utf8)
        precondition(!rawDisk.contains("\nFAKE_KEY="), "CR/LF in value must not inject a new settings.conf line")

        let loaded = try Settings.load(from: conf)
        precondition(loaded[AudioOutputSettings.bo3DeviceKey] == trickyUID,
                     "BO3_AUDIO_DEVICE must round-trip verbatim including '#' and trailing space")
        precondition(loaded[AudioOutputSettings.bo3DeviceNameKey] == trickyName,
                     "BO3_AUDIO_DEVICE_NAME must round-trip verbatim including '#' and trailing space")
        precondition(loaded["MAXFPS"] == "120", "Standard keys must still trim whitespace")
        precondition(loaded["FAKE_KEY"] == nil, "Injected line must not exist")

        // readUTF8Value must obey the exact same raw-whitespace rule.
        precondition(Settings.readUTF8Value(forKey: AudioOutputSettings.bo3DeviceKey, from: conf) == trickyUID)
        precondition(Settings.readUTF8Value(forKey: AudioOutputSettings.bo3DeviceNameKey, from: conf) == trickyName)
        precondition(Settings.readUTF8Value(forKey: "MAXFPS", from: conf) == "120")

        // CRLF and \r\r\n line endings must strip only CRs, never trailing spaces on audio keys,
        // and must not succumb to Swift's extended-grapheme-cluster "\r\n" split trap.
        let crlfConf = dir.appendingPathComponent("settings-crlf.conf")
        try "BO3_AUDIO_DEVICE=\(trickyUID)\r\nBO3_AUDIO_DEVICE_NAME=\(trickyName)\r\r\nMAXFPS= 160 \r\r\n".write(to: crlfConf, atomically: true, encoding: .utf8)
        let crlfLoaded = try Settings.load(from: crlfConf)
        precondition(crlfLoaded[AudioOutputSettings.bo3DeviceKey] == trickyUID)
        precondition(crlfLoaded[AudioOutputSettings.bo3DeviceNameKey] == trickyName)
        precondition(crlfLoaded["MAXFPS"] == "160")
        precondition(Settings.readUTF8Value(forKey: AudioOutputSettings.bo3DeviceKey, from: crlfConf) == trickyUID)
        precondition(Settings.readUTF8Value(forKey: AudioOutputSettings.bo3DeviceNameKey, from: crlfConf) == trickyName)
        precondition(Settings.readUTF8Value(forKey: "MAXFPS", from: crlfConf) == "160")

        // Live read-only CoreAudio HAL probe on this Mac.
        let liveDevices = CoreAudioOutputEnumerator.enumerate()
        for d in liveDevices {
            precondition(!d.uid.isEmpty && !d.uid.contains("\n") && !d.uid.contains("\r"))
            precondition(!d.name.isEmpty && !d.name.contains("\n") && !d.name.contains("\r"))
            precondition(d.outputChannels > 0)
        }
        print("PASS settings.conf UID/CRLF round-trip and live CoreAudio HAL probe (\(liveDevices.count) output device(s))")
    }
}
SWIFT

sources="$root/app/Sources/Siliconium"
sed 's/^@main$/\/\/ @main stripped for test/' "$sources/Views.swift" > "$tmp/Views.swift"
swiftc_args=(-j4 -parse-as-library -target arm64-apple-macosx15.0)
plugins=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins
if [ -d "$plugins" ]; then swiftc_args+=(-plugin-path "$plugins"); fi
srcs=("$tmp/Views.swift" "$tmp/settings-and-hal.swift")
for sf in "$sources"/*.swift; do
  [ "$(basename -- "$sf")" = "Views.swift" ] && continue
  srcs+=("$sf")
done
swiftc "${swiftc_args[@]}" "${srcs[@]}" -o "$tmp/settings-and-hal"
TEST_TMP="$tmp" SIL_HOME="$tmp/home" "$tmp/settings-and-hal"

# 3. Verify UI wiring for both BO3 Steam and BO3 EZZ (plus Settings & LogView).
grep -Fq 'BO3AudioMenu(monitor: state.audioOutputs, style: .labeled)' "$sources/Views.swift"
grep -Fq 'BO3AudioMenu(monitor: state.audioOutputs, style: .compact)' "$sources/Views.swift"
grep -Fq 'BO3AudioSettingsSection(monitor: state.audioOutputs,' "$sources/SettingsViews.swift"
grep -Fq 'private func restoreBOIIIDefaults()' "$sources/SettingsViews.swift"
grep -Fq '@ObservedObject var audioOutputs: AudioOutputMonitor' "$sources/SettingsViews.swift"
grep -Fq 'Audio: \(audioDiag)' "$sources/SettingsViews.swift"
echo "PASS BO3 Steam & BO3 EZZ SwiftUI wiring assertions"

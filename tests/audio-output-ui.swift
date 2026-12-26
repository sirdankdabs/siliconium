import Foundation

@main
struct AudioOutputUITests {
    static func checkNameAndUIDSanitization() {
        // Real CoreAudio Bluetooth device names on macOS can contain leading spaces and CRLF.
        precondition(AudioOutputDevice.sanitizeName(" Pebble V3\r\n") == "Pebble V3")
        precondition(AudioOutputDevice.sanitizeName("  Focusrite\tScarlett\n2i2  ") == "Focusrite Scarlett 2i2")
        precondition(AudioOutputDevice.sanitizeName("Scarlett 18i20\u{0007}\r\n  USB") == "Scarlett 18i20 USB")
        precondition(AudioOutputDevice.sanitizeName("   \r\n\t  ") == "Audio Output")
        precondition(AudioOutputDevice.sanitizeName("") == "Audio Output")

        // CoreAudio UIDs must keep spaces, '#', ':', ',', quotes, backslashes, and trailing spaces verbatim while stripping CR/LF.
        let trickyUID = #"AppleUSBAudioEngine:Focusrite "Pro"\Lab:Scarlett 2i2 #2:14200000:1,2 "#
        precondition(AudioOutputDevice.sanitizeUID(trickyUID) == trickyUID)
        precondition(AudioOutputDevice.sanitizeUID("uid-a\r\ninjected=1") == "uid-ainjected=1")
        precondition(AudioOutputDevice.sanitizeName(#"  Scarlett "Pro"\2i2  "#) == #"Scarlett "Pro"\2i2"#)
    }

    static func checkTransportsAndFormatting() {
        precondition(AudioOutputTransport.usb.symbolName == "cable.connector")
        precondition(AudioOutputTransport.thunderbolt.symbolName == "cable.connector")
        precondition(AudioOutputTransport.pci.symbolName == "cable.connector")
        precondition(AudioOutputTransport.bluetooth.symbolName == "headphones")
        precondition(AudioOutputTransport.hdmi.symbolName == "display")
        precondition(AudioOutputTransport.displayPort.symbolName == "display")
        precondition(AudioOutputTransport.airPlay.symbolName == "airplayaudio")
        precondition(AudioOutputTransport.virtual.symbolName == "waveform")
        precondition(AudioOutputTransport.aggregate.symbolName == "waveform")
        precondition(AudioOutputTransport.builtIn.symbolName == "speaker.wave.2")
        precondition(AudioOutputTransport.other.symbolName == "speaker.wave.2")

        precondition(AudioOutputTransport.usb.isExternal)
        precondition(AudioOutputTransport.thunderbolt.isExternal)
        precondition(AudioOutputTransport.bluetooth.isExternal)
        precondition(!AudioOutputTransport.builtIn.isExternal)
        precondition(!AudioOutputTransport.virtual.isExternal)
        precondition(!AudioOutputTransport.aggregate.isExternal)

        let builtIn = AudioOutputDevice(
            uid: "BuiltInSpeakerDevice",
            name: "MacBook Pro Speakers",
            transport: .builtIn,
            outputChannels: 2,
            sampleRateHz: 48_000,
            isDefault: false
        )
        precondition(builtIn.formattedSampleRate == "48 kHz")
        precondition(builtIn.formatSummary == "Built-in · 48 kHz")
        precondition(builtIn.menuTitle == "MacBook Pro Speakers · Built-in · 48 kHz")
        precondition(!builtIn.needsAdaptationNote)
        precondition(builtIn.adaptationNote == nil)

        let bt = AudioOutputDevice(
            uid: "84-D3-52-00-11-22:output",
            name: " Pebble V3\r\n",
            transport: .bluetooth,
            outputChannels: 2,
            sampleRateHz: 44_100,
            isDefault: true
        )
        precondition(bt.name == "Pebble V3")
        precondition(bt.formattedSampleRate == "44.1 kHz")
        precondition(bt.formatSummary == "Bluetooth · 2 ch · 44.1 kHz")
        precondition(bt.menuTitle == "Pebble V3 · Bluetooth · 44.1 kHz")
        precondition(!bt.needsAdaptationNote)

        let pro18 = AudioOutputDevice(
            uid: "AppleUSBAudioEngine:Focusrite:Scarlett 18i20 #1:14200000:1",
            name: "Scarlett 18i20 USB",
            transport: .usb,
            outputChannels: 18,
            sampleRateHz: 96_000,
            isDefault: false
        )
        precondition(pro18.formattedSampleRate == "96 kHz")
        precondition(pro18.formatSummary == "USB · 18 ch · 96 kHz")
        precondition(pro18.menuTitle == "Scarlett 18i20 USB · USB · 18 ch · 96 kHz")
        precondition(pro18.needsAdaptationNote)
        precondition(pro18.adaptationNote == "Automatically adapted to 48 kHz stereo for BO3.")

        let pro4ch48k = AudioOutputDevice(
            uid: "MOTU-M4",
            name: "MOTU M4",
            transport: .usb,
            outputChannels: 4,
            sampleRateHz: 48_000,
            isDefault: false
        )
        precondition(pro4ch48k.needsAdaptationNote)

        let hiRate2ch = AudioOutputDevice(
            uid: "DAC-192",
            name: "USB DAC",
            transport: .usb,
            outputChannels: 2,
            sampleRateHz: 192_000,
            isDefault: false
        )
        precondition(hiRate2ch.formattedSampleRate == "192 kHz")
        precondition(hiRate2ch.needsAdaptationNote)

        // Compact label truncation
        precondition(pro18.compactName(maxLength: 18) == "Scarlett 18i20 USB")
        precondition(pro18.compactName(maxLength: 16) == "Scarlett 18i20…")
        precondition(AudioOutputDevice.compact("Short", maxLength: 16) == "Short")
        precondition(AudioOutputDevice.compact("Hello", maxLength: 1) == "…")
    }

    static func checkSortingAndStateResolution() {
        let builtIn = AudioOutputDevice(
            uid: "BuiltInSpeakerDevice",
            name: "MacBook Pro Speakers",
            transport: .builtIn,
            outputChannels: 2,
            sampleRateHz: 48_000,
            isDefault: false
        )
        let virtual = AudioOutputDevice(
            uid: "BlackHole2ch_UID",
            name: "BlackHole 2ch",
            transport: .virtual,
            outputChannels: 2,
            sampleRateHz: 48_000,
            isDefault: false
        )
        let scarlett = AudioOutputDevice(
            uid: "AppleUSBAudioEngine:Focusrite:Scarlett 2i2 #2:14200000:1",
            name: "Scarlett 2i2 USB",
            transport: .usb,
            outputChannels: 2,
            sampleRateHz: 48_000,
            isDefault: true
        )
        let apollo = AudioOutputDevice(
            uid: "UA-Apollo-Twin-X",
            name: "Universal Audio Apollo Twin X",
            transport: .thunderbolt,
            outputChannels: 10,
            sampleRateHz: 96_000,
            isDefault: false
        )
        let monitor = AudioOutputDevice(
            uid: "HDMI-XB273K",
            name: "XB273K V6",
            transport: .displayPort,
            outputChannels: 2,
            sampleRateHz: 48_000,
            isDefault: false
        )

        let sorted = AudioOutputState.sortDevices([virtual, builtIn, monitor, apollo, scarlett])
        precondition(sorted.map(\.uid) == [scarlett.uid, apollo.uid, monitor.uid, builtIn.uid, virtual.uid])

        // Automatic values
        for raw in [nil, "", "   ", "auto", "AUTO", "default", "Default"] as [String?] {
            precondition(AudioOutputState.isAutomaticValue(raw))
            let state = AudioOutputState.resolve(savedUID: raw, savedName: nil, devices: sorted)
            precondition(state == .automatic(activeDefault: scarlett))
            precondition(state.isAutomatic)
            precondition(!state.isWarning)
            precondition(state.symbolName == "cable.connector")
            precondition(state.compactButtonLabel() == "Audio")
            precondition(state.labeledButtonTitle() == "Audio: Auto (Scarlett 2i2 USB)")
            precondition(state.tooltip.contains("Automatic (macOS Default — Scarlett 2i2 USB"))
        }

        // Pinned active external multi-channel device
        let pinned = AudioOutputState.resolve(savedUID: apollo.uid, savedName: "Old Name", devices: sorted)
        precondition(pinned == .pinned(device: apollo))
        precondition(!pinned.isAutomatic)
        precondition(!pinned.isWarning)
        precondition(pinned.symbolName == "cable.connector")
        precondition(pinned.compactButtonLabel() == "Universal Audio…")
        precondition(pinned.labeledButtonTitle(maxNameLength: 16) == "Audio: Universal Audio…")
        precondition(pinned.tooltip.contains("Automatically adapted to 48 kHz stereo for BO3."))

        // Disconnected pinned device falls back cleanly to active default while preserving UID
        let disconnected = AudioOutputState.resolve(
            savedUID: "AppleUSBAudioEngine:RME:Babyface Pro #1",
            savedName: " Babyface Pro\r\n",
            devices: sorted
        )
        precondition(disconnected == .disconnectedFallback(
            savedUID: "AppleUSBAudioEngine:RME:Babyface Pro #1",
            savedName: "Babyface Pro",
            activeDefault: scarlett
        ))
        precondition(disconnected.isWarning)
        precondition(disconnected.symbolName == "exclamationmark.triangle.fill")
        precondition(disconnected.effectiveDevice == scarlett)
        precondition(disconnected.compactButtonLabel() == "Babyface Pro")
        precondition(disconnected.labeledButtonTitle() == "Audio: Babyface Pro (Disconnected)")
        precondition(disconnected.tooltip.contains("Babyface Pro"))
        precondition(disconnected.tooltip.contains("Scarlett 2i2 USB"))

        // Disconnected with missing saved name uses clear fallback label
        let unnamedDisconnected = AudioOutputState.resolve(
            savedUID: "MissingUID",
            savedName: "  \n ",
            devices: sorted
        )
        precondition(unnamedDisconnected == .disconnectedFallback(
            savedUID: "MissingUID",
            savedName: "Saved Audio Device",
            activeDefault: scarlett
        ))

        // Diagnostics summaries
        let diagAuto = AudioOutputState.diagnosticSummary(devices: sorted, savedBO3UID: nil, savedBO3Name: nil)
        precondition(diagAuto == "Scarlett 2i2 USB (USB, 2ch, 48 kHz)")
        let diagPinned = AudioOutputState.diagnosticSummary(devices: sorted, savedBO3UID: apollo.uid, savedBO3Name: apollo.name)
        precondition(diagPinned == "Scarlett 2i2 USB (USB, 2ch, 48 kHz) · BO3: Universal Audio Apollo Twin X (Thunderbolt, 10ch, 96 kHz)")
        let diagDisc = AudioOutputState.diagnosticSummary(devices: sorted, savedBO3UID: "RME", savedBO3Name: "Babyface Pro")
        precondition(diagDisc == "Scarlett 2i2 USB (USB, 2ch, 48 kHz) · BO3: Babyface Pro (disconnected, fallback to default)")
        precondition(AudioOutputState.diagnosticSummary(devices: [], savedBO3UID: nil, savedBO3Name: nil) == "none")
    }

    static func main() {
        checkNameAndUIDSanitization()
        checkTransportsAndFormatting()
        checkSortingAndStateResolution()
        print("PASS audio-output-ui pure selection, sanitization, sorting, and fallback tests")
    }
}

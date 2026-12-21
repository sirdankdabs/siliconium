import Darwin
import Foundation

@main
struct ProcessOutputTests {
    static func main() {
        alarm(15)
        let noisy = Process()
        noisy.executableURL = URL(fileURLWithPath: "/bin/bash")
        noisy.arguments = ["-c", "dd if=/dev/zero bs=1048576 count=1 >&2; dd if=/dev/zero bs=1048576 count=1"]
        precondition(ProcessOutput.capture(noisy).utf8.count == 1_048_576)
        let failed = Process()
        failed.executableURL = URL(fileURLWithPath: "/bin/bash")
        failed.arguments = ["-c", "printf partial; exit 7"]
        precondition(ProcessOutput.capture(failed) == "partial" && failed.terminationStatus == 7)
        let absent = Process()
        absent.executableURL = URL(fileURLWithPath: "/dev/null/not-executable")
        precondition(ProcessOutput.capture(absent).isEmpty)

        let missing = Process()
        missing.executableURL = absent.executableURL
        precondition(!ProcessOutput.runAndWait(missing))
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/false")
        precondition(ProcessOutput.runAndWait(probe) && probe.terminationStatus == 1)

        let notified = DispatchSemaphore(value: 0)
        let observed = Process()
        observed.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        observed.terminationHandler = { _ in notified.signal() }
        precondition(ProcessOutput.runAndWait(observed) && observed.terminationStatus == 0)
        precondition(notified.wait(timeout: .now() + 2) == .success)

        // EOF may precede termination. The bounded callback wait must fall
        // back to waiting for the child, even when stdout is already closed.
        let delayed = Process()
        delayed.executableURL = URL(fileURLWithPath: "/bin/bash")
        delayed.arguments = ["-c", "printf early; exec 1>&-; sleep 0.1; exit 6"]
        precondition(ProcessOutput.capture(delayed) == "early" && delayed.terminationStatus == 6)
        print("PASS synchronous probes, existing handler and early EOF")

        let session = "logs/mw19/20261216T175108-crossarch-16496.log"
        precondition(ProcessOutput.errorLog(in: "Modern Warfare exited under Wine ARM64 (code 66). See \(session).") == session)
        let bo6Session = "logs/bo6/20261218T140000-crossarch-12345.log"
        precondition(ProcessOutput.errorLog(in: "Black Ops 6 exited under Wine ARM64 (code 66). See \(bo6Session).") == bo6Session)
        let iw8Session = "logs/iw8-gptk4/20261221T123456-crossarch-1234.log"
        precondition(ProcessOutput.errorLog(in: "IW8-Mod (Warzone) exited unexpectedly (code 5). See \(iw8Session).") == iw8Session)
        precondition(ProcessOutput.errorLog(in: "(see logs/wineboot.log)") == "logs/wineboot.log")
        precondition(ProcessOutput.errorLog(in: "See logs/setup-1.txt") == "logs/setup-1.txt")
        for invalid in ["logs/mw19/../private.log", "logs/../a.log", "/tmp/logs/mw19/other.log",
                        "logs/mw19/file.log.exe", "logs/other/nested.log", "logs/iw8-linuxhost/20261221T123456-1234.log", "no diagnostic"] {
            precondition(ProcessOutput.errorLog(in: invalid) == nil)
        }
        print("PASS MW2019 session logs, top-level logs and invalid paths")
        alarm(0)
        print("PASS large stderr and stdout, nonzero status and failed spawn")
    }
}

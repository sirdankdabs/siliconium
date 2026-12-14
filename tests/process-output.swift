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
        alarm(0)
        print("PASS large stderr and stdout, nonzero status and failed spawn")
    }
}

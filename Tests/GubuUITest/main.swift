import Foundation

// Tests of the running app. Usage:
//   GubuUITest <path to the Gubu test binary> [--verbose] [--only performance|interface]
// Scripts/ui-test.sh builds that binary and calls this.

var failures = 0
var checks = 0

@MainActor
func check(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #fileID, line: UInt = #line) {
    checks += 1
    if !condition() {
        failures += 1
        print("FAIL [\(file):\(line)] \(message)")
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let binaryPath = arguments.first(where: { !$0.hasPrefix("--") }) else {
    print("usage: GubuUITest <Gubu test binary> [--verbose] [--only performance|interface]")
    exit(2)
}
let verbose = arguments.contains("--verbose")
let only = arguments.firstIndex(of: "--only").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }

let driver = try AppDriver(binary: URL(fileURLWithPath: binaryPath), verbose: verbose)
defer { driver.quit() }

// The window is up once the bridge answers.
guard driver.waitForReport(timeout: 30, { _ in true }) != nil else {
    print("FAILED — the app did not answer on its test bridge")
    driver.quit()
    exit(1)
}

if only == nil || only == "interface" { runInterfaceTests(driver) }
if only == nil || only == "performance" { runPerformanceTests(driver) }

driver.quit()
print(failures == 0 ? "PASS — \(checks) checks" : "FAILED — \(failures) of \(checks) checks")
exit(failures == 0 ? 0 : 1)

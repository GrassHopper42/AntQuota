import Darwin
import Foundation

private let defaultEndpoint = "http://127.0.0.1:4318"

private func setEnvironment(_ name: String, _ value: String) {
    setenv(name, value, 1)
}

private func configureTelemetryEnvironment() {
    let endpoint = ProcessInfo.processInfo.environment["ANTQUOTA_OTLP_ENDPOINT"] ?? defaultEndpoint

    setEnvironment("CLAUDE_CODE_ENABLE_TELEMETRY", "1")
    setEnvironment("OTEL_METRICS_EXPORTER", "otlp")
    setEnvironment("OTEL_LOGS_EXPORTER", "otlp")
    setEnvironment("OTEL_EXPORTER_OTLP_PROTOCOL", "http/json")
    setEnvironment("OTEL_EXPORTER_OTLP_ENDPOINT", endpoint)
}

private func makeCStringArray(_ values: [String]) -> [UnsafeMutablePointer<CChar>?] {
    values.map { strdup($0) } + [nil]
}

private func freeCStringArray(_ values: [UnsafeMutablePointer<CChar>?]) {
    for value in values {
        free(value)
    }
}

private func printLaunchError(command: String) -> Never {
    let detail = String(cString: strerror(errno))
    fputs("antquota-claude: failed to launch \(command): \(detail)\n", stderr)
    fputs("Install Claude Code or set ANTQUOTA_CLAUDE_BIN to its executable path.\n", stderr)
    exit(127)
}

configureTelemetryEnvironment()

let command = ProcessInfo.processInfo.environment["ANTQUOTA_CLAUDE_BIN"] ?? "claude"
let passthroughArguments = CommandLine.arguments.dropFirst().drop { $0 == "--" }
let arguments = [command] + passthroughArguments
var argv = makeCStringArray(arguments)
defer {
    freeCStringArray(argv)
}

if command.contains("/") {
    execv(command, &argv)
} else {
    execvp(command, &argv)
}

printLaunchError(command: command)

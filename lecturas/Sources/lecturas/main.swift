import ArgumentParser
import Foundation
import LibretaCore
import LecturasCore

// Entry point of the `lecturas` CLI (macOS; tests, scripts and power users — docs/SPEC.md «CLI», docs/CORE_API.md).
// Errors: one JSON line {"error":{"code","message","hint"?}} on stderr; exit codes: 0 ok, 1 database/internal,
// 2 usage, 3 not found, 4 invalid input, 5 io, 6 conflict (nothing done), 7 partial (a batch where some file failed
// or was rejected), 130 interrupted (SIGINT: the batch is cancelled cleanly).

signal(SIGPIPE, SIG_IGN)
Interrupt.install()
if ErrorReporter.json { Console.quietSystemStderr() }

let arguments = AnnotateCommand.normalizedArguments(Array(CommandLine.arguments.dropFirst()))

var command: ParsableCommand
do {
    command = try LecturasCommand.parseAsRoot(arguments)
} catch {
    if LecturasCommand.exitCode(for: error) == .success {
        Console.out(LecturasCommand.fullMessage(for: error))
        exit(0)
    }
    ErrorReporter.reportUsage(LecturasCommand.message(for: error))
}

do {
    try command.run()
    exit(Interrupt.isSet ? 130 : 0)
} catch let error as LibretaError {
    if Interrupt.isSet && error.isCancellation { exit(130) }
    ErrorReporter.report(error)
} catch let error as ExitCode {
    exit(error.rawValue)
} catch let error as ValidationError {
    ErrorReporter.reportUsage(error.message)
} catch {
    if LecturasCommand.exitCode(for: error) == .success {
        Console.out(LecturasCommand.fullMessage(for: error))
        exit(0)
    }
    if String(reflecting: type(of: error)).hasPrefix("ArgumentParser.") {
        ErrorReporter.reportUsage(LecturasCommand.message(for: error))
    }
    ErrorReporter.report(LibretaError.wrap(error))
}

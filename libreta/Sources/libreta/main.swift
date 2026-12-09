import ArgumentParser
import Foundation
import LibretaCore

// Entry point of the `libreta` CLI (macOS; tests and power users — docs/CORE_API.md "CLI").
// Errors: one JSON line {"error":{"code","message","hint"?}} on stderr; exit codes: 0 ok, 1 database/internal,
// 2 usage, 3 not found, 4 invalid input, 5 io, 6 conflict (nothing done).

signal(SIGPIPE, SIG_IGN)

// Text boxes and cover labels in PNG/PDF output are laid out with CoreText (LibretaCore has no text engine).
TextBoxDrawers.standard = CoreTextBoxDrawer()

let arguments = Array(CommandLine.arguments.dropFirst())

var command: ParsableCommand
do {
    command = try LibretaCommand.parseAsRoot(arguments)
} catch {
    if LibretaCommand.exitCode(for: error) == .success {
        Console.out(LibretaCommand.fullMessage(for: error))
        exit(0)
    }
    ErrorReporter.reportUsage(LibretaCommand.message(for: error))
}

do {
    try command.run()
    exit(0)
} catch let error as LibretaError {
    ErrorReporter.report(error)
} catch let error as ExitCode {
    exit(error.rawValue)
} catch let error as ValidationError {
    ErrorReporter.reportUsage(error.message)
} catch {
    if LibretaCommand.exitCode(for: error) == .success {
        Console.out(LibretaCommand.fullMessage(for: error))
        exit(0)
    }
    if String(reflecting: type(of: error)).hasPrefix("ArgumentParser.") {
        ErrorReporter.reportUsage(LibretaCommand.message(for: error))
    }
    ErrorReporter.report(LibretaError.wrap(error))
}

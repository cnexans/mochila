import ArgumentParser
import Foundation
import LienzoCore

// Entry point of the `lienzo` CLI.
// Errors: JSON {"error":{"code","message","hint"}} on stderr, exit code by error code
// (2 usage/invalid, 3 not_found, 4 ambiguous, 5 readonly, 6 cycle, 7 conflict, 1 other).

signal(SIGPIPE, SIG_IGN)

let arguments = ArgumentRewriter.rewrite(Array(CommandLine.arguments.dropFirst()))

var command: ParsableCommand
do {
    command = try LienzoCommand.parseAsRoot(arguments)
} catch {
    let code = LienzoCommand.exitCode(for: error)
    if code == .success {
        // --help, --version, `lienzo help <cmd>`.
        Console.out(LienzoCommand.fullMessage(for: error))
        exit(0)
    }
    let message = LienzoCommand.message(for: error)
    let commandPath = ArgumentRewriter.commandPath(arguments).joined(separator: " ")
    ErrorReporter.reportUsage(message: message.isEmpty ? "invalid arguments" : message,
                              hint: "see: lienzo \(commandPath.isEmpty ? "" : commandPath + " ")--help")
}

do {
    try command.run()
    exit(0)
} catch let error as LienzoError {
    ErrorReporter.report(error)
} catch let error as ExitCode {
    exit(error.rawValue)
} catch let error as ValidationError {
    ErrorReporter.reportUsage(message: error.message, hint: nil)
} catch {
    if LienzoCommand.exitCode(for: error) == .success {
        // `--help` / `help <cmd>` (run as a help command) and command groups run without a subcommand.
        Console.out(LienzoCommand.fullMessage(for: error))
        exit(0)
    }
    if String(reflecting: type(of: error)).hasPrefix("ArgumentParser.") {
        ErrorReporter.reportUsage(message: LienzoCommand.message(for: error), hint: "see: lienzo --help")
    }
    ErrorReporter.report(LienzoError.wrap(error))
}

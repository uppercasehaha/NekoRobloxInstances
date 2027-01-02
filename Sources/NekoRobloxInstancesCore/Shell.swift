import Foundation

/// Runs system tools without a shell.
public enum Shell {
    @discardableResult
    public static func run(
        _ executable: String,
        _ arguments: [String],
        input: String? = nil,
        quiet: Bool = false,
        mergeStderr: Bool = false
    ) throws -> String {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        let stdinPipe: Pipe? = input == nil ? nil : Pipe()

        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = stdout
        process.standardError = mergeStderr ? stdout : stderr
        if let stdinPipe {
            process.standardInput = stdinPipe
        }

        do {
            try process.run()
        } catch {
            throw AppError.message("Failed to run \(executable): \(error.localizedDescription)")
        }

        // Feed secrets such as keychain passwords over stdin instead of argv,
        // where same-user process listings could observe them.
        if let input, let stdinPipe {
            try? stdinPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? stdinPipe.fileHandleForWriting.close()
        }

        // Drain both pipes while the child is running. Waiting for exit first
        // would deadlock when the child writes more than the pipe buffer.
        let reads = DispatchGroup()
        let outputLock = NSLock()
        var outData = Data()
        var errData = Data()

        func drain(_ handle: FileHandle, mergeInto output: Bool) {
            reads.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let data = handle.readDataToEndOfFile()
                outputLock.lock()
                if output {
                    outData = data
                } else {
                    errData = data
                }
                outputLock.unlock()
                reads.leave()
            }
        }

        drain(stdout.fileHandleForReading, mergeInto: true)
        if !mergeStderr {
            drain(stderr.fileHandleForReading, mergeInto: false)
        }
        process.waitUntilExit()
        reads.wait()

        outputLock.lock()
        let capturedOut = outData
        let capturedErr = errData
        outputLock.unlock()

        let out = String(decoding: capturedOut, as: UTF8.self)
        let err = String(decoding: capturedErr, as: UTF8.self)

        if process.terminationStatus != 0 {
            let detail = (mergeStderr ? out : err).trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppError.message(
                "\(URL(fileURLWithPath: executable).lastPathComponent) failed" +
                (detail.isEmpty ? "" : ": \(detail)")
            )
        }

        if !quiet && !mergeStderr && !err.isEmpty {
            FileHandle.standardError.write(errData)
        }

        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

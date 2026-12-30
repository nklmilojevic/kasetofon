import Foundation

struct SubprocessResult: Sendable {
    var status: Int32
    var output: String
}

func runSubprocess(_ executable: URL, _ arguments: [String], stdin: String? = nil) async throws -> SubprocessResult {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    let input = Pipe()
    process.standardInput = stdin == nil ? FileHandle.nullDevice : input

    let statusTask = Task<Int32, Error> {
        try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
                try? output.fileHandleForWriting.close()
                if let stdin {
                    try? input.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
                    try? input.fileHandleForWriting.close()
                }
            } catch {
                process.terminationHandler = nil
                try? output.fileHandleForWriting.close()
                try? input.fileHandleForWriting.close()
                continuation.resume(throwing: error)
            }
        }
    }

    let data: Data = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            let read = (try? output.fileHandleForReading.readToEnd()) ?? Data()
            try? output.fileHandleForReading.close()
            continuation.resume(returning: read)
        }
    }
    let status = try await statusTask.value
    return SubprocessResult(status: status, output: String(decoding: data, as: UTF8.self))
}

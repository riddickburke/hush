import Foundation

struct ShellResult {
    var status: Int32
    var stdout: String
    var stderr: String
    var ok: Bool { status == 0 }
}

enum Shell {
    /// Directories to prepend to PATH for anything we spawn.
    ///
    /// An app launched from Finder inherits a bare PATH, so Homebrew's ffmpeg is
    /// invisible to it. cleanvid shells out to `ffmpeg` by bare name, which means
    /// this has to be right or every job fails with a confusing error.
    static func searchPath(extra: [String] = []) -> String {
        var dirs = extra
        dirs += ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin",
                 "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        return dirs.filter { seen.insert($0).inserted }.joined(separator: ":")
    }

    static func environment(extraPath: [String] = [], overrides: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath(extra: extraPath)
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        env["LC_ALL"] = env["LC_ALL"] ?? "en_US.UTF-8"
        for (k, v) in overrides { env[k] = v }
        return env
    }

    /// Blocking run, for short-lived probes. Never call from the main thread.
    static func run(_ executable: String, _ arguments: [String],
                    extraPath: [String] = [], timeout: TimeInterval = 60) -> ShellResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = environment(extraPath: extraPath)

        let outPipe = Pipe(), errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return ShellResult(status: -1, stdout: "", stderr: "could not launch \(executable): \(error.localizedDescription)")
        }

        // Read both pipes concurrently; a full pipe buffer on either one would
        // otherwise deadlock a waitUntilExit().
        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let deadline = Date().addingTimeInterval(timeout)
        while proc.isRunning && Date() < deadline {
            usleep(20_000)
        }
        if proc.isRunning {
            proc.terminate()
            return ShellResult(status: -2, stdout: "", stderr: "timed out after \(Int(timeout))s")
        }
        proc.waitUntilExit()
        _ = group.wait(timeout: .now() + 5)

        return ShellResult(
            status: proc.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }

    /// Streaming run. `onLine` is called on the main queue for each line of
    /// combined stdout/stderr; `onExit` once, with the status.
    @discardableResult
    static func stream(_ executable: String, _ arguments: [String],
                       extraPath: [String] = [],
                       onLine: @escaping (String) -> Void,
                       onExit: @escaping (Int32) -> Void) -> Process? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = environment(extraPath: extraPath)

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        var buffer = Data()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0a) {
                let lineData = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                if let line = String(data: lineData, encoding: .utf8) {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        DispatchQueue.main.async { onLine(trimmed) }
                    }
                }
            }
        }

        proc.terminationHandler = { p in
            pipe.fileHandleForReading.readabilityHandler = nil
            let rest = pipe.fileHandleForReading.availableData
            if !rest.isEmpty { buffer.append(rest) }
            if let tail = String(data: buffer, encoding: .utf8) {
                for line in tail.split(separator: "\n") {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        DispatchQueue.main.async { onLine(trimmed) }
                    }
                }
            }
            DispatchQueue.main.async { onExit(p.terminationStatus) }
        }

        do {
            try proc.run()
        } catch {
            DispatchQueue.main.async {
                onLine("could not launch \(executable): \(error.localizedDescription)")
                onExit(-1)
            }
            return nil
        }
        return proc
    }
}

import Foundation

struct CommandResult {
    let status: Int32
    let output: String
}

final class ADBService: @unchecked Sendable {
    static let shared = ADBService()

    let adbPath: String
    private var activeProcess: Process?
    private let lock = NSLock()

    private init() {
        let candidates = [
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "/usr/bin/adb",
            NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb"
        ]
        self.adbPath = candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "adb"
    }

    var isADBAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: adbPath)
    }

    @discardableResult
    func run(_ args: [String]) async -> CommandResult {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: adbPath)
            process.arguments = args

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let out = String(data: data, encoding: .utf8) ?? ""
                continuation.resume(returning: CommandResult(status: process.terminationStatus, output: out))
            } catch {
                continuation.resume(returning: CommandResult(status: -1, output: error.localizedDescription))
            }
        }
    }

    func discoverDevices() async -> [ADBDevice] {
        let res = await run(["devices", "-l"])
        var devices: [ADBDevice] = []
        var seenModels = Set<String>()

        for line in res.output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("List of devices") || trimmed.hasPrefix("*") {
                continue
            }
            let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2, parts[1] == "device" else { continue }
            let serial = String(parts[0])
            let model = parts.first(where: { $0.hasPrefix("model:") })
                .map { String($0.dropFirst("model:".count)) } ?? "Android Device"

            // Avoid listing duplicate mDNS transport if IP:port is already listed
            let isMDNSAlias = serial.contains("._adb-tls-connect._tcp")
            let isIP = serial.contains(":") && !isMDNSAlias
            let type = (isIP || isMDNSAlias) ? "Wi-Fi" : "USB"

            if isMDNSAlias && seenModels.contains(model + "-wifi") {
                continue
            }
            if isIP {
                seenModels.insert(model + "-wifi")
            }

            devices.append(ADBDevice(id: serial, model: model, connectionType: type))
        }
        return devices
    }

    func discoverMDNS() async -> [MDNSService] {
        let res = await run(["mdns", "services"])
        var services: [MDNSService] = []
        for line in res.output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("List of") { continue }
            let cols = trimmed.split(whereSeparator: { $0 == "\t" || $0 == " " })
            guard cols.count >= 3 else { continue }
            let name = String(cols[0])
            let rawType = String(cols[1])
            let addr = String(cols[2])
            let kind = rawType.contains("pairing") ? "pairing" : "connect"
            services.append(MDNSService(name: name, type: kind, address: addr))
        }
        return services
    }

    func pair(address: String, code: String) async -> CommandResult {
        await run(["pair", address.trimmingCharacters(in: .whitespaces), code.trimmingCharacters(in: .whitespaces)])
    }

    func connect(address: String) async -> CommandResult {
        await run(["connect", address.trimmingCharacters(in: .whitespaces)])
    }

    func disconnect(address: String) async -> CommandResult {
        await run(["disconnect", address.trimmingCharacters(in: .whitespaces)])
    }

    func fetchStorageInfo(serial: String) async -> StorageInfo? {
        let ls = await run(["-s", serial, "shell", "ls -1 /storage/ | grep -vE '^(emulated|self)$'"])
        let cards = ls.output
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard let card = cards.first else { return nil }
        let sdRoot = "/storage/\(card)"
        let romsCheck = await run(["-s", serial, "shell", "ls -d '\(sdRoot)/ROMs' '\(sdRoot)/ROMS' 2>/dev/null | head -n 1"])
        let romsPath = romsCheck.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedROMs = romsPath.isEmpty ? "\(sdRoot)/ROMs" : romsPath

        let df = await run(["-s", serial, "shell", "df -h '\(sdRoot)' | tail -n 1"])
        let cols = df.output
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .map(String.init)

        let total = cols.count >= 2 ? cols[1] : "?"
        let used = cols.count >= 3 ? cols[2] : "?"
        let free = cols.count >= 4 ? cols[3] : "?"
        let pct = cols.count >= 5 ? cols[4] : "?"

        return StorageInfo(sdRoot: sdRoot, romsPath: resolvedROMs, used: used, free: free, total: total, usedPercent: pct)
    }

    func listSystemFolders(serial: String, romsPath: String) async -> [String] {
        let res = await run(["-s", serial, "shell", "ls -1 '\(romsPath)' 2>/dev/null"])
        let existing = Set(
            res.output
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !$0.hasPrefix(".") }
        )

        var merged = SystemCatalog.commonSystems.filter { base in
            let top = String(base.split(separator: "/").first ?? "")
            return existing.contains(top) || existing.isEmpty
        }

        for item in existing.sorted() {
            if !merged.contains(item) {
                merged.append(item)
            }
        }
        return merged.isEmpty ? SystemCatalog.commonSystems : merged
    }

    func listRemoteFiles(serial: String, dirPath: String) async -> [String] {
        let safe = dirPath.replacingOccurrences(of: "'", with: "'\\''")
        let res = await run(["-s", serial, "shell", "ls -1A '\(safe)' 2>/dev/null | grep -vE '^(\\._|\\.DS_Store$)' | head -n 300"])
        return res.output
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    func cleanMacJunk(serial: String, dirPath: String) async -> Int {
        let safe = dirPath.replacingOccurrences(of: "'", with: "'\\''")
        let cmd = """
        count=$(find '\(safe)' -maxdepth 2 -type f \\( -name '._*' -o -name '.DS_Store' \\) 2>/dev/null | wc -l);
        find '\(safe)' -maxdepth 2 -type f \\( -name '._*' -o -name '.DS_Store' \\) -print0 2>/dev/null | xargs -0 -P 4 -n 100 rm -f 2>/dev/null;
        echo "$count"
        """
        let res = await run(["-s", serial, "shell", cmd])
        return Int(res.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    func launchESDE(serial: String) async -> CommandResult {
        await run(["-s", serial, "shell", "monkey -p org.es_de.frontend -c android.intent.category.LAUNCHER 1"])
    }

    func cancelActiveTransfer() {
        lock.lock()
        activeProcess?.terminate()
        activeProcess = nil
        lock.unlock()
    }

    func getRemoteFileSize(serial: String, remoteFilePath: String) async -> Int64? {
        let safe = remoteFilePath.replacingOccurrences(of: "'", with: "'\\''")
        let res = await run(["-s", serial, "shell", "stat -c%s '\(safe)' 2>/dev/null"])
        let raw = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return Int64(raw)
    }

    func pushFile(
        serial: String,
        localURL: URL,
        expectedBytes: Int64,
        remoteDir: String,
        remoteFilePath: String,
        onProgress: @escaping @Sendable (Double, Int64?) -> Void
    ) async -> CommandResult {
        let safeDir = remoteDir.replacingOccurrences(of: "'", with: "'\\''")
        _ = await run(["-s", serial, "shell", "mkdir -p '\(safeDir)'"])

        // Poll remote file size in parallel so progress ALWAYS updates smoothly
        // even when adb push -p buffers its carriage-return output (non-TTY pipe).
        let pollTask = Task.detached { [weak self] in
            guard let self, expectedBytes > 0 else { return }
            var bestPct: Double = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 800_000_000)
                if Task.isCancelled { break }
                if let remoteBytes = await self.getRemoteFileSize(serial: serial, remoteFilePath: remoteFilePath) {
                    let pct = min(max(Double(remoteBytes) / Double(expectedBytes), 0.0), 0.99)
                    if pct >= bestPct {
                        bestPct = pct
                        onProgress(pct, remoteBytes)
                    }
                }
            }
        }

        let result: CommandResult = await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: adbPath)
            process.arguments = ["-s", serial, "push", "-p", localURL.path, remoteFilePath]

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            let outputBox = OutputBox()
            let handle = pipe.fileHandleForReading
            handle.readabilityHandler = { fh in
                let chunk = fh.availableData
                if chunk.isEmpty { return }
                if let str = String(data: chunk, encoding: .utf8) {
                    outputBox.append(str)
                    if let pct = Self.parseProgress(from: str) {
                        onProgress(pct, expectedBytes > 0 ? Int64(Double(expectedBytes) * pct) : nil)
                    }
                }
            }

            lock.lock()
            self.activeProcess = process
            lock.unlock()

            do {
                try process.run()
                process.waitUntilExit()
                handle.readabilityHandler = nil
                let rem = handle.readDataToEndOfFile()
                if let str = String(data: rem, encoding: .utf8), !str.isEmpty {
                    outputBox.append(str)
                }

                lock.lock()
                if self.activeProcess === process {
                    self.activeProcess = nil
                }
                lock.unlock()

                continuation.resume(returning: CommandResult(status: process.terminationStatus, output: outputBox.value))
            } catch {
                handle.readabilityHandler = nil
                lock.lock()
                self.activeProcess = nil
                lock.unlock()
                continuation.resume(returning: CommandResult(status: -1, output: error.localizedDescription))
            }
        }

        pollTask.cancel()
        if result.status == 0 {
            onProgress(1.0, expectedBytes > 0 ? expectedBytes : nil)
        }
        return result
    }

    private static func parseProgress(from text: String) -> Double? {
        // Match last occurrence of [ NN%] or NN%
        let pattern = #"\[\s*(\d{1,3})%\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: range)
        guard let last = matches.last,
              let r = Range(last.range(at: 1), in: text),
              let val = Double(text[r]) else { return nil }
        return min(max(val / 100.0, 0.0), 1.0)
    }
}

private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""

    func append(_ s: String) {
        lock.lock()
        buffer += s
        lock.unlock()
    }

    var value: String {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}

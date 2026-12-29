import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var devices: [ADBDevice] = []
    @Published var mdnsServices: [MDNSService] = []
    @Published var selectedDeviceID: String = ""
    @Published var manualAddress: String = UserDefaults.standard.string(forKey: "lastAddress") ?? ""
    @Published var pairAddress: String = ""
    @Published var pairCode: String = ""

    @Published var storageInfo: StorageInfo?
    @Published var systemFolders: [String] = SystemCatalog.commonSystems
    @Published var selectedSystem: String = ""
    @Published var customSubfolder: String = ""
    @Published var autoDetectSystem: Bool = true

    @Published var queue: [QueuedROM] = []
    @Published var isTransferring: Bool = false
    @Published var isBusy: Bool = false
    @Published var statusMessage: String = "Ready"
    @Published var logs: [String] = []
    @Published var showPairSheet: Bool = false
    @Published var showRemoteBrowser: Bool = false
    @Published var showLogs: Bool = false
    @Published var isDropTargeted: Bool = false
    @Published var currentTransferredBytes: Int64 = 0
    @Published var currentSpeedMBps: Double = 0
    @Published var currentETAString: String = ""
    @Published var remoteFiles: [String] = []
    @Published var duplicatePrompt: DuplicatePrompt?

    enum DuplicateAction {
        case skip
        case skipAllIdentical
        case overwrite
    }

    struct DuplicatePrompt: Identifiable {
        let id = UUID()
        let fileName: String
        let targetSystem: String
        let localSize: Int64
        let remoteSize: Int64
        let identical: Bool
        let checkNote: String
    }

    private let adb = ADBService.shared
    private var cancelRequested = false
    private var duplicateContinuation: CheckedContinuation<DuplicateAction, Never>?
    private var skipAllIdenticalForRun = false

    var selectedDevice: ADBDevice? {
        devices.first(where: { $0.id == selectedDeviceID }) ?? devices.first
    }

    var effectiveTargetFolder: String {
        guard !selectedSystem.isEmpty else { return "" }
        let sub = customSubfolder.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
        if sub.isEmpty { return selectedSystem }
        return "\(selectedSystem)/\(sub)"
    }

    var hasUnassignedQueuedItems: Bool {
        queue.contains {
            if case .queued = $0.status { return $0.targetSystem.isEmpty }
            return false
        }
    }

    var totalQueuedBytes: Int64 {
        queue.filter {
            if case .queued = $0.status { return true }
            return false
        }.reduce(0) { $0 + $1.sizeBytes }
    }

    var queuedCount: Int {
        queue.filter {
            if case .queued = $0.status { return true }
            return false
        }.count
    }

    var failedCount: Int {
        queue.filter {
            if case .failed = $0.status { return true }
            return false
        }.count
    }

    func log(_ message: String) {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        let line = "[\(fmt.string(from: Date()))] \(message)"
        logs.append(line)
        if logs.count > 200 {
            logs.removeFirst(logs.count - 200)
        }
    }

    func refreshAll() async {
        guard adb.isADBAvailable else {
            statusMessage = "adb not found. Install via: brew install android-platform-tools"
            log("Error: adb binary not found at \(adb.adbPath)")
            return
        }

        isBusy = true
        defer { isBusy = false }

        let foundDevices = await adb.discoverDevices()
        let foundMDNS = await adb.discoverMDNS()

        devices = foundDevices
        mdnsServices = foundMDNS

        if let firstConnect = foundMDNS.first(where: { $0.type == "connect" }) {
            if manualAddress.isEmpty || !foundDevices.contains(where: { $0.id == manualAddress }) {
                manualAddress = firstConnect.address
            }
            // Auto-connect to already-paired mDNS device if none is currently attached
            if foundDevices.isEmpty {
                let connRes = await adb.connect(address: firstConnect.address)
                let connOut = connRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
                if connOut.lowercased().contains("connected to") || connOut.lowercased().contains("already connected") {
                    log("Auto-connected to \(firstConnect.address)")
                    UserDefaults.standard.set(firstConnect.address, forKey: "lastAddress")
                    let updated = await adb.discoverDevices()
                    devices = updated
                    selectedDeviceID = updated.first?.id ?? ""
                    if let dev = selectedDevice {
                        statusMessage = "Connected to \(dev.displayName)"
                        await loadStorageAndSystems(serial: dev.id)
                        return
                    }
                }
            }
        }
        if let firstPair = foundMDNS.first(where: { $0.type == "pairing" }), pairAddress.isEmpty {
            pairAddress = firstPair.address
        }

        if selectedDeviceID.isEmpty || !foundDevices.contains(where: { $0.id == selectedDeviceID }) {
            selectedDeviceID = foundDevices.first?.id ?? ""
        }

        if let dev = selectedDevice {
            statusMessage = "Connected to \(dev.displayName)"
            await loadStorageAndSystems(serial: dev.id)
        } else {
            storageInfo = nil
            statusMessage = foundMDNS.isEmpty
                ? "No Retroid connected. Plug in USB or enable Wireless debugging."
                : "Found Wi-Fi device — click Connect (or Pair if first time)."
        }
    }

    func loadStorageAndSystems(serial: String) async {
        if let info = await adb.fetchStorageInfo(serial: serial) {
            storageInfo = info
            systemFolders = await adb.listSystemFolders(serial: serial, romsPath: info.romsPath)
            if !selectedSystem.isEmpty && !systemFolders.contains(selectedSystem) {
                selectedSystem = ""
            }
            log("SD card detected: \(info.sdRoot) (\(info.free) free / \(info.total))")
        } else {
            storageInfo = nil
            log("No external SD card found on \(serial)")
        }
    }

    func connectManual() async {
        let addr = manualAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !addr.isEmpty else { return }
        isBusy = true
        defer { isBusy = false }

        log("Connecting to \(addr)…")
        let res = await adb.connect(address: addr)
        let out = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
        log(out.isEmpty ? "adb connect finished" : out)

        if out.lowercased().contains("connected to") || out.lowercased().contains("already connected") {
            UserDefaults.standard.set(addr, forKey: "lastAddress")
            await refreshAll()
        } else {
            statusMessage = "Connection failed — you may need to Pair first."
        }
    }

    func pairDevice() async {
        let addr = pairAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = pairCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !addr.isEmpty, !code.isEmpty else { return }

        isBusy = true
        defer { isBusy = false }

        log("Pairing with \(addr)…")
        let res = await adb.pair(address: addr, code: code)
        let out = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
        log(out)

        if out.lowercased().contains("successfully paired") {
            showPairSheet = false
            pairCode = ""
            statusMessage = "Paired! Connecting…"
            await refreshAll()
            if selectedDevice == nil && !manualAddress.isEmpty {
                await connectManual()
            }
        } else {
            statusMessage = "Pairing failed: check IP:port and 6-digit code."
        }
    }

    func addURLs(_ urls: [URL]) {
        let fm = FileManager.default
        var added = 0
        var skippedJunk = 0

        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }

            if isDir.boolValue {
                let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                    options: []
                )
                let basePath = url.deletingLastPathComponent().path
                while let item = enumerator?.nextObject() as? URL {
                    let vals = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard vals?.isRegularFile == true else { continue }
                    if SystemCatalog.isMacJunk(item) {
                        skippedJunk += 1
                        continue
                    }
                    let rel = item.path.replacingOccurrences(of: basePath + "/", with: "")
                    let size = Int64(vals?.fileSize ?? 0)
                    let target = autoDetectSystem ? SystemCatalog.guessSystem(for: item, fallback: effectiveTargetFolder) : effectiveTargetFolder
                    queue.append(QueuedROM(url: item, relativePath: rel, sizeBytes: size, targetSystem: target))
                    added += 1
                }
            } else {
                if SystemCatalog.isMacJunk(url) {
                    skippedJunk += 1
                    continue
                }
                let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                let target = autoDetectSystem ? SystemCatalog.guessSystem(for: url, fallback: effectiveTargetFolder) : effectiveTargetFolder
                queue.append(QueuedROM(url: url, relativePath: url.lastPathComponent, sizeBytes: size, targetSystem: target))
                added += 1
            }
        }

        if added > 0 {
            log("Queued \(added) file(s)" + (skippedJunk > 0 ? " (skipped \(skippedJunk) macOS junk file(s))" : ""))
            statusMessage = "Queued \(added) file(s) — ready to push."
        } else if skippedJunk > 0 {
            statusMessage = "Skipped \(skippedJunk) macOS junk file(s) (._* / .DS_Store)."
        }
    }

    func autoAssignUnassignedQueued() {
        let target = effectiveTargetFolder
        guard !target.isEmpty else { return }
        var updated = 0
        for i in queue.indices {
            if case .queued = queue[i].status, queue[i].targetSystem.isEmpty {
                queue[i].targetSystem = target
                updated += 1
            }
        }
        if updated > 0 {
            statusMessage = "Assigned \(updated) queued file(s) → ROMs/\(target)/"
        }
    }

    func applySelectedSystemToQueued() {
        let target = effectiveTargetFolder
        guard !target.isEmpty else {
            statusMessage = "Pick a Target System first."
            return
        }
        for i in queue.indices {
            if case .queued = queue[i].status {
                queue[i].targetSystem = target
            }
        }
        statusMessage = "Set all queued files to \(target)."
    }

    func retryFailed() async {
        var count = 0
        for i in queue.indices {
            if case .failed = queue[i].status {
                queue[i].status = .queued
                count += 1
            }
        }
        guard count > 0 else { return }
        log("Re-queued \(count) failed file(s) for retry.")
        if !isTransferring {
            if selectedDevice == nil {
                await refreshAll()
            }
            if selectedDevice != nil {
                await startTransfer()
            } else {
                statusMessage = "Re-queued \(count) file(s) — reconnect Retroid and click Push."
            }
        } else {
            statusMessage = "Re-queued \(count) failed file(s)."
        }
    }

    func retryItem(_ id: UUID) async {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        queue[i].status = .queued
        log("Re-queued \(queue[i].fileName) for retry.")
        if !isTransferring {
            if selectedDevice == nil {
                await refreshAll()
            }
            if selectedDevice != nil {
                await startTransfer()
            } else {
                statusMessage = "Re-queued \(queue[i].fileName) — reconnect Retroid and click Push."
            }
        }
    }

    func removeItem(_ id: UUID) {
        queue.removeAll { $0.id == id }
    }

    func clearCompleted() {
        queue.removeAll {
            switch $0.status {
            case .done, .skipped: return true
            default: return false
            }
        }
    }

    func clearAll() {
        guard !isTransferring else { return }
        if hasUnassignedQueuedItems {
            statusMessage = "Select a Target System (and click Apply to Queued) before pushing."
            return
        }
        queue.removeAll()
        statusMessage = "Queue cleared."
    }

    func startTransfer() async {
        guard let dev = selectedDevice else {
            statusMessage = "Connect your Retroid first!"
            return
        }
        guard let storage = storageInfo else {
            statusMessage = "No SD card detected on device."
            return
        }
        guard !isTransferring else { return }
        if hasUnassignedQueuedItems {
            statusMessage = "Select a Target System (and click Apply to Queued) before pushing."
            return
        }

        isTransferring = true
        cancelRequested = false
        skipAllIdenticalForRun = false
        defer {
            isTransferring = false
            cancelRequested = false
            skipAllIdenticalForRun = false
            duplicatePrompt = nil
        }

        var doneCount = 0
        var failCount = 0

        // Continuously pull the next queued item so files added mid-transfer are picked up automatically!
        while !cancelRequested {
            guard let idx = queue.firstIndex(where: {
                if case .queued = $0.status { return true }
                return false
            }) else {
                break
            }

            let item = queue[idx]
            let remoteFull = "\(storage.romsPath)/\(item.targetSystem)/\(item.relativePath)"
            let remoteDir = (remoteFull as NSString).deletingLastPathComponent

            // Pre-flight duplicate check (size + SHA-256)
            statusMessage = "Checking if \(item.fileName) already exists…"
            let cmp = await adb.compareWithRemote(
                serial: dev.id,
                localURL: item.url,
                localSize: item.sizeBytes,
                remoteFilePath: remoteFull
            )
            if cmp.exists {
                let action: DuplicateAction
                if cmp.identical && skipAllIdenticalForRun {
                    action = .skip
                } else {
                    action = await askDuplicateAction(
                        DuplicatePrompt(
                            fileName: item.fileName,
                            targetSystem: item.targetSystem,
                            localSize: item.sizeBytes,
                            remoteSize: cmp.remoteSize,
                            identical: cmp.identical,
                            checkNote: cmp.checkNote
                        )
                    )
                }
                if action == .skipAllIdentical {
                    skipAllIdenticalForRun = true
                }
                if action == .skip || action == .skipAllIdentical {
                    queue[idx].status = .skipped(cmp.identical ? "Identical" : "Exists")
                    log("Skipped: \(item.fileName) (\(cmp.checkNote))")
                    continue
                }
                log("Overwriting: \(item.fileName) (\(cmp.checkNote))")
            }

            currentTransferredBytes = 0
            currentSpeedMBps = 0
            currentETAString = ""
            let itemStart = Date()
            queue[idx].status = .transferring(0.0)
            statusMessage = "Copying \(item.fileName) → \(item.targetSystem)…"
            log("Pushing \(item.fileName) (\(item.formattedSize)) → \(remoteFull)")

            let itemID = item.id
            let res = await adb.pushFile(
                serial: dev.id,
                localURL: item.url,
                expectedBytes: item.sizeBytes,
                remoteDir: remoteDir,
                remoteFilePath: remoteFull
            ) { [weak self] pct, bytes in
                Task { @MainActor in
                    guard let self,
                          let i = self.queue.firstIndex(where: { $0.id == itemID }),
                          case .transferring = self.queue[i].status else { return }
                    self.queue[i].status = .transferring(pct)
                    let pctStr = String(format: "%.0f%%", pct * 100)
                    let elapsed = Date().timeIntervalSince(itemStart)
                    if let bytes, bytes > 0 {
                        self.currentTransferredBytes = bytes
                        let doneStr = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                        if elapsed >= 1.5 {
                            let bps = Double(bytes) / elapsed
                            let mbps = bps / (1024 * 1024)
                            let remainingBytes = max(Double(item.sizeBytes - bytes), 0)
                            let etaSecs = bps > 0 ? remainingBytes / bps : 0
                            let etaText = Self.formatETA(etaSecs)
                            self.currentSpeedMBps = mbps
                            self.currentETAString = etaText
                            self.statusMessage = String(format: "Copying %@ — %@ / %@ (%@) · %.1f MB/s · %@", item.fileName, doneStr, item.formattedSize, pctStr, mbps, etaText)
                        } else {
                            self.statusMessage = "Copying \(item.fileName) — \(doneStr) / \(item.formattedSize) (\(pctStr))"
                        }
                    } else {
                        self.statusMessage = "Copying \(item.fileName) — \(pctStr)"
                    }
                }
            }

            guard let finalIdx = queue.firstIndex(where: { $0.id == itemID }) else { continue }
            if res.status == 0 {
                queue[finalIdx].status = .done
                doneCount += 1
                log("Done: \(item.fileName)")
            } else if cancelRequested {
                queue[finalIdx].status = .queued
            } else {
                let err = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    .split(separator: "\n").last.map(String.init) ?? "Unknown error"
                queue[finalIdx].status = .failed(err)
                failCount += 1
                log("Failed: \(item.fileName) — \(err)")
            }
        }

        if !cancelRequested {
            statusMessage = "Finished: \(doneCount) copied" + (failCount > 0 ? ", \(failCount) failed" : "!")
        }
        await loadStorageAndSystems(serial: dev.id)
    }

    private static func formatETA(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total <= 1 { return "almost done" }
        if total < 60 { return "~\(total)s left" }
        let m = total / 60
        let s = total % 60
        if m < 60 { return s > 0 ? "~\(m)m \(s)s left" : "~\(m)m left" }
        let h = m / 60
        let remM = m % 60
        return "~\(h)h \(remM)m left"
    }

    private func askDuplicateAction(_ prompt: DuplicatePrompt) async -> DuplicateAction {
        await withCheckedContinuation { continuation in
            self.duplicateContinuation = continuation
            self.duplicatePrompt = prompt
        }
    }

    func resolveDuplicatePrompt(_ action: DuplicateAction) {
        let cont = duplicateContinuation
        duplicateContinuation = nil
        duplicatePrompt = nil
        cont?.resume(returning: action)
    }

    func cancelTransfer() {
        cancelRequested = true
        adb.cancelActiveTransfer()
    }

    func cleanJunkInSelectedSystem() async {
        guard let dev = selectedDevice, let storage = storageInfo else { return }
        guard !effectiveTargetFolder.isEmpty else {
            statusMessage = "Select a Target System first."
            return
        }
        isBusy = true
        defer { isBusy = false }
        let path = "\(storage.romsPath)/\(effectiveTargetFolder)"
        statusMessage = "Cleaning ._* files in \(effectiveTargetFolder)…"
        log("Cleaning macOS junk in \(path)…")
        let count = await adb.cleanMacJunk(serial: dev.id, dirPath: path)
        log("Removed \(count) macOS junk file(s) from \(effectiveTargetFolder)")
        statusMessage = count > 0 ? "Cleaned \(count) macOS junk file(s)!" : "No ._* junk found in \(effectiveTargetFolder)."
        await loadStorageAndSystems(serial: dev.id)
    }

    func launchESDE() async {
        guard let dev = selectedDevice else { return }
        log("Launching ES-DE on \(dev.displayName)…")
        let res = await adb.launchESDE(serial: dev.id)
        statusMessage = res.status == 0 ? "Launched ES-DE on Retroid!" : "Failed to launch ES-DE."
    }

    func openRemoteBrowser() async {
        guard let dev = selectedDevice, let storage = storageInfo else { return }
        guard !effectiveTargetFolder.isEmpty else {
            statusMessage = "Select a Target System first."
            return
        }
        isBusy = true
        let path = "\(storage.romsPath)/\(effectiveTargetFolder)"
        remoteFiles = await adb.listRemoteFiles(serial: dev.id, dirPath: path)
        isBusy = false
        showRemoteBrowser = true
    }
}

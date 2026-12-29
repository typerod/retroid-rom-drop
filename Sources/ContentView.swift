import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var state = AppState()

    var body: some View {
        VStack(spacing: 0) {
            connectionHeader
            Divider()
            destinationBar
            Divider()
            queueArea
            if state.showLogs {
                Divider()
                logDrawer
            }
            Divider()
            footerBar
        }
        .frame(minWidth: 780, minHeight: 540)
        .task {
            await state.refreshAll()
        }
        .sheet(isPresented: $state.showPairSheet) {
            PairSheet(state: state)
        }
        .sheet(isPresented: $state.showRemoteBrowser) {
            RemoteBrowserSheet(state: state)
        }
        .sheet(item: $state.duplicatePrompt) { prompt in
            DuplicateConfirmSheet(prompt: prompt, state: state)
        }
    }

    // MARK: - Header
    private var connectionHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Circle()
                    .fill(state.selectedDevice != nil ? Color.green : Color.orange)
                    .frame(width: 10, height: 10)

                if let dev = state.selectedDevice {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(dev.displayName)
                            .font(.headline)
                        Text(dev.id)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Retroid Not Connected")
                            .font(.headline)
                        Text("USB debugging or Wireless debugging")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if let storage = state.storageInfo {
                    HStack(spacing: 6) {
                        Image(systemName: "sdcard.fill")
                            .foregroundStyle(.blue)
                        Text("\(storage.free) free / \(storage.total)")
                            .font(.callout.monospacedDigit())
                        Text("(\(storage.usedPercent))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                }

                Button {
                    state.showPairSheet = true
                } label: {
                    Label("Pair Wi-Fi", systemImage: "wifi")
                }

                Button {
                    Task { await state.refreshAll() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(state.isBusy || state.isTransferring)
            }

            HStack(spacing: 8) {
                Text("Local IP:Port")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField("192.168.x.x:port", text: $state.manualAddress)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 190)
                    .onSubmit {
                        Task { await state.connectManual() }
                    }

                Button("Connect") {
                    Task { await state.connectManual() }
                }
                .disabled(state.manualAddress.trimmingCharacters(in: .whitespaces).isEmpty || state.isBusy)

                if state.devices.count > 1 {
                    Picker("Device", selection: $state.selectedDeviceID) {
                        ForEach(state.devices) { dev in
                            Text("\(dev.displayName) — \(dev.id)").tag(dev.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }

                Spacer()

                Button {
                    Task { await state.openRemoteBrowser() }
                } label: {
                    Label("Browse", systemImage: "folder")
                }
                .disabled(state.selectedDevice == nil || state.storageInfo == nil || state.effectiveTargetFolder.isEmpty)

                Button {
                    Task { await state.cleanJunkInSelectedSystem() }
                } label: {
                    Label("Clean ._*", systemImage: "sparkles")
                }
                .disabled(state.selectedDevice == nil || state.storageInfo == nil || state.effectiveTargetFolder.isEmpty || state.isBusy)

                Button {
                    Task { await state.launchESDE() }
                } label: {
                    Label("Open ES-DE", systemImage: "gamecontroller.fill")
                }
                .disabled(state.selectedDevice == nil)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(NSColor.windowBackgroundColor))
    }

    // MARK: - Destination Bar
    private var destinationBar: some View {
        HStack(spacing: 12) {
            Text("Target System:")
                .font(.subheadline.weight(.medium))

            Picker("System", selection: $state.selectedSystem) {
                Text("— Select a system —").tag("")
                ForEach(state.systemFolders, id: \.self) { folder in
                    Text(SystemCatalog.displayLabel(for: folder)).tag(folder)
                }
            }
            .labelsHidden()
            .frame(width: 260)
            .onChange(of: state.selectedSystem) { _ in
                state.autoAssignUnassignedQueued()
            }

            TextField("Optional subfolder", text: $state.customSubfolder)
                .textFieldStyle(.roundedBorder)
                .frame(width: 145)

            Toggle("Auto-detect by extension", isOn: $state.autoDetectSystem)
                .toggleStyle(.checkbox)

            Spacer()

            if !state.queue.isEmpty {
                Button("Apply to Queued") {
                    state.applySelectedSystemToQueued()
                }
                .font(.caption)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(NSColor.controlBackgroundColor))
    }

    // MARK: - Drop Zone & Queue
    private var queueArea: some View {
        ZStack {
            if state.queue.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(state.isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.6))

                    Text("Drop ROM files or folders here")
                        .font(.title3.weight(.semibold))

                    Text("macOS ._* and .DS_Store files are automatically skipped — no wasted SD card space!")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    Button {
                        pickFiles()
                    } label: {
                        Label("Choose Files or Folders…", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(
                            state.isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                            style: StrokeStyle(lineWidth: state.isDropTargeted ? 3 : 2, dash: [8])
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(state.isDropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
                        )
                        .padding(20)
                )
            } else {
                List {
                    ForEach(state.queue) { item in
                        HStack(spacing: 12) {
                            statusIcon(for: item.status)
                                .frame(width: 20)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.relativePath)
                                    .font(.body.weight(.medium))
                                    .lineLimit(1)
                                HStack(spacing: 8) {
                                    Text(item.formattedSize)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Text(item.targetSystem.isEmpty ? "⚠ Select Target System" : "→ ROMs/\(item.targetSystem)/")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(item.targetSystem.isEmpty ? .orange : .blue)
                                }
                            }

                            Spacer()

                            if case .transferring(let pct) = item.status {
                                VStack(alignment: .trailing, spacing: 2) {
                                    HStack(spacing: 6) {
                                        ProgressView(value: pct)
                                            .frame(width: 110)
                                        Text(String(format: "%.0f%%", pct * 100))
                                            .font(.caption.monospacedDigit())
                                            .frame(width: 34, alignment: .trailing)
                                    }
                                    if !state.currentETAString.isEmpty {
                                        Text(String(format: "%.1f MB/s · %@", state.currentSpeedMBps, state.currentETAString))
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } else {
                                Text(item.status.label)
                                    .font(.caption)
                                    .foregroundStyle(statusColor(for: item.status))
                                    .lineLimit(1)
                            }

                            if case .failed = item.status {
                                Button {
                                    Task { await state.retryItem(item.id) }
                                } label: {
                                    Image(systemName: "arrow.clockwise.circle.fill")
                                        .foregroundStyle(.orange)
                                }
                                .buttonStyle(.plain)
                                .help("Retry this file")
                            }

                            if !isActiveItem(item.status) {
                                Button {
                                    state.removeItem(item.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(state.isDropTargeted ? Color.accentColor : Color.clear, lineWidth: 3)
                        .padding(2)
                )
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $state.isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    // MARK: - Log Drawer
    private var logDrawer: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(state.logs.enumerated()), id: \.offset) { idx, line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .id(idx)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .frame(height: 120)
            .background(Color(NSColor.textBackgroundColor))
            .onChange(of: state.logs.count) { _ in
                if let last = state.logs.indices.last {
                    proxy.scrollTo(last, anchor: .bottom)
                }
            }
        }
    }

    // MARK: - Footer
    private var footerBar: some View {
        HStack(spacing: 12) {
            if state.isBusy || state.isTransferring {
                ProgressView()
                    .controlSize(.small)
            }

            Text(state.statusMessage)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            Button(state.showLogs ? "Hide Log" : "Show Log") {
                state.showLogs.toggle()
            }
            .buttonStyle(.link)

            if !state.queue.isEmpty {
                Button("Add More…") {
                    pickFiles()
                }

                Button("Clear Done") {
                    state.clearCompleted()
                }

                Button("Clear All") {
                    state.clearAll()
                }
                .disabled(state.isTransferring)
            }

            if state.failedCount > 0 {
                Button {
                    Task { await state.retryFailed() }
                } label: {
                    Label("Retry Failed (\(state.failedCount))", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .tint(.orange)
            }

            if state.isTransferring {
                Button(role: .destructive) {
                    state.cancelTransfer()
                } label: {
                    Label("Cancel", systemImage: "stop.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else {
                Button {
                    Task { await state.startTransfer() }
                } label: {
                    let size = ByteCountFormatter.string(fromByteCount: state.totalQueuedBytes, countStyle: .file)
                    if state.selectedDevice == nil {
                        Text("Connect Retroid to Push")
                    } else if state.hasUnassignedQueuedItems {
                        Text("Select Target System")
                    } else {
                        Text(state.queuedCount > 0 ? "Push \(state.queuedCount) File(s) (\(size))" : "Push to Retroid")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.selectedDevice == nil || state.queuedCount == 0 || state.hasUnassignedQueuedItems)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(NSColor.windowBackgroundColor))
    }

    // MARK: - Helpers
    private func isActiveItem(_ status: TransferStatus) -> Bool {
        if case .transferring = status { return true }
        return false
    }

    @ViewBuilder
    private func statusIcon(for status: TransferStatus) -> some View {
        switch status {
        case .queued:
            Image(systemName: "clock").foregroundStyle(.secondary)
        case .transferring:
            Image(systemName: "arrow.up.circle.fill").foregroundStyle(.blue)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .skipped:
            Image(systemName: "minus.circle.fill").foregroundStyle(.orange)
        }
    }

    private func statusColor(for status: TransferStatus) -> Color {
        switch status {
        case .queued: return .secondary
        case .transferring: return .blue
        case .done: return .green
        case .failed: return .red
        case .skipped: return .orange
        }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add to Queue"
        if panel.runModal() == .OK {
            state.addURLs(panel.urls)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var collected: [URL] = []
        let group = DispatchGroup()
        let lock = NSLock()

        for provider in providers {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    lock.lock()
                    collected.append(url)
                    lock.unlock()
                } else if let url = item as? URL {
                    lock.lock()
                    collected.append(url)
                    lock.unlock()
                }
            }
        }

        group.notify(queue: .main) {
            if !collected.isEmpty {
                state.addURLs(collected)
            }
        }
        return true
    }
}

struct PairSheet: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pair Retroid via Wireless Debugging")
                .font(.headline)

            Text("On your Retroid: Settings → System → Developer options → Wireless debugging → Pair device with pairing code.")
                .font(.callout)
                .foregroundStyle(.secondary)

            if let svc = state.mdnsServices.first(where: { $0.type == "pairing" }) {
                HStack {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Auto-detected pairing popup: \(svc.address)")
                        .font(.caption.monospaced())
                    Spacer()
                    Button("Use") {
                        state.pairAddress = svc.address
                    }
                }
                .padding(8)
                .background(Color.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }

            Form {
                TextField("Pairing IP:Port", text: $state.pairAddress, prompt: Text("192.168.x.x:port"))
                TextField("6-digit code", text: $state.pairCode, prompt: Text("123456"))
                TextField("Connect IP:Port (main screen)", text: $state.manualAddress, prompt: Text("192.168.x.x:port"))
            }

            HStack {
                Spacer()
                Button("Cancel") { state.showPairSheet = false }
                Button("Pair & Connect") {
                    Task { await state.pairDevice() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.pairAddress.isEmpty || state.pairCode.isEmpty || state.isBusy)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

struct RemoteBrowserSheet: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading) {
                    Text("SD Card: ROMs/\(state.effectiveTargetFolder)")
                        .font(.headline)
                    Text("\(state.remoteFiles.count) item(s) shown (excluding ._* junk)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { state.showRemoteBrowser = false }
                    .buttonStyle(.borderedProminent)
            }

            List(state.remoteFiles, id: \.self) { file in
                HStack(spacing: 8) {
                    Image(systemName: "doc.fill").foregroundStyle(.secondary)
                    Text(file).font(.system(.body, design: .monospaced))
                }
            }
            .frame(minHeight: 300)
        }
        .padding(20)
        .frame(width: 560, height: 440)
    }
}

struct DuplicateConfirmSheet: View {
    let prompt: AppState.DuplicatePrompt
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: prompt.identical ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(prompt.identical ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("File Already Exists on SD Card")
                        .font(.headline)
                    Text(prompt.identical ? "Appears identical" : "File differs from local copy")
                        .font(.caption)
                        .foregroundStyle(prompt.identical ? .green : .orange)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(prompt.fileName)
                    .font(.callout.weight(.semibold))
                    .lineLimit(2)
                Text("ROMs/\(prompt.targetSystem)/")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Divider()
                HStack {
                    Text("Local size:")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: prompt.localSize, countStyle: .file))
                        .font(.callout.monospacedDigit())
                }
                HStack {
                    Text("SD card size:")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: prompt.remoteSize, countStyle: .file))
                        .font(.callout.monospacedDigit())
                }
                HStack {
                    Text("Check:")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(prompt.checkNote)
                        .font(.caption)
                        .foregroundStyle(prompt.identical ? .green : .orange)
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                if prompt.identical {
                    Button("Skip All Identical") {
                        state.resolveDuplicatePrompt(.skipAllIdentical)
                    }
                }
                Spacer()
                Button("Skip") {
                    state.resolveDuplicatePrompt(.skip)
                }
                Button("Overwrite") {
                    state.resolveDuplicatePrompt(.overwrite)
                }
                .buttonStyle(.borderedProminent)
                .tint(prompt.identical ? .orange : .accentColor)
            }
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(true)
    }
}

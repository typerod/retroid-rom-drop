import Foundation

struct ADBDevice: Identifiable, Hashable {
    let id: String // serial (e.g. 192.168.4.28:38157 or USB serial)
    let model: String
    let connectionType: String // "Wi-Fi" or "USB"
    var displayName: String {
        "\(model.replacingOccurrences(of: "_", with: " ")) (\(connectionType))"
    }
}

struct MDNSService: Identifiable, Hashable {
    var id: String { "\(type)-\(address)" }
    let name: String
    let type: String // "connect" or "pairing"
    let address: String // host:port
}

struct StorageInfo: Hashable {
    let sdRoot: String // e.g. /storage/75D7-DC5F
    let romsPath: String // e.g. /storage/75D7-DC5F/ROMs
    let used: String
    let free: String
    let total: String
    let usedPercent: String
}

enum TransferStatus: Equatable {
    case queued
    case transferring(Double) // 0.0 ... 1.0
    case done
    case failed(String)
    case skipped(String)

    var label: String {
        switch self {
        case .queued: return "Queued"
        case .transferring(let p): return String(format: "%.0f%%", p * 100)
        case .done: return "Done"
        case .failed(let msg): return "Failed: \(msg)"
        case .skipped(let msg): return "Skipped: \(msg)"
        }
    }
}

struct QueuedROM: Identifiable {
    let id = UUID()
    let url: URL
    let relativePath: String // preserves subfolder if a folder was dropped
    let sizeBytes: Int64
    var targetSystem: String // e.g. "ps2", "snes", "psx/ps1"
    var status: TransferStatus = .queued

    var fileName: String { url.lastPathComponent }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

enum SystemCatalog {
    static let friendlyNames: [String: String] = [
        "ps2": "PlayStation 2",
        "psx": "PlayStation (PS1)",
        "psx/ps1": "PlayStation (PS1 / bin-cue)",
        "psp": "PlayStation Portable",
        "gc": "GameCube",
        "wii": "Wii",
        "n64": "Nintendo 64",
        "nds": "Nintendo DS",
        "n3ds": "Nintendo 3DS",
        "snes": "Super Nintendo (SNES)",
        "sfc": "Super Famicom",
        "nes": "Nintendo (NES)",
        "famicom": "Famicom",
        "gba": "Game Boy Advance",
        "gbc": "Game Boy Color",
        "gb": "Game Boy",
        "genesis": "Sega Genesis",
        "megadrive": "Sega Mega Drive",
        "segacd": "Sega CD",
        "gamegear": "Game Gear",
        "dreamcast": "Dreamcast",
        "saturn": "Sega Saturn",
        "mame": "Arcade (MAME)",
        "mame/mame2003": "Arcade (MAME 2003)",
        "neogeo": "Neo Geo",
        "cps1": "Capcom CPS-1",
        "cps2": "Capcom CPS-2",
        "cps3": "Capcom CPS-3",
        "pcengine": "PC Engine / TurboGrafx-16",
        "atarijaguar": "Atari Jaguar",
        "switch": "Nintendo Switch",
        "scummvm": "ScummVM",
        "pico-8": "PICO-8"
    ]

    static let commonSystems: [String] = [
        "ps2", "psx", "psx/ps1", "psp", "gc", "wii", "n64", "nds", "n3ds",
        "snes", "sfc", "nes", "famicom", "gba", "gbc", "gb",
        "genesis", "megadrive", "segacd", "gamegear", "dreamcast", "saturn",
        "mame/mame2003", "mame", "neogeo", "cps1", "cps2", "cps3",
        "pcengine", "atarijaguar", "switch", "scummvm", "pico-8"
    ]

    static func displayLabel(for folder: String) -> String {
        if let name = friendlyNames[folder] {
            return "\(name)  (\(folder))"
        }
        return folder
    }

    static func guessSystem(for url: URL, fallback: String) -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "gba": return "gba"
        case "gbc": return "gbc"
        case "gb": return "gb"
        case "sfc", "smc": return "snes"
        case "nes", "fds": return "nes"
        case "n64", "z64", "v64": return "n64"
        case "nds": return "nds"
        case "3ds", "cci", "cia": return "n3ds"
        case "rvz", "gcm": return "gc"
        case "wbfs": return "wii"
        case "cso": return "psp"
        case "pbp": return "psx"
        case "cdi", "gdi": return "dreamcast"
        case "md", "gen": return "genesis"
        case "gg": return "gamegear"
        case "pce": return "pcengine"
        case "j64": return "atarijaguar"
        case "nsp", "xci": return "switch"
        case "p8": return "pico-8"
        case "iso": return detectISOSystem(url: url) ?? fallback
        default: return fallback
        }
    }

    static func detectISOSystem(url: URL) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }

        // Read first 36 KB (covers Nintendo magic bytes + ISO9660 primary volume descriptor at 0x8000)
        guard let data = try? fh.read(upToCount: 0x9000), data.count >= 0x20 else { return nil }
        let bytes = [UInt8](data)

        // Wii disc magic at 0x18: 5D 1C 9E A3
        if bytes[0x18] == 0x5D && bytes[0x19] == 0x1C && bytes[0x1A] == 0x9E && bytes[0x1B] == 0xA3 {
            return "wii"
        }
        // GameCube disc magic at 0x1C: C2 33 9F 3D
        if bytes[0x1C] == 0xC2 && bytes[0x1D] == 0x33 && bytes[0x1E] == 0x9F && bytes[0x1F] == 0x3D {
            return "gc"
        }
        // ISO9660 Primary Volume Descriptor at 0x8000
        if bytes.count >= 0x8050 {
            let pvd = String(decoding: bytes[0x8000..<0x8050], as: UTF8.self).uppercased()
            if pvd.contains("PSP GAME") {
                return "psp"
            }
            if pvd.contains("PLAYSTATION") {
                return "ps2"
            }
        }
        return nil
    }

    static func isMacJunk(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name.hasPrefix("._") || name == ".DS_Store" || name == ".Spotlight-V100" || name == ".Trashes"
    }
}

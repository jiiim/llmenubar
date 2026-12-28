// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Foundation

/// How a model is named to Splash: a Hugging Face model ID, or files on this
/// Mac that `splash serve --model-dir` loads under a name of its own.
enum SplashModel {
    // The rules `splash serve --model` applies, so a mistake is shown beside
    // the field instead of in a failed launch.
    private static let repositoryPattern = try! NSRegularExpression(
        pattern: "^[A-Za-z0-9_](?:[A-Za-z0-9._-]*[A-Za-z0-9_])?/[A-Za-z0-9_](?:[A-Za-z0-9._-]{0,94}[A-Za-z0-9_])?$"
    )
    private static let variantPattern = try! NSRegularExpression(
        pattern: "^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"
    )

    private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// `owner/repo`, the Hugging Face repository that holds a model or draft.
    static func isRepositoryID(_ text: String) -> Bool {
        matches(repositoryPattern, text)
            && !text.contains("--")
            && !text.contains("..")
            && !text.hasSuffix(".git")
    }

    /// `owner/repo` or `owner/repo:VARIANT`, such as
    /// `unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M`.
    static func isModelID(_ text: String) -> Bool {
        let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard let repository = parts.first, isRepositoryID(String(repository)) else { return false }
        guard parts.count == 2 else { return true }
        let variant = String(parts[1])
        return matches(variantPattern, variant) && !variant.contains("..")
    }

    /// The name the API reports for model files at `path`: `local/` and the
    /// file's or folder's own name, reduced to the characters a model ID
    /// takes. A name that reduces to nothing becomes `model`.
    static func localAPIName(forPath path: String) -> String {
        var name = PathText.fileName(of: path)
        if name.lowercased().hasSuffix(".gguf") { name.removeLast(5) }

        var reduced = ""
        for character in name {
            let allowed = character.isASCII && (character.isLetter || character.isNumber
                || character == "_" || character == "-" || character == ".")
            let next: Character = allowed ? character : "-"
            // Runs of hyphens and of dots read as separators the ID refuses.
            if let last = reduced.last, last == next, next == "-" || next == "." { continue }
            reduced.append(next)
        }
        let isEdge: (Character) -> Bool = { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        while let first = reduced.first, !isEdge(first) { reduced.removeFirst() }
        while let last = reduced.last, !isEdge(last) { reduced.removeLast() }
        if reduced.hasSuffix(".git") { reduced.removeLast(4) }
        if reduced.count > 95 { reduced = String(reduced.prefix(95)) }
        while let last = reduced.last, !isEdge(last) { reduced.removeLast() }
        if reduced.isEmpty { reduced = "model" }
        return "local/" + reduced
    }

    /// Whether the file starts with the GGUF magic number.
    static func hasGGUFMagic(atPath path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4) else { return false }
        return header == Data("GGUF".utf8)
    }

    /// The weight precision Splash assigns to a GGUF vision projector
    /// (`install/upstream.py:read_projector`).
    enum GGUFProjectorPrecision: String, Hashable, Sendable {
        case bf16 = "BF16"
        case f32 = "F32"
        case f16 = "F16"
        case q8_0 = "Q8_0"
        /// Muse Glimmer's INT4 tower, which no other family takes.
        case q4_1 = "Q4_1"
    }

    private struct GGUFHeaderSummary {
        let architecture: String?
        let tensorTypes: Set<UInt32>?
        var projectorType: String? = nil
    }

    /// What Splash reads of a GGUF vision projector to choose one.
    struct GGUFProjector: Equatable, Sendable {
        let precision: GGUFProjectorPrecision
        /// `clip.projector_type`, else `clip.vision.projector_type`
        /// (`install/gguf.py:projector_type`): which tower it is of.
        let type: String?
    }

    private static func readGGUFHeader(atPath path: String, readTensors: Bool) -> GGUFHeaderSummary? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let fileSize = (try? handle.seekToEnd()), fileSize >= 24 else { return nil }
        guard (try? handle.seek(toOffset: 0)) != nil else { return nil }

        func readExact(_ count: Int) -> Data? {
            guard count >= 0, let data = try? handle.read(upToCount: count), data.count == count else { return nil }
            return data
        }
        func readUInt32() -> UInt32? {
            guard let data = readExact(4) else { return nil }
            return data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
        }
        func readUInt64() -> UInt64? {
            guard let data = readExact(8) else { return nil }
            return data.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian }
        }
        func skipBytes(_ count: UInt64) -> Bool {
            guard let current = try? handle.offset(),
                  count <= fileSize - current,
                  (try? handle.seek(toOffset: current + count)) != nil
            else { return false }
            return true
        }
        func scalarSize(_ type: UInt32) -> UInt64? {
            switch type {
            case 0, 1, 7: return 1
            case 2, 3: return 2
            case 4, 5, 6: return 4
            case 10, 11, 12: return 8
            default: return nil
            }
        }
        func skipValue(_ type: UInt32, depth: Int = 0) -> Bool {
            if let size = scalarSize(type) { return skipBytes(size) }
            if type == 8 {
                guard let length = readUInt64() else { return false }
                return skipBytes(length)
            }
            if type == 9 {
                guard depth < 4,
                      let elementType = readUInt32(),
                      let count = readUInt64(),
                      count <= 1_000_000
                else { return false }
                if let size = scalarSize(elementType) {
                    let (bytes, overflow) = count.multipliedReportingOverflow(by: size)
                    return !overflow && skipBytes(bytes)
                }
                for _ in 0..<count {
                    guard skipValue(elementType, depth: depth + 1) else { return false }
                }
                return true
            }
            return false
        }

        guard readExact(4) == Data("GGUF".utf8),
              readUInt32() == 3,
              let tensorCount = readUInt64(),
              let keyCount = readUInt64(),
              keyCount <= 16_384
        else { return nil }

        var architecture: String?
        var projectorType: String?
        var visionProjectorType: String?
        for _ in 0..<keyCount {
            guard let keyLength = readUInt64() else { return nil }
            let key: String?
            if keyLength <= 1_024 {
                guard let bytes = readExact(Int(keyLength)) else { return nil }
                key = String(data: bytes, encoding: .utf8)
            } else {
                guard skipBytes(keyLength) else { return nil }
                key = nil
            }
            guard let valueType = readUInt32() else { return nil }
            if key == "general.architecture" {
                guard valueType == 8,
                      let valueLength = readUInt64(),
                      valueLength <= 256,
                      let bytes = readExact(Int(valueLength))
                else { return nil }
                architecture = String(data: bytes, encoding: .utf8)
                if !readTensors {
                    return GGUFHeaderSummary(architecture: architecture, tensorTypes: nil)
                }
                continue
            }
            if readTensors, valueType == 8, key == "clip.projector_type" || key == "clip.vision.projector_type" {
                guard let valueLength = readUInt64() else { return nil }
                guard valueLength <= 256 else {
                    guard skipBytes(valueLength) else { return nil }
                    continue
                }
                guard let bytes = readExact(Int(valueLength)) else { return nil }
                let value = String(data: bytes, encoding: .utf8)
                if key == "clip.projector_type" { projectorType = value } else { visionProjectorType = value }
                continue
            }
            guard skipValue(valueType) else { return nil }
        }

        guard readTensors else {
            return GGUFHeaderSummary(architecture: architecture, tensorTypes: nil)
        }
        guard tensorCount <= 65_536 else { return nil }
        var types: Set<UInt32> = []
        for _ in 0..<tensorCount {
            guard let nameLength = readUInt64(),
                  skipBytes(nameLength),
                  let nDims = readUInt32(),
                  nDims <= 8,
                  skipBytes(UInt64(nDims) * 8),
                  let tensorType = readUInt32(),
                  skipBytes(8)
            else { return nil }
            types.insert(tensorType)
        }
        return GGUFHeaderSummary(
            architecture: architecture, tensorTypes: types, projectorType: projectorType ?? visionProjectorType)
    }

    /// Reads `general.architecture` from a GGUF v3 file header without mapping
    /// weight tensors. Nil when the file is not a readable GGUF v3 header or
    /// omits the key.
    static func ggufArchitecture(atPath path: String) -> String? {
        readGGUFHeader(atPath: path, readTensors: false)?.architecture
    }

    /// Reads a GGUF v3 vision projector header and classifies its precision
    /// identically to Splash 1.7.8 `install/upstream.py:read_projector`:
    /// `general.architecture == "clip"`, at least one tensor, and every tensor
    /// type in `{F32 (0), F16 (1), Q4_1 (3), Q8_0 (8), BF16 (30)}`, yielding the
    /// first present in `(Q4_1, Q8_0, F16, BF16, F32)`. Nil when unreadable or
    /// unusable.
    static func ggufProjectorPrecision(atPath path: String) -> GGUFProjectorPrecision? {
        ggufProjector(atPath: path)?.precision
    }

    /// The precision, as `ggufProjectorPrecision`, and the type of the
    /// projector at `path`. Nil where the precision is.
    static func ggufProjector(atPath path: String) -> GGUFProjector? {
        guard let summary = readGGUFHeader(atPath: path, readTensors: true),
              summary.architecture == "clip",
              let types = summary.tensorTypes,
              !types.isEmpty
        else { return nil }
        let supported: Set<UInt32> = [0, 1, 3, 8, 30]
        guard types.isSubset(of: supported) else { return nil }
        let precision: GGUFProjectorPrecision
        if types.contains(3) { precision = .q4_1 }
        else if types.contains(8) { precision = .q8_0 }
        else if types.contains(1) { precision = .f16 }
        else if types.contains(30) { precision = .bf16 }
        else if types.contains(0) { precision = .f32 }
        else { return nil }
        return GGUFProjector(precision: precision, type: summary.projectorType)
    }

    enum LocalModelKind: Equatable, Sendable {
        case ggufFile
        case folder
    }

    enum LocalModelIssue: Error, Equatable, Sendable {
        case missing
        case notReadable
        case notGGUF
        case emptyFolder

        var message: String {
            switch self {
            case .missing: return "That file or folder does not exist."
            case .notReadable: return "That file or folder cannot be read."
            case .notGGUF: return "Choose a GGUF file, or the folder of a model."
            case .emptyFolder: return "That folder holds no GGUF file or safetensors checkpoint."
            }
        }

        func launchMessage(at path: String) -> String {
            switch self {
            case .missing: return "model not found at \(path)"
            case .notReadable: return "model not readable at \(path)"
            case .notGGUF: return "model is neither a GGUF file nor a folder at \(path)"
            case .emptyFolder: return "model folder holds no GGUF file or safetensors checkpoint at \(path)"
            }
        }
    }

    /// What the files at `path` are, or why they cannot be served.
    static func inspectLocalModel(atPath path: String) -> Result<LocalModelKind, LocalModelIssue> {
        let resolved = PathText.expandingTilde(path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDirectory) else {
            return .failure(.missing)
        }
        guard FileManager.default.isReadableFile(atPath: resolved) else {
            return .failure(.notReadable)
        }
        if isDirectory.boolValue {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: resolved)) ?? []
            let holdsModel = names.contains {
                let lowercased = $0.lowercased()
                return lowercased.hasSuffix(".gguf") || lowercased.hasSuffix(".safetensors")
            }
            return holdsModel ? .success(.folder) : .failure(.emptyFolder)
        }
        return hasGGUFMagic(atPath: resolved) ? .success(.ggufFile) : .failure(.notGGUF)
    }
}

import Foundation
import AppKit
import CoreML
import Vision
import AVFoundation
import ImageIO
import CryptoKit
import Accelerate
import GRDB

// Search by meaning.
//
// Every picture, video and link preview is turned into a vector by
// MobileCLIP-S2's image encoder, and the search text by its text encoder,
// into the same space, so "pink gradient" or "dashboard with charts" finds
// things nobody tagged. The text in pictures (Vision OCR) is kept too, for
// the words on screenshots, ads and posters, which CLIP can't read.
//
// The model (about 200 MB) is downloaded once from Apple's Hugging Face repo,
// pinned to a revision and checked against its hashes, then compiled for this
// Mac. Everything runs on the Mac; nothing about the library leaves it.
//
// MobileCLIP's weights are licensed by Apple for non-commercial research
// (github.com/apple/ml-mobileclip, LICENSE_MODELS). "Apple Machine Learning
// Research Model is licensed under the Apple Machine Learning Research Model
// License Agreement."

// MARK: - The model files

private enum ClipFiles {
    static let modelRepo = "https://huggingface.co/apple/coreml-mobileclip/resolve/3e0a7bfb9fe83da8a3efaa3fd8f7df24214bb947/"
    static let tokenizerRepo = "https://huggingface.co/openai/clip-vit-base-patch32/resolve/3d74acf9a28c67741b2f4f2ea7635f0aaf6f0268/"

    /// (path in the repo, local path, sha256, size)
    static let files: [(remote: String, local: String, sha: String, size: Int64)] = [
        (modelRepo + "mobileclip_s2_image.mlpackage/Manifest.json", "image.mlpackage/Manifest.json",
         "6a1a3f93b8dca6c237dbb5dc7b19bb3c987042d14860288304986c099d8796b6", 617),
        (modelRepo + "mobileclip_s2_image.mlpackage/Data/com.apple.CoreML/model.mlmodel", "image.mlpackage/Data/com.apple.CoreML/model.mlmodel",
         "2aeb3359f6cde65e9f9248ec2a742e9939bd4bbf48c2f55fcd255b4504d96a1b", 299_056),
        (modelRepo + "mobileclip_s2_image.mlpackage/Data/com.apple.CoreML/weights/weight.bin", "image.mlpackage/Data/com.apple.CoreML/weights/weight.bin",
         "6cbc7fb06b6072c1cae9c4496d67e0e6217adbf726dfeb82e44d4efe87c34c00", 71_397_632),
        (modelRepo + "mobileclip_s2_text.mlpackage/Manifest.json", "text.mlpackage/Manifest.json",
         "ea6a189d82fee2ee36eadb99022cda66a7f6b50a4bf9cc1d9541c7ea3b4242a0", 617),
        (modelRepo + "mobileclip_s2_text.mlpackage/Data/com.apple.CoreML/model.mlmodel", "text.mlpackage/Data/com.apple.CoreML/model.mlmodel",
         "b8651b6d030bae419a9548b41c8fae11f96b59cfa21b6e532a4c4434522b4b80", 128_127),
        (modelRepo + "mobileclip_s2_text.mlpackage/Data/com.apple.CoreML/weights/weight.bin", "text.mlpackage/Data/com.apple.CoreML/weights/weight.bin",
         "8e8d5454f104b6cbb58d98bf11e038ff1f1943599efea111260a832f094cd0ce", 126_866_880),
        (tokenizerRepo + "vocab.json", "vocab.json",
         "5047b556ce86ccaf6aa22b3ffccfc52d391ea4accdab9c2f2407da5b742d4363", 862_328),
        (tokenizerRepo + "merges.txt", "merges.txt",
         "f526393189112391ce6f9795d4695f704121ce452c3aad1f5335cc41337eba85", 524_657),
    ]
    static var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    /// Bumped when the vectors would no longer match (another model, or a
    /// change to which views of a picture are embedded), so items re-index.
    static let indexVersion = "mobileclip-s2.1"

    static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Snag/Models/mobileclip-s2", isDirectory: true)
    }
    static var imageModel: URL { dir.appendingPathComponent("image.mlmodelc") }
    static var textModel: URL { dir.appendingPathComponent("text.mlmodelc") }
    static var vocab: URL { dir.appendingPathComponent("vocab.json") }
    static var merges: URL { dir.appendingPathComponent("merges.txt") }
    static var isInstalled: Bool {
        let fm = FileManager.default
        return [imageModel, textModel, vocab, merges].allSatisfy { fm.fileExists(atPath: $0.path) }
    }
}

// MARK: - Tokenizer (CLIP's byte-level BPE)

/// CLIP's tokenizer, after OpenAI's simple_tokenizer.py. MobileCLIP uses the
/// same vocabulary.
final class CLIPTokenizer {
    private let vocab: [String: Int32]
    private let ranks: [String: Int]          // "a b" -> merge rank
    private let byteToChar: [String]          // byte -> printable stand-in
    private var cache: [String: [String]] = [:]
    private let pattern = try! NSRegularExpression(
        pattern: #"<\|startoftext\|>|<\|endoftext\|>|'s|'t|'re|'ve|'m|'ll|'d|[\p{L}]+|[\p{N}]|[^\s\p{L}\p{N}]+"#)
    static let contextLength = 77
    private let sot: Int32, eot: Int32

    init(vocab vocabURL: URL, merges mergesURL: URL) throws {
        vocab = try JSONDecoder().decode([String: Int32].self, from: Data(contentsOf: vocabURL))
        var r: [String: Int] = [:]
        let lines = try String(contentsOf: mergesURL, encoding: .utf8).split(separator: "\n")
        for (i, line) in lines.enumerated() where !line.hasPrefix("#version") {
            r[String(line)] = i
        }
        ranks = r
        // GPT-2's bytes_to_unicode.
        var bs = Array(33...126) + Array(161...172) + Array(174...255)
        var cs = bs
        var n = 0
        for b in 0..<256 where !bs.contains(b) { bs.append(b); cs.append(256 + n); n += 1 }
        var table = [String](repeating: "", count: 256)
        for (b, c) in zip(bs, cs) { table[b] = String(UnicodeScalar(UInt32(c))!) }
        byteToChar = table
        sot = vocab["<|startoftext|>"] ?? 49406
        eot = vocab["<|endoftext|>"] ?? 49407
    }

    /// The 77 token ids the text encoder takes.
    func encode(_ text: String) -> [Int32] {
        let clean = text.lowercased()
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        var ids: [Int32] = [sot]
        let ns = clean as NSString
        for m in pattern.matches(in: clean, range: NSRange(location: 0, length: ns.length)) {
            let word = ns.substring(with: m.range)
            let mapped = word.utf8.map { byteToChar[Int($0)] }.joined()
            for piece in bpe(mapped) { if let id = vocab[piece] { ids.append(id) } }
        }
        ids = Array(ids.prefix(Self.contextLength - 1))
        ids.append(eot)
        return ids + [Int32](repeating: 0, count: Self.contextLength - ids.count)
    }

    private func bpe(_ token: String) -> [String] {
        if let hit = cache[token] { return hit }
        var word = token.map { String($0) }
        guard !word.isEmpty else { return [] }
        word[word.count - 1] += "</w>"
        while word.count > 1 {
            var best: (rank: Int, i: Int)? = nil
            for i in 0..<(word.count - 1) {
                if let r = ranks[word[i] + " " + word[i + 1]], r < (best?.rank ?? .max) { best = (r, i) }
            }
            guard let b = best else { break }
            let first = word[b.i], second = word[b.i + 1]
            var merged: [String] = []
            var i = 0
            while i < word.count {
                if i < word.count - 1 && word[i] == first && word[i + 1] == second {
                    merged.append(first + second); i += 2
                } else {
                    merged.append(word[i]); i += 1
                }
            }
            word = merged
        }
        cache[token] = word
        return word
    }
}

// MARK: - The encoders

/// Holds the two Core ML models. An actor, so the encoders run one call at a
/// time off the main thread.
actor ClipEngine {
    private let image: MLModel
    private let text: MLModel
    private let tokenizer: CLIPTokenizer
    static let dim = 512

    init() throws {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        image = try MLModel(contentsOf: ClipFiles.imageModel, configuration: cfg)
        text = try MLModel(contentsOf: ClipFiles.textModel, configuration: cfg)
        tokenizer = try CLIPTokenizer(vocab: ClipFiles.vocab, merges: ClipFiles.merges)
    }

    func embed(text query: String) throws -> [Float] {
        let ids = tokenizer.encode(query)
        let arr = try MLMultiArray(shape: [1, NSNumber(value: CLIPTokenizer.contextLength)], dataType: .int32)
        for (i, id) in ids.enumerated() { arr[i] = NSNumber(value: id) }
        let out = try text.prediction(from: MLDictionaryFeatureProvider(dictionary: ["text": arr]))
        return try Self.normalized(out)
    }

    func embed(image cg: CGImage, fit: Bool) throws -> [Float] {
        let option: VNImageCropAndScaleOption = fit ? .scaleFit : .centerCrop
        let value = try MLFeatureValue(cgImage: cg, pixelsWide: 256, pixelsHigh: 256,
                                       pixelFormatType: kCVPixelFormatType_32BGRA,
                                       options: [.cropAndScale: option.rawValue])
        let out = try image.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": value]))
        return try Self.normalized(out)
    }

    private static func normalized(_ out: MLFeatureProvider) throws -> [Float] {
        guard let arr = out.featureValue(for: "final_emb_1")?.multiArrayValue, arr.count == dim else {
            throw NSError(domain: "Snag.Clip", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unexpected model output"])
        }
        var v = [Float](repeating: 0, count: dim)
        if arr.dataType == .float32 {
            let p = arr.dataPointer.bindMemory(to: Float.self, capacity: dim)
            for i in 0..<dim { v[i] = p[i] }
        } else {
            for i in 0..<dim { v[i] = arr[i].floatValue }
        }
        var norm: Float = 0
        vDSP_svesq(v, 1, &norm, vDSP_Length(dim))
        norm = sqrt(norm)
        if norm > 0 { vDSP_vsdiv(v, 1, &norm, &v, 1, vDSP_Length(dim)) }
        return v
    }
}

// MARK: - The index

/// One row per item: the vectors of each view of it (several for tall
/// screenshots and videos) and the text read from it.
struct ItemIndexRow: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "item_index"
    var itemId: String
    var version: String
    var vectors: Data        // n × 512 Float32
    var ocr: String
    var indexedAt: Date
}

@MainActor
final class SemanticSearch: ObservableObject {
    static let shared = SemanticSearch()

    enum Phase: Equatable {
        case off
        case downloading(Double)
        case preparing
        case indexing(done: Int, total: Int)
        case ready
        case failed(String)
    }
    @Published private(set) var phase: Phase = .off

    static let enabledKey = "snag.semantic.enabled"
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    private var engine: ClipEngine?
    /// itemId -> its vectors, flattened.
    private(set) var vectors: [String: [Float]] = [:]
    /// itemId -> how well it matches anything at all (its mean score
    /// against a bank of generic phrases). Some pictures, busy text-heavy
    /// ones especially, score high for every query; subtracting this keeps
    /// them from crowding every search.
    private var baseline: [String: Float] = [:]
    private var bank: [[Float]] = []
    private static let bankPhrases = [
        "a photo", "an image", "a picture", "something", "a thing", "stuff", "art", "design", "a video",
        "a scene", "an object", "a person", "a place", "colors", "shapes", "a background", "a texture",
        "a pattern", "a still", "a frame", "a poster", "a graphic", "an illustration", "a render",
        "a composition", "a moment", "a view", "a detail", "a close-up", "a wide shot",
    ]
    /// itemId -> the text read from it, lowercased.
    private(set) var ocr: [String: String] = [:]
    private var starting = false
    private var indexing = false
    private var indexAgain = false
    private var queryTask: Task<Void, Never>?

    var isReady: Bool { engine != nil }

    private init() {
        NotificationCenter.default.addObserver(forName: .libraryChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.indexMissingSoon() }
        }
    }

    // MARK: Starting

    func start() {
        guard Self.isEnabled, engine == nil, !starting else { return }
        starting = true
        loadStoredIndex()
        Task {
            defer { starting = false }
            do {
                if !ClipFiles.isInstalled {
                    phase = .downloading(0)
                    try await Self.install { p in Task { @MainActor in self.phase = .downloading(p) } }
                }
                phase = .preparing
                let e = try await Task.detached(priority: .userInitiated) { try ClipEngine() }.value
                var b: [[Float]] = []
                for p in Self.bankPhrases { b.append(try await e.embed(text: p)) }
                bank = b
                for (id, v) in vectors { baseline[id] = Self.baseline(of: v, bank: b) }
                engine = e
                phase = .ready
                indexMissing()
                AppState.shared.searchTextChangedForSemantic()
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on {
            start()
        } else {
            engine = nil
            phase = .off
            AppState.shared.searchTextChangedForSemantic()
        }
    }

    /// Download into a scratch folder, check every file's hash, compile the
    /// two models for this Mac, and only then move them into place.
    private nonisolated static func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let dir = ClipFiles.dir
        let tmp = dir.deletingLastPathComponent().appendingPathComponent(".mobileclip-s2.partial", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        var done: Int64 = 0
        let total = ClipFiles.totalBytes
        for f in ClipFiles.files {
            let dest = tmp.appendingPathComponent(f.local)
            if fm.fileExists(atPath: dest.path), (try? sha256(of: dest)) == f.sha {
                done += f.size; progress(Double(done) / Double(total)); continue
            }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let base = done
            try await Downloader.fetch(URL(string: f.remote)!, to: dest) { got in
                progress(Double(base + got) / Double(total))
            }
            guard try sha256(of: dest) == f.sha else {
                try? fm.removeItem(at: dest)
                throw NSError(domain: "Snag.Clip", code: 2, userInfo: [NSLocalizedDescriptionKey:
                    "The search model download didn't match its checksum. Try again later."])
            }
            done += f.size
            progress(Double(done) / Double(total))
        }
        for name in ["image", "text"] {
            let compiled = try await MLModel.compileModel(at: tmp.appendingPathComponent("\(name).mlpackage"))
            let dest = tmp.appendingPathComponent("\(name).mlmodelc")
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: compiled, to: dest)
            // The compiled copy carries the weights; the package isn't needed.
            try? fm.removeItem(at: tmp.appendingPathComponent("\(name).mlpackage"))
        }
        try? fm.removeItem(at: dir)
        try fm.moveItem(at: tmp, to: dir)
    }

    private nonisolated static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Index

    private func loadStoredIndex() {
        let rows = (try? Database.shared.dbQueue.read { db in
            try ItemIndexRow.filter(Column("version") == ClipFiles.indexVersion).fetchAll(db)
        }) ?? []
        for r in rows {
            vectors[r.itemId] = r.vectors.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            ocr[r.itemId] = r.ocr.lowercased()
        }
    }

    private func indexMissingSoon() {
        guard engine != nil else { return }
        if indexing { indexAgain = true; return }
        indexMissing()
    }

    private func indexMissing() {
        guard let engine, !indexing else { return }
        let state = AppState.shared
        let all = state.items + state.trashed
        // Rows of items deleted for good.
        let live = Set(all.map(\.id))
        let gone = vectors.keys.filter { !live.contains($0) }
        if !gone.isEmpty, !all.isEmpty {
            for id in gone { vectors[id] = nil; ocr[id] = nil; baseline[id] = nil }
            try? Database.shared.dbQueue.write { db in
                _ = try ItemIndexRow.filter(keys: gone).deleteAll(db)
            }
        }
        let todo = all.filter { vectors[$0.id] == nil && !ExternalFiles.isExternal($0.id) }
        guard !todo.isEmpty else { phase = .ready; return }
        indexing = true
        indexAgain = false
        phase = .indexing(done: 0, total: todo.count)
        Task.detached(priority: .utility) {
            var done = 0
            for item in todo {
                if let row = await Self.index(item, engine: engine) {
                    try? await Database.shared.dbQueue.write { try row.save($0) }
                    let v = row.vectors.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                    await MainActor.run {
                        self.vectors[item.id] = v
                        self.baseline[item.id] = Self.baseline(of: v, bank: self.bank)
                        self.ocr[item.id] = row.ocr.lowercased()
                    }
                }
                done += 1
                let d = done
                await MainActor.run { self.phase = .indexing(done: d, total: todo.count) }
            }
            await MainActor.run {
                self.indexing = false
                self.phase = .ready
                if self.indexAgain { self.indexMissing() }
            }
        }
    }

    /// Embed and read one item. Items with nothing to look at (a link without
    /// a preview, a file that won't open) still get a row, so they aren't
    /// retried on every launch.
    private nonisolated static func index(_ item: Item, engine: ClipEngine) async -> ItemIndexRow? {
        let pictures = await Self.pictures(of: item)
        var vecs: [Float] = []
        var lines: [String] = []
        var seen = Set<String>()
        for pic in pictures {
            for (img, fit) in views(of: pic) {
                if let v = try? await engine.embed(image: img, fit: fit) { vecs += v }
            }
            for line in recognizeText(in: pic) where seen.insert(line.lowercased()).inserted {
                lines.append(line)
            }
        }
        return ItemIndexRow(itemId: item.id, version: ClipFiles.indexVersion,
                            vectors: vecs.withUnsafeBufferPointer { Data(buffer: $0) },
                            ocr: lines.joined(separator: "\n"), indexedAt: Date())
    }

    /// What to look at: the picture itself, three moments of a video, or a
    /// link's preview image.
    private nonisolated static func pictures(of item: Item) async -> [CGImage] {
        let thumb = { loadImage(Library.thumbURL(for: item)) }
        switch item.itemType {
        case .image:
            if let img = loadImage(Library.fileURL(for: item)) { return [img] }
            return thumb().map { [$0] } ?? []
        case .video:
            let frames = await videoFrames(Library.fileURL(for: item))
            if !frames.isEmpty { return frames }
            return thumb().map { [$0] } ?? []
        case .url:
            return thumb().map { [$0] } ?? []
        }
    }

    private nonisolated static func loadImage(_ url: URL, maxSide: Int = 1600) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    private nonisolated static func videoFrames(_ url: URL) async -> [CGImage] {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 1280, height: 1280)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        let times = duration > 0.5 ? [0.15, 0.5, 0.85].map { $0 * duration } : [0]
        var out: [CGImage] = []
        for t in times {
            if let img = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image { out.append(img) }
        }
        return out
    }

    /// The square middle of the picture, and for tall or wide ones (phone
    /// screenshots, banners) the whole of it letterboxed plus its two ends,
    /// so what's at the top of a long page counts too.
    private nonisolated static func views(of img: CGImage) -> [(CGImage, Bool)] {
        let w = img.width, h = img.height
        let ratio = Double(max(w, h)) / Double(max(1, min(w, h)))
        guard ratio > 1.3 else { return [(img, false)] }
        var out: [(CGImage, Bool)] = [(img, true), (img, false)]
        let side = min(w, h)
        let ends: [CGRect] = h > w
            ? [CGRect(x: 0, y: 0, width: w, height: side), CGRect(x: 0, y: h - side, width: w, height: side)]
            : [CGRect(x: 0, y: 0, width: side, height: h), CGRect(x: w - side, y: 0, width: side, height: h)]
        for r in ends { if let c = img.cropping(to: r) { out.append((c, false)) } }
        return out
    }

    private nonisolated static func recognizeText(in img: CGImage) -> [String] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: img).perform([req])
        return (req.results ?? []).compactMap { obs in
            guard let c = obs.topCandidates(1).first, c.confidence >= 0.4 else { return nil }
            let s = c.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return s.count >= 2 ? s : nil
        }
    }

    // MARK: Querying

    private nonisolated static func best(_ v: [Float], _ q: [Float]) -> Float {
        let dim = ClipEngine.dim
        guard v.count >= dim else { return -1 }
        var best: Float = -1
        v.withUnsafeBufferPointer { p in
            for k in 0..<(v.count / dim) {
                var s: Float = 0
                vDSP_dotpr(p.baseAddress! + k * dim, 1, q, 1, &s, vDSP_Length(dim))
                best = max(best, s)
            }
        }
        return best
    }

    private nonisolated static func baseline(of v: [Float], bank: [[Float]]) -> Float {
        guard !bank.isEmpty, v.count >= ClipEngine.dim else { return 0 }
        return bank.reduce(0) { $0 + best(v, $1) } / Float(bank.count)
    }

    /// Scores every indexed item against the text: the best match among its
    /// views (cosine similarity), less the item's baseline.
    func scores(for query: String) async -> [String: Float] {
        guard let engine, let q = try? await engine.embed(text: query) else { return [:] }
        let all = vectors, base = baseline
        return await Task.detached(priority: .userInitiated) {
            var out: [String: Float] = [:]
            out.reserveCapacity(all.count)
            for (id, v) in all where v.count >= ClipEngine.dim {
                out[id] = Self.best(v, q) - (base[id] ?? 0)
            }
            return out
        }.value
    }

    /// The items that match the query by meaning, best first. Scores were
    /// tuned on a real library: real matches sit about 0.05–0.15 above an
    /// item's baseline, and the cut follows the best match so a broad query
    /// ("dashboard") keeps more than a narrow one ("a dog").
    func matches(for query: String) async -> [String: Float] {
        let s = await scores(for: query)
        guard let top = s.values.max(), top >= Self.minScore else { return [:] }
        let cut = max(Self.minScore, top - Self.band)
        let kept = s.filter { $0.value >= cut }.sorted { $0.value > $1.value }.prefix(Self.maxHits)
        return Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }
    nonisolated static let minScore: Float = 0.05
    /// Asked of meaning-only results when the words already matched something,
    /// so typing a name doesn't trail loosely related pictures.
    nonisolated static let strongScore: Float = 0.08
    nonisolated static let band: Float = 0.06
    nonisolated static let maxHits = 100

    /// Runs the query after a short pause in typing and hands the result to
    /// AppState, unless the text changed meanwhile.
    func query(_ text: String, deliver: @escaping @MainActor (String, [String: Float]) -> Void) {
        queryTask?.cancel()
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard engine != nil, q.count >= 2 else { deliver(q, [:]); return }
        queryTask = Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            let hits = await matches(for: q)
            guard !Task.isCancelled else { return }
            deliver(q, hits)
        }
    }
}

// MARK: - Download with progress

private final class Downloader: NSObject, URLSessionDownloadDelegate {
    private let dest: URL
    private let progress: (Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var moveError: Error?

    private init(dest: URL, progress: @escaping (Int64) -> Void) {
        self.dest = dest
        self.progress = progress
    }

    static func fetch(_ url: URL, to dest: URL, progress: @escaping (Int64) -> Void) async throws {
        let d = Downloader(dest: dest, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: d, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            d.continuation = c
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            moveError = NSError(domain: "Snag.Clip", code: 3, userInfo: [NSLocalizedDescriptionKey:
                "Couldn't download the search model (HTTP \(http.statusCode))."])
            return
        }
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: location, to: dest)
        } catch { moveError = error }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let e = error ?? moveError { continuation?.resume(throwing: e) } else { continuation?.resume() }
        continuation = nil
    }
}

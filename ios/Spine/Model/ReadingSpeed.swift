import Foundation
import Observation

/// One timed stretch of reading: how many words went by, and in how long.
nonisolated struct ReadingSample: Codable, Equatable, Hashable, Sendable {
    var id: String
    /// When it ended, in milliseconds since 1970, as JavaScript counts.
    var at: Double
    var words: Int
    var seconds: Double
    var lens: String
    var weight: Double
    /// Which piece it came from, as a docHash, never as its address.
    var doc: String?
}

/// What Spine knows of a reader's pace. Devices keep their own copy and merge.
nonisolated struct ReadingSpeedProfile: Codable, Equatable, Sendable {
    var v: Int = 1
    /// The last time the reader started over. Older samples don't count.
    var resetAt: Double = 0
    /// Newest first.
    var samples: [ReadingSample] = []
}

nonisolated struct ReadingSpeedEstimate: Equatable, Sendable {
    /// The pace in the piece asked about, or across everything without one.
    var wpm: Double
    var roundedWpm: Int
    /// The pace across everything.
    var accountWpm: Double
    var roundedAccountWpm: Int
    var sampleCount: Int
    var totalWords: Int
    var totalSeconds: Double
    /// Enough has been read for the pace to be called the reader's own.
    var personalized: Bool
    /// How far the account's pace has moved off the average reader's, 0 to 1.
    var confidence: Double
}

/// How fast this reader reads, worked out exactly as src/shared/reading-speed.js
/// does, so every paired device shows the same times. Change both together.
/// The estimate starts at the average adult pace and moves toward the
/// reader's own as samples come in.
nonisolated enum ReadingSpeed {
    /// Mean silent reading speed for adult nonfiction (Brysbaert, 2019).
    static let defaultWPM: Double = 238
    static let minWPM: Double = 70
    static let maxWPM: Double = 750

    static let minSampleWords = 40
    static let maxSampleWords = 900
    static let minSampleSeconds: Double = 5
    static let maxSampleSeconds: Double = 240

    /// How many words at the starting pace the first samples have to
    /// outweigh: the average reader's for the account, the account's for one
    /// document.
    static let priorWords: Double = 600
    static let docPriorWords: Double = 800

    static let maxSamples = 80
    static let recencyDecay: Double = 0.97
    static let personalMinWords = 250
    static let personalMinSamples = 2

    /// Outliers are measured in robust standard deviations from the median,
    /// on a log scale so that twice as fast is as far away as half as fast.
    /// The floor keeps a very steady reader's normal variation.
    static let madMinSamples = 6
    static let madScale: Double = 1.4826
    static let madMinLogScale: Double = 0.18
    static let huberK: Double = 2.0
    static let huberReject: Double = 3.8

    static let lensWeights: [String: Double] = ["read": 1.0, "supercut": 0.85, "skim": 0.5]

    // MARK: Samples

    /// FNV-1a, over the UTF-16 units JavaScript's strings are made of.
    static func docHash(_ url: String) -> String? {
        guard !url.isEmpty else { return nil }
        var hash: UInt32 = 0x811c9dc5
        for unit in url.utf16 {
            hash ^= UInt32(unit)
            hash = hash &* 0x01000193
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 8 - hex.count) + hex
    }

    /// A sample from the reader's page or another device. Nil unless it's
    /// believable.
    static func sanitizeSample(_ raw: [String: Any]) -> ReadingSample? {
        guard let id = raw["id"] as? String, let at = number(raw["at"]),
              let words = number(raw["words"]), let seconds = number(raw["seconds"]),
              (Double(minSampleWords)...Double(maxSampleWords)).contains(words) else { return nil }
        let lens: String
        switch raw["lens"] {
        case nil: lens = "read"
        case let name as String: lens = name
        default: return nil
        }
        let weight: Double
        switch raw["weight"] {
        case nil, is NSNull: weight = lensWeights[lens] ?? 1
        case let value:
            guard let value = number(value) else { return nil }
            weight = value
        }
        return sanitize(ReadingSample(id: id, at: at, words: Int(words.rounded()), seconds: seconds,
                                      lens: lens, weight: weight, doc: raw["doc"] as? String))
    }

    static func sanitize(_ sample: ReadingSample) -> ReadingSample? {
        guard !sample.id.isEmpty, sample.id.utf16.count <= 64,
              sample.at.isFinite, sample.at > 0,
              lensWeights[sample.lens] != nil, sample.weight.isFinite,
              (minSampleWords...maxSampleWords).contains(sample.words),
              (minSampleSeconds...maxSampleSeconds).contains(sample.seconds) else { return nil }
        var clean = sample
        clean.seconds = (sample.seconds * 10).rounded() / 10
        // The rounded pace, or a sample at the limit could pass here and be
        // dropped by the next device that reads it back.
        guard (minWPM...maxWPM).contains(60 * Double(clean.words) / clean.seconds) else { return nil }
        clean.weight = (min(1, max(0.1, sample.weight)) * 100).rounded() / 100
        if let doc = sample.doc, !isDocHash(doc) { clean.doc = nil }
        return clean
    }

    private static func isDocHash(_ text: String) -> Bool {
        text.utf8.count == 8 && text.utf8.allSatisfy {
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0)
        }
    }

    /// A finite number from JSON. True and false aren't numbers.
    private static func number(_ value: Any?) -> Double? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }

    // MARK: Profiles

    static func sanitizeProfile(_ profile: ReadingSpeedProfile) -> ReadingSpeedProfile {
        let resetAt = profile.resetAt.isFinite ? max(0, profile.resetAt.rounded(.down)) : 0
        var seen = Set<String>()
        let samples = profile.samples.compactMap(sanitize)
            .filter { $0.at >= resetAt }
            .sorted(by: newestFirst)
            .filter { seen.insert($0.id).inserted }
        return ReadingSpeedProfile(resetAt: resetAt, samples: Array(samples.prefix(maxSamples)))
    }

    static func sanitizeProfile(dictionary: [String: Any]) -> ReadingSpeedProfile {
        let samples = (dictionary["samples"] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap(sanitizeSample) }
        return sanitizeProfile(ReadingSpeedProfile(resetAt: number(dictionary["resetAt"]) ?? 0, samples: samples))
    }

    /// The latest reset wins and samples are a set, so devices can merge in
    /// any order, any number of times, and end up with the same profile.
    static func merge(_ a: ReadingSpeedProfile, _ b: ReadingSpeedProfile) -> ReadingSpeedProfile {
        let one = sanitizeProfile(a), two = sanitizeProfile(b)
        return sanitizeProfile(ReadingSpeedProfile(resetAt: max(one.resetAt, two.resetAt), samples: one.samples + two.samples))
    }

    /// Two copies of one ID should be identical, but if they aren't, every
    /// device has to pick the same one: the later in the order of their JSON.
    private static func newestFirst(_ a: ReadingSample, _ b: ReadingSample) -> Bool {
        if a.at != b.at { return a.at > b.at }
        if a.id != b.id { return b.id.utf16.lexicographicallyPrecedes(a.id.utf16) }
        return json(b).utf16.lexicographicallyPrecedes(json(a).utf16)
    }

    /// The end of a sample as JSON.stringify writes it, after its ID and time.
    private static func json(_ sample: ReadingSample) -> String {
        func text(_ value: Double) -> String { value == value.rounded() ? String(Int(value)) : String(value) }
        return "\(sample.words),\"seconds\":\(text(sample.seconds)),\"lens\":\"\(sample.lens)\",\"weight\":\(text(sample.weight))"
            + (sample.doc.map { ",\"doc\":\"\($0)\"}" } ?? "}")
    }

    // MARK: The estimate

    /// `doc` is a docHash. With it, `wpm` leans toward this reader's pace in
    /// that piece, while `accountWpm` stays their pace across everything.
    static func estimate(_ profile: ReadingSpeedProfile, doc: String? = nil) -> ReadingSpeedEstimate {
        let samples = sanitizeProfile(profile).samples
        let account = blend(samples, priorWords: priorWords, priorWpm: defaultWPM)
        var wpm = account.wpm
        if let doc, !doc.isEmpty {
            // Judge the piece's samples against each other. A dense paper read
            // at half the usual pace is an outlier for the account, but not
            // for itself.
            let usual = 60 / account.wpm
            let own = samples.filter { $0.doc == doc && (0.4 * usual...2.5 * usual).contains(pace($0)) }
            if !own.isEmpty { wpm = blend(own, priorWords: docPriorWords, priorWpm: account.wpm).wpm }
        }
        let totalWords = samples.reduce(0) { $0 + $1.words }
        return ReadingSpeedEstimate(
            wpm: wpm,
            roundedWpm: Int(wpm.rounded()),
            accountWpm: account.wpm,
            roundedAccountWpm: Int(account.wpm.rounded()),
            sampleCount: samples.count,
            totalWords: totalWords,
            totalSeconds: samples.reduce(0) { $0 + $1.seconds },
            personalized: samples.count >= personalMinSamples && totalWords >= personalMinWords,
            confidence: min(1, account.words / (account.words + priorWords))
        )
    }

    private static func pace(_ sample: ReadingSample) -> Double { sample.seconds / Double(sample.words) }

    /// Total words over total time, with a starting pace mixed in as if the
    /// reader had already read `priorWords` at it. Samples come newest first:
    /// each counts a little less than the one before it, and outliers count
    /// less again or not at all.
    private static func blend(_ samples: [ReadingSample], priorWords: Double, priorWpm: Double) -> (words: Double, wpm: Double) {
        let factors = robustFactors(samples.map(pace))
        var words = 0.0, seconds = 0.0
        for (rank, sample) in samples.enumerated() {
            let weight = sample.weight * pow(recencyDecay, Double(rank)) * factors[rank]
            words += weight * Double(sample.words)
            seconds += weight * sample.seconds
        }
        let wpm = 60 * (priorWords + words) / (60 * priorWords / priorWpm + seconds)
        return (words, min(maxWPM, max(minWPM, wpm)))
    }

    private static func robustFactors(_ paces: [Double]) -> [Double] {
        guard paces.count >= madMinSamples else { return paces.map { _ in 1 } }
        let logs = paces.map { Foundation.log($0) }
        let center = median(logs)
        let scale = max(median(logs.map { abs($0 - center) }) * madScale, madMinLogScale)
        return logs.map {
            let z = abs($0 - center) / scale
            return z <= huberK ? 1 : z <= huberReject ? huberK / z : 0
        }
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    // MARK: Minutes

    private static func valid(_ wpm: Double) -> Double {
        wpm.isFinite && wpm > 0 ? min(maxWPM, max(minWPM, wpm)) : defaultWPM
    }

    static func minutes(words: Int, wpm: Double = defaultWPM) -> Int {
        max(1, Int((Double(words) / valid(wpm)).rounded()))
    }

    /// For a time worked out at the average pace, like a book's paths.
    static func scaleMinutes(_ baseMinutes: Int, wpm: Double = defaultWPM) -> Int {
        max(1, Int((Double(baseMinutes) * (defaultWPM / valid(wpm))).rounded()))
    }

    static func minutesLeft(words: Int, progress: Double, wpm: Double = defaultWPM) -> Int {
        let done = progress.isFinite ? min(1, max(0, progress)) : 0
        return max(1, Int((max(0, Double(words) * (1 - done)) / valid(wpm)).rounded()))
    }
}

/// The reader's own pace, learned on this device and merged with the paired ones.
@Observable
final class ReadingSpeedStore {
    static let shared = ReadingSpeedStore()

    private(set) var profile: ReadingSpeedProfile {
        didSet { estimate = ReadingSpeed.estimate(profile) }
    }
    private(set) var estimate: ReadingSpeedEstimate
    @ObservationIgnored private let fileURL: URL

    init(fileURL: URL = AppGroup.container.appendingPathComponent("reading-speed.json")) {
        self.fileURL = fileURL
        let saved = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(ReadingSpeedProfile.self, from: $0) }
        let profile = ReadingSpeed.sanitizeProfile(saved ?? ReadingSpeedProfile())
        self.profile = profile
        estimate = ReadingSpeed.estimate(profile)
    }

    /// The pace across everything, or the average one while learning is off.
    var activeWPM: Double { activeWPM(enabled: ReaderSettings.shared.learnReadingSpeed) }

    func activeWPM(enabled: Bool) -> Double {
        enabled ? estimate.accountWpm : ReadingSpeed.defaultWPM
    }

    /// The pace to time a piece at: the reader's own in it, once they've read
    /// some of it, or else their usual one.
    func effectiveWPM(for url: URL? = nil, enabled: Bool = ReaderSettings.shared.learnReadingSpeed) -> Double {
        guard enabled else { return ReadingSpeed.defaultWPM }
        // Most pieces in a library have never been timed: spare them the work.
        guard let url, profile.samples.contains(where: { $0.doc != nil }) else { return estimate.accountWpm }
        return ReadingSpeed.estimate(profile, doc: ReadingSpeed.docHash(Canonical.syncURL(url).absoluteString)).wpm
    }

    /// Keeps a sample from the reader's page. False if it isn't believable.
    @discardableResult
    func record(raw: [String: Any]) -> Bool {
        guard let sample = ReadingSpeed.sanitizeSample(raw) else { return false }
        profile = ReadingSpeed.merge(profile, ReadingSpeedProfile(samples: [sample]))
        save()
        LibrarySync.shared.schedule()
        return true
    }

    /// Starts over from the average pace, on every paired device.
    func reset(now: Date = Date()) {
        profile = ReadingSpeedProfile(resetAt: (now.timeIntervalSince1970 * 1000).rounded(.down))
        save()
        LibrarySync.shared.schedule()
    }

    /// As on a new install, with nothing for sync to pass on. For tests.
    func erase() {
        profile = ReadingSpeedProfile()
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// What sync sends, or nil with nothing to say. A reset with no samples
    /// yet still counts: the other devices need to hear of it.
    func syncPayload() -> [String: Any]? {
        guard !profile.samples.isEmpty || profile.resetAt > 0 else { return nil }
        let samples = profile.samples.map { sample in
            var item: [String: Any] = ["id": sample.id, "at": sample.at, "words": sample.words, "seconds": sample.seconds,
                                       "lens": sample.lens, "weight": sample.weight]
            item["doc"] = sample.doc
            return item
        }
        return ["v": 1, "resetAt": profile.resetAt, "samples": samples]
    }

    /// Merges what another device learned. True if anything changed here.
    func applySynced(_ raw: [String: Any]) -> Bool {
        let merged = ReadingSpeed.merge(profile, ReadingSpeed.sanitizeProfile(dictionary: raw))
        guard merged != profile else { return false }
        profile = merged
        save()
        return true
    }

    private func save() {
        do {
            try JSONEncoder().encode(profile)
                .write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            log.error("The reading speed couldn’t be saved: \(error.localizedDescription, privacy: .public)")
        }
    }
}

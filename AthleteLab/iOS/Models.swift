import Foundation
import Security

enum SportKind: String, CaseIterable, Identifiable {
    case swimming = "Natación"
    case cycling = "Ciclismo"
    case running = "Carrera"
    case strength = "Fuerza"
    case activity = "Actividad"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .swimming: "figure.pool.swim"
        case .cycling: "figure.outdoor.cycle"
        case .strength: "dumbbell.fill"
        case .running, .activity: "figure.run"
        }
    }

    init(sportName: String) {
        self = SportKind(rawValue: sportName) ?? .activity
    }
}

enum IntegrationProvider: String, CaseIterable, Identifiable {
    case fatsecret
    case hevy
    case strava

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fatsecret: "FatSecret"
        case .hevy: "Hevy"
        case .strava: "Strava"
        }
    }

    var symbol: String {
        switch self {
        case .fatsecret: "fork.knife"
        case .hevy: "dumbbell.fill"
        case .strava: "figure.run"
        }
    }

    var oauthHost: String? {
        switch self {
        case .fatsecret: "authentication.fatsecret.com"
        case .strava: "www.strava.com"
        case .hevy: nil
        }
    }
}

struct Session: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var sport: String
    var date: Date
    var minutes: Double
    var distance: Double?
    var source: String
    var detail: String
    var calories: Double? = nil
    var averageHR: Double? = nil
    var maximumHR: Double? = nil
    var recordedEnd: Date? = nil
    var recordingSource: String? = nil
    var externalIdentifier: String? = nil

    var sportKind: SportKind { SportKind(sportName: sport) }
    var symbol: String { sportKind.symbol }
}

struct Meal: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var calories: Double
    var protein: Double
    var carbs: Double
    var fat: Double
    var mealType: String? = nil
    var servingDescription: String? = nil

    var category: MealCategory { MealCategory(rawValue: (mealType ?? "").lowercased()) ?? .other }
}

enum MealCategory: String, CaseIterable, Identifiable {
    case breakfast, lunch, dinner, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .breakfast: "Desayuno"
        case .lunch: "Comida"
        case .dinner: "Cena"
        case .other: "Tentempiés"
        }
    }

    var symbol: String {
        switch self {
        case .breakfast: "sunrise"
        case .lunch: "sun.max"
        case .dinner: "moon"
        case .other: "carrot"
        }
    }
}

struct NutritionTotals {
    var calories = 0.0
    var protein = 0.0
    var carbs = 0.0
    var fat = 0.0

    init(_ meals: [Meal]) {
        for meal in meals {
            calories += meal.calories
            protein += meal.protein
            carbs += meal.carbs
            fat += meal.fat
        }
    }

    static func progress(_ value: Double, toward goal: Double) -> Double? {
        guard value.isFinite, goal.isFinite, goal > 0 else { return nil }
        return min(max(value / goal, 0), 1)
    }
}

// Only confirmed provider responses enter this bounded local diary cache.
final class NutritionDiaryCache {
    struct Entry: Codable {
        var meals: [Meal]
        var savedAt: Date
    }

    private let file: URL
    private let capacity: Int
    private var days: [String: Entry]

    init(
        file: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("nutrition-diary-v1.json"),
        capacity: Int = 120
    ) {
        self.file = file
        self.capacity = capacity
        #if os(iOS)
        if FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
        }
        #endif
        days = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: file))) ?? [:]
    }

    static func dayKey(_ day: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    func meals(for key: String) -> [Meal]? { days[key]?.meals }

    func save(_ meals: [Meal], for key: String, now: Date = .now) {
        days[key] = Entry(meals: meals, savedAt: now)
        for evicted in days.sorted(by: { $0.value.savedAt > $1.value.savedAt }).dropFirst(capacity).map(\.key) {
            days.removeValue(forKey: evicted)
        }
        persist()
    }

    var exportedDays: [String: [Meal]] { days.mapValues(\.meals) }

    func removeAll() { try? erase() }

    func erase() throws {
        days.removeAll()
        do { try FileManager.default.removeItem(at: file) }
        catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(days) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try? data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try? data.write(to: file, options: .atomic)
        #endif
    }
}

/// File-backed storage for the user's training plan (replaces storing large JSON blobs in UserDefaults).
final class TrainingPlanStore {
    private let file: URL

    init(
        file: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AthleteLab", isDirectory: true)
            .appendingPathComponent("training-plan-v1.json")
    ) {
        self.file = file
    }

    func load(migratingFrom defaults: UserDefaults = .standard) -> [Session] {
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode([Session].self, from: data) {
            return decoded
        }
        // One-time migration from legacy UserDefaults storage.
        if let legacy = defaults.data(forKey: "plan"),
           let decoded = try? JSONDecoder().decode([Session].self, from: legacy) {
            save(decoded)
            defaults.removeObject(forKey: "plan")
            return decoded
        }
        return []
    }

    func save(_ sessions: [Session]) {
        guard let data = try? JSONEncoder().encode(sessions) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try? data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try? data.write(to: file, options: .atomic)
        #endif
    }
}

struct NutritionResponse: Codable {
    var meals: [Meal]
    var mealStatus: String
    var connected: Bool
    var error: String?
}

enum MetricReadingTime: Equatable {
    case recordedAt(Date)
    case interval(start: Date, end: Date, label: String)

    func formatted(relativeTo now: Date = .now, calendar: Calendar = .current) -> String {
        switch self {
        case .recordedAt(let date):
            if calendar.isDate(date, inSameDayAs: now) {
                return "Hoy · " + date.formatted(.dateTime.hour().minute())
            }
            if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
               calendar.isDate(date, inSameDayAs: yesterday) {
                return "Ayer · " + date.formatted(.dateTime.hour().minute())
            }
            return date.formatted(.dateTime.day().month(.abbreviated))
        case .interval(_, _, let label):
            return label
        }
    }
}

struct Metric: Identifiable, Equatable {
    var id: String
    var value: Double
    var unit: String
    var symbol: String
    var readingTime: MetricReadingTime? = nil
}

struct RemoteData: Codable {
    var sessions: [Session]
    var meals: [Meal]
    var connections: [String: Bool]
    var warnings: [String]
    var mealStatus: String? = nil
    var hevyStatus: String? = nil
    var hevyLastImportAt: String? = nil
    var stravaStatus: String? = nil
}

enum Vault {
    private static func query(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "AthleteLab",
            kSecAttrAccount as String: key
        ]
    }

    static func read(_ key: String) throws -> Data? {
        var lookup = query(key)
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw OSStatusError(status) }
        return data
    }

    static func get(_ key: String) -> String {
        guard let value = try? read(key) else { return "" }
        return String(decoding: value, as: UTF8.self)
    }

    static func set(_ value: String, _ key: String) throws {
        try write(value.isEmpty ? nil : Data(value.utf8), for: key)
    }

    static func write(_ value: Data?, for key: String) throws {
        let match = query(key)
        guard let value else {
            let status = SecItemDelete(match as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw OSStatusError(status) }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: value,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(match as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = match.merging(attributes) { _, new in new }
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw OSStatusError(added) }
        } else if status != errSecSuccess {
            throw OSStatusError(status)
        }
    }

    private struct OSStatusError: Error {
        let status: OSStatus
        init(_ status: OSStatus) { self.status = status }
    }
}

enum SourceSyncState: Equatable {
    case disconnected, waiting, syncing, current, empty, cached, failed

    var title: String {
        switch self {
        case .disconnected: "Sin conexión"
        case .waiting: "Pendiente de lectura"
        case .syncing: "Actualizando"
        case .current: "Datos actualizados"
        case .empty: "Sin datos disponibles"
        case .cached: "Mostrando datos guardados"
        case .failed: "No se pudo actualizar"
        }
    }
}

struct HeartPoint: Identifiable, Codable {
    var seconds: Double
    var bpm: Double
    var id: Double { seconds }

    static func nearest(in sorted: [HeartPoint], to seconds: Double) -> HeartPoint? {
        guard !sorted.isEmpty else { return nil }
        var lower = 0
        var upper = sorted.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if sorted[middle].seconds < seconds { lower = middle + 1 } else { upper = middle }
        }
        if lower == 0 { return sorted.first }
        if lower == sorted.count { return sorted.last }
        return seconds - sorted[lower - 1].seconds <= sorted[lower].seconds - seconds
            ? sorted[lower - 1]
            : sorted[lower]
    }
}

struct RoutePoint: Codable {
    var latitude: Double
    var longitude: Double
}

struct ActivityDetail: Codable {
    var heartSource: String? = nil
    var calories: Double? = nil
    var averageHR: Double? = nil
    var maximumHR: Double? = nil
    var heart: [HeartPoint] = []
    var route: [RoutePoint] = []
}

struct WeightPoint: Identifiable {
    var date: Date
    var kg: Double
    var id: Date { date }
}

enum DashboardMath {
    static func week(containing date: Date, calendar: Calendar = .current) -> DateInterval {
        var c = calendar
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        return c.dateInterval(of: .weekOfYear, for: date)!
    }

    static func kilometres(_ sessions: [Session], in interval: DateInterval) -> Double {
        sessions
            .filter { $0.date >= interval.start && $0.date < interval.end }
            .reduce(0) { $0 + max(0, $1.distance ?? 0) / 1000 }
    }

    static func mergedHours(_ intervals: [DateInterval]) -> Double {
        var end = Date.distantPast
        var seconds = 0.0
        for interval in intervals.sorted(by: { $0.start < $1.start }) where interval.end > end {
            seconds += interval.end.timeIntervalSince(max(interval.start, end))
            end = interval.end
        }
        return seconds / 3600
    }
}

struct TrainingStep: Identifiable {
    let number: Int
    let text: String
    var id: Int { number }
}

struct TrainingText {
    let steps: [TrainingStep]
    let notes: [String]

    init(_ raw: String) {
        let cleaned = raw
            .replacingOccurrences(of: "(?m)^ATHLETE LAB[^\\n]*(?:\\n|$)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?m)^TU ENTRENAMIENTO\\s*\\n?", with: "", options: .regularExpression)
            .replacingOccurrences(of: " · Hora de Madrid", with: "")
        var steps: [TrainingStep] = []
        var notes: [String] = []
        for paragraph in cleaned.components(separatedBy: "\n\n") {
            let text = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            // The session header already presents the local time; don't repeat it in the exercises.
            let lines = text.components(separatedBy: "\n").filter {
                !$0.range(of: "^\\d{2}:\\d{2}[–—-]\\d{2}:\\d{2}$", options: .regularExpression).isSome
            }
            let value = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            if let range = value.range(of: "^\\d+[.\\-]\\s+", options: .regularExpression) {
                let number = Int(value[range].filter(\.isNumber)) ?? steps.count + 1
                steps.append(TrainingStep(number: number, text: Self.capitalizingSentences(String(value[range.upperBound...]))))
            } else {
                notes.append(Self.capitalizingSentences(value))
            }
        }
        self.steps = steps
        self.notes = notes
    }

    private static let sentenceStart = try! NSRegularExpression(
        pattern: #"(?m)(?:^|(?<=[.!?…])\s+)[ \t¿¡«“"(']*\p{Ll}"#
    )

    private static func capitalizingSentences(_ value: String) -> String {
        var result = value
        for match in sentenceStart.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            let initial = result.index(before: range.upperBound)
            result.replaceSubrange(initial..<range.upperBound, with: result[initial].uppercased())
        }
        return result
    }

    var preview: String {
        let exerciseText = steps.map { "\($0.number)- \($0.text)" }.joined(separator: "\n")
        return exerciseText.isEmpty ? notes.joined(separator: "\n\n") : exerciseText
    }
}

private extension Optional {
    var isSome: Bool { self != nil }
}

struct HeartReading {
    let date: Date
    let bpm: Double
    let source: String
}

enum HeartTimeline {
    static func select(_ readings: [HeartReading], start: Date, end: Date, preferred: String) -> [HeartReading] {
        let groups = Dictionary(
            grouping: readings.filter { $0.date >= start && $0.date < end && $0.bpm.isFinite && $0.bpm > 0 },
            by: \.source
        )
        // One source only: avoid interleaving watch and chest-strap readings.
        let keys = groups.keys.sorted { a, b in
            let aPreferred = a.hasPrefix(preferred + "|")
            let bPreferred = b.hasPrefix(preferred + "|")
            if aPreferred != bPreferred { return aPreferred }
            if groups[a]!.count != groups[b]!.count { return groups[a]!.count > groups[b]!.count }
            return a < b
        }
        guard let key = keys.first else { return [] }
        var used = Set<Date>()
        return groups[key]!.sorted { $0.date < $1.date }.filter { used.insert($0.date).inserted }
    }
}

struct ConnectionNotice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

// Presentation-only grouping: imported originals remain intact.
enum SessionDeduplication {
    static func grouped(_ records: [Session]) -> [Session] {
        let ordered = records.sorted { a, b in
            if rank(a) != rank(b) { return rank(a) > rank(b) }
            if a.date != b.date { return a.date < b.date }
            return a.id < b.id
        }
        var groups: [[Session]] = []
        for item in ordered {
            if let index = groups.firstIndex(where: { group in
                group.contains(where: { $0.id == item.id }) || group.allSatisfy { sameWorkout($0, item) }
            }) {
                groups[index].append(item)
            } else {
                groups.append([item])
            }
        }
        return groups.map { group in
            var chosen = group[0]
            // Fill missing fields only; never sum copies or replace the chosen timing.
            for other in group.dropFirst() {
                if chosen.distance == nil { chosen.distance = other.distance }
                if chosen.calories == nil { chosen.calories = other.calories }
                if chosen.averageHR == nil { chosen.averageHR = other.averageHR }
                if chosen.maximumHR == nil { chosen.maximumHR = other.maximumHR }
                if other.detail.count > chosen.detail.count { chosen.detail = other.detail }
                if chosen.title == chosen.sport && other.title != other.sport { chosen.title = other.title }
            }
            return chosen
        }.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
    }

    private static func generic(_ value: String) -> Bool {
        ["actividad", "workout", "other"].contains(value.lowercased())
    }

    private static func rank(_ session: Session) -> Int {
        (generic(session.sport) ? 0 : 100)
            + (session.source.hasPrefix("Salud") ? 20 : 0)
            + (session.averageHR != nil ? 4 : 0)
            + (session.calories != nil ? 2 : 0)
            + (session.distance != nil ? 1 : 0)
    }

    static func sameWorkout(_ a: Session, _ b: Session) -> Bool {
        if a.id == b.id { return true }
        guard a.sport == b.sport || generic(a.sport) || generic(b.sport) else { return false }
        guard a.minutes.isFinite, b.minutes.isFinite, a.minutes > 0, b.minutes > 0 else { return false }
        let delta = abs(a.date.timeIntervalSince(b.date))
        guard delta <= 60 else { return false }
        let sameSource = (a.recordingSource ?? a.source) == (b.recordingSource ?? b.source)
        if let externalA = a.externalIdentifier, let externalB = b.externalIdentifier, externalA == externalB, sameSource {
            return true
        }
        // Distinct entries from the same recorder need effectively identical starts.
        guard !sameSource || delta <= 3 else { return false }
        let endA = a.recordedEnd ?? a.date.addingTimeInterval(a.minutes * 60)
        let endB = b.recordedEnd ?? b.date.addingTimeInterval(b.minutes * 60)
        let lengthA = endA.timeIntervalSince(a.date)
        let lengthB = endB.timeIntervalSince(b.date)
        guard lengthA > 0, lengthB > 0 else { return false }
        let overlap = min(endA, endB).timeIntervalSince(max(a.date, b.date))
        guard overlap / min(lengthA, lengthB) >= 0.8 else { return false }
        // Large disagreements stay separate. Paused time and generic sport labels may differ.
        guard min(lengthA, lengthB) / max(lengthA, lengthB) >= 0.65 else { return false }
        if let da = a.distance, let db = b.distance, da > 0, db > 0 {
            guard abs(da - db) <= max(100, max(da, db) * 0.08) else { return false }
        }
        return true
    }
}

enum PlannedSessionMatching {
    private struct Candidate {
        let plan: Session
        let activity: Session
        let score: Double
    }

    static func matches(
        planned: [Session],
        recorded: [Session],
        calendar: Calendar = .current,
        overrides: [String: String] = [:]
    ) -> [String: Session] {
        var result: [String: Session] = [:]
        var used: Set<String> = []
        for plan in planned.sorted(by: { $0.id < $1.id }) {
            guard let id = overrides[plan.id], !id.isEmpty,
                  let activity = recorded.first(where: {
                      $0.id == id && $0.sport == plan.sport && calendar.isDate($0.date, inSameDayAs: plan.date)
                  }),
                  used.insert(id).inserted else { continue }
            result[plan.id] = activity
        }
        var candidates: [Candidate] = []
        for plan in planned where overrides[plan.id] == nil && plan.minutes.isFinite && plan.minutes > 0 {
            for activity in recorded where activity.sport == plan.sport && activity.minutes.isFinite {
                guard calendar.isDate(plan.date, inSameDayAs: activity.date),
                      activity.minutes >= max(1, plan.minutes * 0.4) else { continue }
                if let target = plan.distance, let distance = activity.distance, target > 0, distance > 0,
                   distance < target * 0.4 { continue }
                let startDifference = abs(plan.date.timeIntervalSince(activity.date)) / 60
                let durationDifference = abs(plan.minutes - activity.minutes)
                candidates.append(Candidate(
                    plan: plan,
                    activity: activity,
                    score: startDifference + min(durationDifference, 60)
                ))
            }
        }
        for candidate in candidates.sorted(by: {
            if $0.score != $1.score { return $0.score < $1.score }
            if $0.plan.id != $1.plan.id { return $0.plan.id < $1.plan.id }
            return $0.activity.id < $1.activity.id
        }) {
            guard result[candidate.plan.id] == nil, used.insert(candidate.activity.id).inserted else { continue }
            result[candidate.plan.id] = candidate.activity
        }
        return result
    }
}

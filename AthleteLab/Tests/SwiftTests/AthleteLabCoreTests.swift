import XCTest
@testable import AthleteLabCore

final class AthleteLabCoreTests: XCTestCase {
    private let baseStart = ISO8601DateFormatter().date(from: "2026-11-13T06:41:00Z")!

    private func makeSession(
        _ id: String,
        _ sport: String,
        _ minutes: Double,
        offset: Double = 0,
        source: String = "Salud · Watch",
        distance: Double? = nil
    ) -> Session {
        Session(
            id: id,
            title: sport,
            sport: sport,
            date: baseStart.addingTimeInterval(offset),
            minutes: minutes,
            distance: distance,
            source: source,
            detail: "",
            calories: id == "strength" ? 222 : 181
        )
    }

    func testNutritionTotalsAndCache() throws {
        let raw = #"""
        [
          {"id":"1","title":"Pan","calories":200,"protein":10,"carbs":30,"fat":4,"mealType":"breakfast","servingDescription":"2 rebanadas"},
          {"id":"2","title":"Leche","calories":50,"protein":3,"carbs":5,"fat":2,"mealType":"Breakfast"},
          {"id":"3","title":"Comida","calories":400,"protein":20,"carbs":50,"fat":10,"mealType":"lunch"},
          {"id":"4","title":"Cena","calories":300,"protein":30,"carbs":20,"fat":12,"mealType":"dinner"},
          {"id":"5","title":"Sin clasificar","calories":100,"protein":5,"carbs":10,"fat":3}
        ]
        """#
        let meals = try JSONDecoder().decode([Meal].self, from: Data(raw.utf8))
        XCTAssertEqual(meals[4].category, .other)
        XCTAssertEqual(meals[0].servingDescription, "2 rebanadas")

        let breakfast = NutritionTotals(meals.filter { $0.category == .breakfast })
        XCTAssertEqual(breakfast.calories, 250)
        XCTAssertEqual(breakfast.protein, 13)

        let totals = NutritionTotals(meals)
        XCTAssertEqual(totals.calories, 1050)
        XCTAssertEqual(totals.protein, 68)
        XCTAssertEqual(totals.carbs, 115)
        XCTAssertEqual(totals.fat, 31)

        let groupedSum = MealCategory.allCases
            .map { category in NutritionTotals(meals.filter { $0.category == category }).calories }
            .reduce(0, +)
        XCTAssertEqual(groupedSum, totals.calories)

        XCTAssertNil(NutritionTotals.progress(1207, toward: 0))
        XCTAssertEqual(NutritionTotals.progress(0, toward: 100), 0)
        XCTAssertEqual(NutritionTotals.progress(110, toward: 100), 1)
        XCTAssertNil(NutritionTotals.progress(10, toward: .nan))

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        let cache = NutritionDiaryCache(file: file, capacity: 2)
        XCTAssertNil(cache.meals(for: "2026-11-13"))
        cache.save(meals, for: "2026-11-13", now: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(NutritionDiaryCache(file: file).meals(for: "2026-11-13")?.count, 5)
        cache.save([], for: "2026-11-14", now: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(cache.meals(for: "2026-11-14")?.isEmpty, true)
        cache.save([meals[0]], for: "2026-11-15", now: Date(timeIntervalSince1970: 3))
        XCTAssertNil(cache.meals(for: "2026-11-13"))
        XCTAssertEqual(cache.meals(for: "2026-11-15")?.first?.calories, 200)
        cache.removeAll()
        XCTAssertNil(NutritionDiaryCache(file: file).meals(for: "2026-11-15"))

        var madrid = Calendar(identifier: .gregorian)
        madrid.timeZone = TimeZone(identifier: "Europe/Madrid")!
        let late = ISO8601DateFormatter().date(from: "2026-11-14T23:30:00Z")!
        XCTAssertEqual(NutritionDiaryCache.dayKey(late, calendar: madrid), "2026-11-15")
    }

    func testTrainingPlanStorePersistenceAndMigration() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = dir.appendingPathComponent("training-plan-v1.json")
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "AthleteLabTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacySession = makeSession("plan-1", "Carrera", 45, source: "Plan personal")
        defaults.set(try JSONEncoder().encode([legacySession]), forKey: "plan")

        let store = TrainingPlanStore(file: file)
        let migrated = store.load(migratingFrom: defaults)
        XCTAssertEqual(migrated, [legacySession])
        XCTAssertNil(defaults.data(forKey: "plan"))
        XCTAssertEqual(store.load(migratingFrom: defaults), [legacySession])
    }

    func testSessionDeduplication() {
        let strength = makeSession("strength", "Fuerza", 42 + 55.0 / 60, offset: 0, source: "Salud · Hevy")
        let generic = makeSession("generic", "Actividad", 30 + 35.0 / 60, offset: 20)
        let one = SessionDeduplication.grouped([generic, strength])
        XCTAssertEqual(one.count, 1)
        XCTAssertEqual(one[0].id, "strength")
        XCTAssertEqual(one[0].calories, 222)

        let bike = makeSession("bike", "Ciclismo", 60, offset: 7200, source: "Salud · iGPS", distance: 25000)
        let bikeCopy = makeSession("bike-copy", "Ciclismo", 58, offset: 7225, source: "Strava", distance: 25100)
        let grouped = SessionDeduplication.grouped([strength, generic, bike, bikeCopy])
        XCTAssertEqual(grouped.count, 2)
        XCTAssertEqual(grouped.compactMap(\.distance).reduce(0, +), 25000)

        XCTAssertEqual(SessionDeduplication.grouped([bike, bike]).count, 1)
        XCTAssertEqual(SessionDeduplication.grouped([makeSession("run", "Carrera", 40), makeSession("ride", "Ciclismo", 40)]).count, 2)
        XCTAssertEqual(SessionDeduplication.grouped([makeSession("a", "Ciclismo", 60, source: "A", distance: 20000), makeSession("b", "Ciclismo", 60, source: "B", distance: 100000)]).count, 2)

        var paused = makeSession("pause", "Fuerza", 30, source: "Hevy")
        paused.recordedEnd = baseStart.addingTimeInterval(3600)
        var elapsed = makeSession("elapsed", "Fuerza", 60, source: "Salud · Watch")
        elapsed.recordedEnd = paused.recordedEnd
        XCTAssertEqual(SessionDeduplication.grouped([paused, elapsed]).count, 1)

        let expected = grouped.map(\.id)
        for _ in 0..<10 {
            XCTAssertEqual(SessionDeduplication.grouped([strength, generic, bike, bikeCopy].shuffled()).map(\.id), expected)
        }
    }

    func testPlannedSessionMatchingAndHeartPoint() {
        let strength = makeSession("strength", "Fuerza", 42, offset: 0, source: "Salud · Hevy")
        let bike = makeSession("bike", "Ciclismo", 60, offset: 7200, source: "Salud · iGPS", distance: 25000)
        let earlyPlan = makeSession("early-plan", "Fuerza", 30, offset: -1800)
        let latePlan = makeSession("late-plan", "Fuerza", 45, offset: 7200)
        let lateRecord = makeSession("late-workout", "Fuerza", 42, offset: 7300)

        let linked = PlannedSessionMatching.matches(planned: [earlyPlan, latePlan], recorded: [lateRecord, strength, bike])
        XCTAssertEqual(linked[earlyPlan.id]?.id, strength.id)
        XCTAssertEqual(linked[latePlan.id]?.id, lateRecord.id)

        let corrected = PlannedSessionMatching.matches(
            planned: [earlyPlan, latePlan],
            recorded: [strength, lateRecord],
            overrides: [earlyPlan.id: lateRecord.id, latePlan.id: ""]
        )
        XCTAssertEqual(corrected.count, 1)
        XCTAssertEqual(corrected[earlyPlan.id]?.id, lateRecord.id)

        let samples = [HeartPoint(seconds: 5, bpm: 101), HeartPoint(seconds: 13, bpm: 118), HeartPoint(seconds: 28, bpm: 112)]
        XCTAssertNil(HeartPoint.nearest(in: [], to: 10))
        XCTAssertEqual(HeartPoint.nearest(in: samples, to: 0)?.bpm, 101)
        XCTAssertEqual(HeartPoint.nearest(in: samples, to: 9)?.bpm, 101)
        XCTAssertEqual(HeartPoint.nearest(in: samples, to: 13)?.bpm, 118)
        XCTAssertEqual(HeartPoint.nearest(in: samples, to: 40)?.bpm, 112)
    }

    func testMetricReadingTimeFormatting() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
        let now = ISO8601DateFormatter().date(from: "2026-11-14T15:00:00Z")!
        let earlierToday = ISO8601DateFormatter().date(from: "2026-11-14T08:30:00Z")!
        let yesterday = ISO8601DateFormatter().date(from: "2026-11-13T07:15:00Z")!
        let fiveDaysAgo = ISO8601DateFormatter().date(from: "2026-11-09T09:00:00Z")!

        XCTAssertTrue(MetricReadingTime.recordedAt(earlierToday).formatted(relativeTo: now, calendar: calendar).hasPrefix("Hoy · "))
        XCTAssertTrue(MetricReadingTime.recordedAt(yesterday).formatted(relativeTo: now, calendar: calendar).hasPrefix("Ayer · "))
        let olderLabel = MetricReadingTime.recordedAt(fiveDaysAgo).formatted(relativeTo: now, calendar: calendar)
        XCTAssertFalse(olderLabel.hasPrefix("Hoy"))
        XCTAssertFalse(olderLabel.hasPrefix("Ayer"))

        let sleepInterval = MetricReadingTime.interval(
            start: now.addingTimeInterval(-86400),
            end: now,
            label: "Últimas 24 h"
        )
        XCTAssertEqual(sleepInterval.formatted(relativeTo: now, calendar: calendar), "Últimas 24 h")
    }
}

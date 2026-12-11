import SwiftUI
import HealthKit
import AuthenticationServices
import Security

@MainActor final class Model: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published var selectedDay = Calendar.current.startOfDay(for: Date.now)
    @Published var nightSleepHours: Double?
    @Published var nightDate: Date?
    @Published var weights: [WeightPoint] = []
    @Published var mealsDay: Date?
    @Published var nutritionBusy = false
    @Published var nutritionError: String?
    let nutritionCache = NutritionDiaryCache()
    private let planStore = TrainingPlanStore()
    private var nutritionRevision = 0
    @Published var hevyPairingPresented = false
    @Published var hevyLastImportAt: String?
    @Published var nutritionSource: String?
    @Published var liveHeart: Double?
    var mirrored: HKWorkoutSession?
    @Published var sessions: [Session] = [] { didSet { groupedSessions = nil } }
    private var groupedSessions: [Session]?
    @Published var meals: [Meal] = []
    @Published var metrics: [Metric] = []
    @Published var connections: [String: Bool] = [:]
    static let providers = IntegrationProvider.allCases.map(\.rawValue)
    @Published var sourceStates: [String: SourceSyncState] = [:]
    @Published var changingProviders: Set<String> = []
    @Published var erasingDevice = false
    var providerAccessPaused = UserDefaults.standard.bool(forKey: "providerAccessPaused")

    static let privateSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
    }()

    @Published var healthReadingEnabled = UserDefaults.standard.bool(forKey: "healthSetupCompleted")
    @Published private(set) var manualMatches: [String: String] = [:]
    var providerRevisions: [String: Int] = [:]
    var healthRevision = 0
    private var healthAuthorizationInProgress = false
    private var healthRefreshDebounceTask: Task<Void, Never>?
    @Published var connectionNotice: ConnectionNotice?
    private var readingHealth = false
    private var syncRequested = false
    @Published var message = "Conecta tus fuentes para empezar."
    @Published var busy = false
    @Published var lastSync: Date?
    @Published var plan: [Session] = []
    @Published var completed: Set<String> = []
    let health = HKHealthStore()
    var observers: [HKObserverQuery] = []
    var auth: ASWebAuthenticationSession?
    var server: String { AppConfiguration.apiBaseURL }
    var providerSessionTask: Task<Void, Error>?
    var heartSummaryCache: [UUID: (Double, Double)] = [:]

    override init() {
        super.init()
        showCachedNutrition()
        if healthReadingEnabled { observeHealth() }
        if let data = try? Vault.read("manualMatches") {
            manualMatches = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
        }
        health.workoutSessionMirroringStartHandler = { [weak self] session in
            Task { @MainActor in
                guard let self, self.healthReadingEnabled else { return }
                self.mirrored = session
                session.delegate = self
            }
        }
        plan = planStore.load()
        completed = Set(UserDefaults.standard.stringArray(forKey: "completed") ?? [])
        if !UserDefaults.standard.bool(forKey: "seedCalendarV1") {
            do {
                guard let url = Bundle.main.url(forResource: "TrainingPlan", withExtension: "json") else {
                    throw CocoaError(.fileNoSuchFile)
                }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let imported = try decoder.decode([Session].self, from: Data(contentsOf: url))
                let existing = Set(plan.map(\.id))
                plan += imported.filter { !existing.contains($0.id) }
                savePlan()
                UserDefaults.standard.set(true, forKey: "seedCalendarV1")
            } catch {
                message = "No se ha podido cargar tu calendario: \(error.localizedDescription)"
            }
        }
    }

    func savePlan() {
        planStore.save(plan)
    }

    func updatePlanSession(_ updated: Session) {
        if let index = plan.firstIndex(where: { $0.id == updated.id }) {
            plan[index] = updated
        } else {
            plan.append(updated)
        }
        savePlan()
    }

    func toggleCompleted(_ planID: String) {
        if completed.contains(planID) {
            completed.remove(planID)
        } else {
            completed.insert(planID)
        }
        UserDefaults.standard.set(Array(completed), forKey: "completed")
    }

    func healthTypes() -> Set<HKObjectType> {
        Set([
            HKObjectType.workoutType(),
            HKSeriesType.workoutRoute(),
            HKObjectType.quantityType(forIdentifier: .heartRate)!,
            HKObjectType.quantityType(forIdentifier: .activeEnergyBurned)!,
            HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!,
            HKObjectType.quantityType(forIdentifier: .restingHeartRate)!,
            HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN)!,
            HKObjectType.quantityType(forIdentifier: .vo2Max)!,
            HKObjectType.quantityType(forIdentifier: .bodyMass)!
        ])
    }

    func connectHealth() async {
        guard !healthAuthorizationInProgress else { return }
        healthAuthorizationInProgress = true
        defer { healthAuthorizationInProgress = false }
        let revision = healthRevision
        do {
            guard HKHealthStore.isHealthDataAvailable() else {
                throw NSError(
                    domain: "Salud",
                    code: 0,
                    userInfo: [NSLocalizedDescriptionKey: "Salud requiere un dispositivo compatible."]
                )
            }
            heartSummaryCache.removeAll()
            try await health.requestAuthorization(toShare: [], read: healthTypes())
            guard revision == healthRevision else { return }
            healthReadingEnabled = true
            UserDefaults.standard.set(true, forKey: "healthSetupCompleted")
            observeHealth()
            message = "Solicitud de Salud procesada. Actualizando los registros disponibles."
            connectionNotice = ConnectionNotice(
                title: "Salud de Apple",
                message: "La solicitud se ha procesado. Si ya habías permitido o rechazado estos datos, iOS no vuelve a preguntar. Para cambiarlo, abre Salud → tu perfil → Apps → Athlete Lab y revisa Entrenamientos y Frecuencia cardiaca. Se actualizarán los datos que estén disponibles."
            )
            Task {
                await self.readHealth()
                await self.readNight(for: self.selectedDay)
            }
        } catch {
            message = error.localizedDescription
            connectionNotice = ConnectionNotice(title: "No se pudo acceder a Salud", message: message)
        }
    }

    func samples(_ type: HKSampleType, since: Date, limit: Int = HKObjectQueryNoLimit) async throws -> [HKSample] {
        try await withCheckedThrowingContinuation { c in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: HKQuery.predicateForSamples(withStart: since, end: .now),
                limit: limit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)]
            ) { _, data, error in
                if let error { c.resume(throwing: error) } else { c.resume(returning: data ?? []) }
            }
            health.execute(query)
        }
    }

    func readHealth() async {
        guard healthReadingEnabled, !readingHealth else { return }
        readingHealth = true
        defer { readingHealth = false }
        let revision = healthRevision
        sourceStates["health"] = .syncing
        do {
            let start = Calendar.current.date(byAdding: .day, value: -30, to: .now)!
            let workouts = try await samples(HKObjectType.workoutType(), since: start).compactMap { $0 as? HKWorkout }

            // Fetch missing HR summaries concurrently instead of sequentially (N+1 avoidance).
            let missingHRWorkouts = workouts.filter {
                $0.statistics(for: HKQuantityType(.heartRate))?.averageQuantity() == nil && heartSummaryCache[$0.uuid] == nil
            }
            if !missingHRWorkouts.isEmpty {
                let fetchedSummaries = await withTaskGroup(of: (UUID, Double, Double)?.self) { group in
                    for workout in missingHRWorkouts.prefix(15) {
                        group.addTask { [weak self] in
                            guard let self, let values = try? await self.workoutHeart(workout), !values.points.isEmpty else {
                                return nil
                            }
                            let avg = values.points.reduce(0) { $0 + $1.bpm } / Double(values.points.count)
                            guard let maxHR = values.points.map(\.bpm).max() else { return nil }
                            return (workout.uuid, avg, maxHR)
                        }
                    }
                    var results: [(UUID, Double, Double)] = []
                    for await item in group {
                        if let item { results.append(item) }
                    }
                    return results
                }
                if revision == healthRevision {
                    for (uuid, avg, maxHR) in fetchedSummaries {
                        heartSummaryCache[uuid] = (avg, maxHR)
                    }
                }
            }

            var imported: [Session] = []
            for w in workouts {
                let sport: String
                switch w.workoutActivityType {
                case .swimming: sport = SportKind.swimming.rawValue
                case .cycling: sport = SportKind.cycling.rawValue
                case .traditionalStrengthTraining, .functionalStrengthTraining: sport = SportKind.strength.rawValue
                case .running: sport = SportKind.running.rawValue
                default: sport = SportKind.activity.rawValue
                }
                var average = w.statistics(for: HKQuantityType(.heartRate))?.averageQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
                var maximum = w.statistics(for: HKQuantityType(.heartRate))?.maximumQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
                if average == nil, let cached = heartSummaryCache[w.uuid] {
                    average = cached.0
                    maximum = cached.1
                }
                imported.append(Session(
                    id: w.uuid.uuidString,
                    title: sport,
                    sport: sport,
                    date: w.startDate,
                    minutes: w.duration / 60,
                    distance: w.totalDistance?.doubleValue(for: .meter()),
                    source: "Salud · \(w.sourceRevision.source.name)",
                    detail: "Registro original de Salud de Apple.",
                    calories: w.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie()),
                    averageHR: average,
                    maximumHR: maximum,
                    recordedEnd: w.endDate,
                    recordingSource: w.sourceRevision.source.bundleIdentifier,
                    externalIdentifier: (w.metadata?[HKMetadataKeySyncIdentifier] as? String) ?? (w.metadata?[HKMetadataKeyExternalUUID] as? String)
                ))
            }

            var updatedMetrics: [Metric] = []
            let updatedWeights = try await samples(HKQuantityType(.bodyMass), since: start)
                .compactMap { $0 as? HKQuantitySample }
                .map { WeightPoint(date: $0.startDate, kg: $0.quantity.doubleValue(for: .gramUnit(with: .kilo))) }
                .sorted { $0.date < $1.date }

            let metricSpecs: [(String, HKQuantityTypeIdentifier, HKUnit, String, String)] = [
                ("Reposo", .restingHeartRate, HKUnit.count().unitDivided(by: .minute()), "ppm", "heart.fill"),
                ("VFC", .heartRateVariabilitySDNN, .secondUnit(with: .milli), "ms", "waveform.path.ecg"),
                ("Peso", .bodyMass, .gramUnit(with: .kilo), "kg", "scalemass.fill"),
                ("VO₂ máx.", .vo2Max, HKUnit(from: "ml/kg*min"), "ml/kg/min", "lungs.fill")
            ]
            for (id, type, unit, label, symbol) in metricSpecs {
                if let sample = try await samples(HKObjectType.quantityType(forIdentifier: type)!, since: start, limit: 1).first as? HKQuantitySample {
                    updatedMetrics.append(Metric(
                        id: id,
                        value: sample.quantity.doubleValue(for: unit),
                        unit: label,
                        symbol: symbol,
                        readingTime: .recordedAt(sample.startDate)
                    ))
                }
            }

            let sleepEnd = Date.now
            let sleepStart = Calendar.current.date(byAdding: .hour, value: -24, to: sleepEnd)!
            let sleep = try await samples(HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!, since: sleepStart)
            // Select one source and merge overlaps; never sum overlapping Watch/Sleep Cycle records.
            let asleep = sleep.compactMap { $0 as? HKCategorySample }.filter { [1, 3, 4, 5].contains($0.value) }
            if let source = asleep.max(by: { $0.endDate < $1.endDate })?.sourceRevision.source.bundleIdentifier {
                let intervals = asleep
                    .filter { $0.sourceRevision.source.bundleIdentifier == source }
                    .compactMap { sample -> DateInterval? in
                        let lower = max(sample.startDate, sleepStart)
                        let upper = min(sample.endDate, sleepEnd)
                        return lower < upper ? DateInterval(start: lower, end: upper) : nil
                    }
                let totalHours = DashboardMath.mergedHours(intervals)
                if totalHours > 0 {
                    updatedMetrics.insert(Metric(
                        id: "Sueño",
                        value: totalHours,
                        unit: "h",
                        symbol: "bed.double.fill",
                        readingTime: .interval(start: sleepStart, end: sleepEnd, label: "Últimas 24 h")
                    ), at: 0)
                }
            }

            guard revision == healthRevision else { return }
            sessions.removeAll { $0.source.hasPrefix("Salud") }
            sessions += imported
            weights = updatedWeights
            metrics = updatedMetrics
            sourceStates["health"] = imported.isEmpty && updatedWeights.isEmpty && updatedMetrics.isEmpty ? .empty : .current
            lastSync = .now
        } catch {
            guard revision == healthRevision else { return }
            sourceStates["health"] = .failed
            message = "No se pudieron actualizar los datos de Salud."
        }
    }

    func stopReadingHealth() {
        healthRevision += 1
        healthRefreshDebounceTask?.cancel()
        healthRefreshDebounceTask = nil
        healthReadingEnabled = false
        UserDefaults.standard.removeObject(forKey: "healthSetupCompleted")
        for observer in observers { health.stop(observer) }
        observers.removeAll()
        health.disableAllBackgroundDelivery { _, _ in }
        mirrored?.delegate = nil
        mirrored = nil
        liveHeart = nil
        heartSummaryCache.removeAll()
        sessions.removeAll { $0.source.hasPrefix("Salud") }
        metrics = []
        weights = []
        nightDate = nil
        nightSleepHours = nil
        sourceStates["health"] = .disconnected
    }

    func observeHealth() {
        guard observers.isEmpty else { return }
        // Observe only meaningful summary types (avoid high-frequency heartRate storms).
        let observed: [(HKSampleType, HKUpdateFrequency)] = [
            (HKObjectType.workoutType(), .immediate),
            (HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!, .hourly),
            (HKObjectType.quantityType(forIdentifier: .bodyMass)!, .hourly),
            (HKObjectType.quantityType(forIdentifier: .restingHeartRate)!, .hourly),
            (HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN)!, .hourly)
        ]
        for (type, frequency) in observed {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { [weak self] _, completion, error in
                Task { @MainActor in
                    if error == nil, let self, self.healthReadingEnabled {
                        self.scheduleHealthRefresh()
                    }
                    completion()
                }
            }
            observers.append(query)
            health.execute(query)
            health.enableBackgroundDelivery(for: type, frequency: frequency) { _, _ in }
        }
    }

    private func scheduleHealthRefresh() {
        healthRefreshDebounceTask?.cancel()
        healthRefreshDebounceTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            guard let self, self.healthReadingEnabled else { return }
            await self.readHealth()
            await self.readNight(for: self.selectedDay)
        }
    }

    func request(_ path: String, method: String = "GET", body: [String: String]? = nil) async throws -> Data {
        guard let base = URL(string: server), base.scheme == "https", base.host != nil else {
            throw NSError(
                domain: "Conexión",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "El servicio de Strava y FatSecret está pendiente de activación. No necesitas una cuenta de Athlete Lab."]
            )
        }
        let deviceErasure = path == "api/device" && method == "DELETE"
        for attempt in 0...1 {
            guard deviceErasure || !erasingDevice || path == "auth/device" else { throw CancellationError() }
            if path.hasPrefix("api/") {
                try await ensureProviderSession()
                guard deviceErasure || !erasingDevice else { throw CancellationError() }
            }
            var r = URLRequest(url: base.appendingPathComponent(path))
            r.httpMethod = method
            r.timeoutInterval = 25
            r.setValue("AthleteLab/" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"), forHTTPHeaderField: "User-Agent")
            r.setValue("application/json", forHTTPHeaderField: "Accept")
            if path.hasPrefix("api/") {
                r.setValue("Bearer \(Vault.get("providerSession"))", forHTTPHeaderField: "Authorization")
            }
            if let body {
                r.httpBody = try JSONEncoder().encode(body)
                r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let (data, response) = try await Self.privateSession.data(for: r)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 401 && path.hasPrefix("api/") && attempt == 0 {
                guard deviceErasure || (!erasingDevice && !providerAccessPaused) || path.hasPrefix("api/connect/") && !changingProviders.isEmpty else {
                    throw CancellationError()
                }
                try Vault.set("", "providerSession")
                try await ensureProviderSession(force: true)
                continue
            }
            guard (200..<300).contains(http.statusCode) else {
                let serverError = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
                let explanation = http.statusCode == 503
                    ? "La integración de Athlete Lab con este servicio aún no está configurada. No es un fallo de tu cuenta ni se arregla volviendo a iniciar sesión."
                    : (serverError ?? "El servicio no pudo completar la petición (\(http.statusCode)).")
                throw NSError(domain: "Conexión", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: explanation])
            }
            return data
        }
        throw URLError(.userAuthenticationRequired)
    }

    func showCachedNutrition() {
        let cached = nutritionCache.meals(for: NutritionDiaryCache.dayKey(selectedDay))
        meals = cached ?? []
        mealsDay = cached == nil ? nil : selectedDay
        nutritionError = nil
    }

    func clearNutritionCache() {
        try? eraseNutritionCache()
    }

    func invalidateNutritionRefresh() {
        nutritionRevision += 1
        nutritionBusy = false
        if sourceStates["fatsecret"] == .syncing {
            sourceStates["fatsecret"] = mealsDay == nil ? .waiting : .cached
        }
    }

    func pauseProviderAccess() {
        providerAccessPaused = true
        UserDefaults.standard.set(true, forKey: "providerAccessPaused")
    }

    private func resumeProviderAccess() {
        providerAccessPaused = false
        UserDefaults.standard.removeObject(forKey: "providerAccessPaused")
    }

    func eraseNutritionCache() throws {
        invalidateNutritionRefresh()
        meals = []
        mealsDay = nil
        nutritionSource = nil
        nutritionError = nil
        try nutritionCache.erase()
    }

    func refreshNutrition(for requestedDay: Date? = nil) async {
        let day = requestedDay ?? selectedDay
        guard !Task.isCancelled, !erasingDevice, !providerAccessPaused, !changingProviders.contains("fatsecret"),
              Calendar.current.isDate(day, inSameDayAs: selectedDay) else { return }
        let key = NutritionDiaryCache.dayKey(day)
        nutritionRevision += 1
        let revision = nutritionRevision
        nutritionBusy = true
        sourceStates["fatsecret"] = .syncing
        defer { if revision == nutritionRevision { nutritionBusy = false } }
        do {
            let data = try await request("api/nutrition", method: "POST", body: ["date": key])
            let value = try JSONDecoder().decode(NutritionResponse.self, from: data)
            guard !Task.isCancelled, revision == nutritionRevision else { return }
            if value.mealStatus == "complete" {
                sourceStates["fatsecret"] = value.meals.isEmpty ? .empty : .current
                nutritionCache.save(value.meals, for: key)
                if Calendar.current.isDate(day, inSameDayAs: selectedDay) {
                    meals = value.meals
                    mealsDay = day
                    nutritionSource = "FatSecret · conexión directa"
                    nutritionError = nil
                }
            } else if !value.connected {
                clearNutritionCache()
                connections["fatsecret"] = false
                sourceStates["fatsecret"] = .disconnected
            } else if Calendar.current.isDate(day, inSameDayAs: selectedDay) {
                sourceStates["fatsecret"] = meals.isEmpty ? .failed : .cached
                nutritionError = value.error ?? "No se pudo actualizar el diario. Se conservan los alimentos disponibles."
            }
        } catch {
            if !Task.isCancelled && revision == nutritionRevision && Calendar.current.isDate(day, inSameDayAs: selectedDay) {
                sourceStates["fatsecret"] = meals.isEmpty ? .failed : .cached
                nutritionError = error.localizedDescription
            }
        }
    }

    func syncIfStale(minimumInterval: TimeInterval = 300) async {
        if let lastSync, Date.now.timeIntervalSince(lastSync) < minimumInterval { return }
        await sync()
    }

    func sync() async {
        guard !erasingDevice else { return }
        guard !busy else { syncRequested = true; return }
        busy = true
        defer {
            busy = false
            if syncRequested {
                syncRequested = false
                Task { await self.sync() }
            }
        }
        async let healthRefresh: Void = readHealth()
        async let nightRefresh: Void = readNight(for: selectedDay)
        async let foodRefresh: Void = refreshNutrition()

        if !server.isEmpty && !providerAccessPaused {
            let revisions = providerRevisions
            let eligible = Self.providers.filter { !changingProviders.contains($0) }
            for provider in eligible where provider != "fatsecret" { sourceStates[provider] = .syncing }
            do {
                let date = NutritionDiaryCache.dayKey(selectedDay)
                let data = try await request("api/sync", method: "POST", body: ["date": date, "includeNutrition": "false"])
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let remote = try decoder.decode(RemoteData.self, from: data)
                for provider in eligible where !erasingDevice && revisions[provider, default: 0] == providerRevisions[provider, default: 0] {
                    guard let connected = remote.connections[provider] else { continue }
                    connections[provider] = connected
                    if provider == "fatsecret" { continue }
                    let name = provider == "hevy" ? "Hevy" : "Strava"
                    let incoming = remote.sessions.filter { $0.source == name }
                    let failed = provider == "hevy"
                        ? remote.hevyStatus == "error"
                        : (remote.stravaStatus == "error" || remote.warnings.contains { $0.hasPrefix("Strava:") })
                    if connected && failed {
                        sourceStates[provider] = sessions.contains { $0.source == name } ? .cached : .failed
                    } else {
                        sessions.removeAll { $0.source == name }
                        if connected { sessions += incoming }
                        sourceStates[provider] = connected ? (incoming.isEmpty ? .empty : .current) : .disconnected
                        if provider == "hevy" { hevyLastImportAt = connected ? remote.hevyLastImportAt : nil }
                    }
                }
                if !erasingDevice && !providerAccessPaused {
                    lastSync = .now
                    message = remote.warnings.isEmpty ? "Sincronización terminada." : remote.warnings.joined(separator: "\n")
                }
            } catch {
                if !erasingDevice && !providerAccessPaused {
                    for provider in eligible where provider != "fatsecret" && !erasingDevice && revisions[provider, default: 0] == providerRevisions[provider, default: 0] {
                        sourceStates[provider] = sessions.contains { $0.source.lowercased() == provider } ? .cached : .failed
                    }
                    message = "No se pudo consultar el servicio de conexiones."
                }
            }
        }

        // Always await local HealthKit & nutrition refreshes, even when external providers are paused.
        _ = await (healthRefresh, nightRefresh, foodRefresh)
    }

    // Use the same grouping for Today, History, charts and weekly kilometre totals.
    var uniqueSessions: [Session] {
        if let groupedSessions { return groupedSessions }
        let grouped = SessionDeduplication.grouped(sessions)
        groupedSessions = grouped
        return grouped
    }

    var planDays: Set<Date> { Set(plan.map { Calendar.current.startOfDay(for: $0.date) }) }

    func plannedSessions(on day: Date) -> [Session] {
        plan.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }.sorted { $0.date < $1.date }
    }

    func recordedSessions(on day: Date) -> [Session] {
        uniqueSessions.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }
    }

    func completedActivities(on day: Date) -> [String: Session] {
        let planned = plannedSessions(on: day)
        let recorded = recordedSessions(on: day)
        return PlannedSessionMatching.matches(planned: planned, recorded: recorded, overrides: manualMatches)
    }

    func setManualMatch(_ activityID: String?, for planID: String) throws {
        var updated = manualMatches
        if let activityID, !activityID.isEmpty {
            for (otherPlan, activity) in manualMatches where activity == activityID && otherPlan != planID {
                updated[otherPlan] = ""
            }
        }
        updated[planID] = activityID
        try Vault.write(updated.isEmpty ? nil : JSONEncoder().encode(updated), for: "manualMatches")
        manualMatches = updated
    }

    func eraseManualMatches() throws {
        try Vault.write(nil, for: "manualMatches")
        manualMatches = [:]
    }

    func connectHevyCode(_ code: String) async throws {
        guard beginProviderChange("hevy") else { throw URLError(.resourceUnavailable) }
        do {
            let data = try await request("api/connect/hevy", method: "POST", body: ["code": code])
            guard try JSONDecoder().decode([String: Bool].self, from: data)["connected"] == true else {
                throw URLError(.badServerResponse)
            }
        } catch {
            finishProviderChange("hevy")
            throw error
        }
        resumeProviderAccess()
        connections["hevy"] = true
        sourceStates["hevy"] = .waiting
        finishProviderChange("hevy")
        await sync()
    }

    func connect(_ provider: String) async {
        guard !erasingDevice, changingProviders.isEmpty else { return }
        guard let integration = IntegrationProvider(rawValue: provider) else { return }
        if integration == .hevy {
            hevyPairingPresented = true
            return
        }
        let name = integration.displayName
        guard !server.isEmpty else {
            message = "El servicio de autorización de \(name) todavía no está activado."
            connectionNotice = ConnectionNotice(
                title: "\(name) pendiente de activación",
                message: "La conexión directa aún no está configurada: faltan un servicio de autorización publicado y las credenciales de desarrollador de Athlete Lab. La vinculación se realizará directamente con el proveedor cuando su configuración esté activa."
            )
            return
        }
        guard beginProviderChange(provider) else { return }
        do {
            let data = try await request("api/connect/\(provider)", method: "POST")
            let payload = try JSONDecoder().decode([String: String].self, from: data)
            guard let value = payload["url"],
                  let url = URL(string: value),
                  url.scheme == "https",
                  let expectedHost = integration.oauthHost,
                  url.host == expectedHost else {
                throw URLError(.badServerResponse)
            }
            auth = ASWebAuthenticationSession(url: url, callbackURLScheme: "athletelab") { [weak self] url, error in
                Task { @MainActor in
                    guard let self else { return }
                    self.auth = nil
                    self.finishProviderChange(provider)
                    if let error {
                        self.message = error.localizedDescription
                        self.connectionNotice = ConnectionNotice(title: "Autorización interrumpida", message: self.message)
                        return
                    }
                    let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
                    if url?.host == "oauth" &&
                        items.contains(where: { $0.name == "provider" && $0.value == provider }) &&
                        items.contains(where: { $0.name == "success" && $0.value == "1" }) {
                        self.resumeProviderAccess()
                        if integration == .fatsecret { self.clearNutritionCache() }
                        self.sourceStates[provider] = .waiting
                        await self.sync()
                        self.connectionNotice = ConnectionNotice(
                            title: "Autorización completada",
                            message: "El estado de la importación aparece en Ajustes."
                        )
                    } else {
                        self.message = "La autorización no se completó."
                        self.connectionNotice = ConnectionNotice(title: "No se pudo conectar", message: self.message)
                    }
                }
            }
            auth?.presentationContextProvider = self
            guard auth?.start() == true else {
                throw NSError(
                    domain: "Autorización",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "No se pudo abrir la ventana de autorización. Inténtalo de nuevo."]
                )
            }
        } catch {
            auth = nil
            finishProviderChange(provider)
            message = "No se pudo abrir la autorización. Vuelve a intentarlo."
            connectionNotice = ConnectionNotice(title: "No se pudo conectar \(name)", message: message)
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

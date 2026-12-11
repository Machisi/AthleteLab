import SwiftUI
import HealthKit

enum SwimMode: String, CaseIterable, Identifiable {
    case pool25 = "Piscina 25 m"
    case pool50 = "Piscina 50 m"
    case openWater = "Aguas abiertas"

    var id: String { rawValue }
}

@MainActor final class Recorder: NSObject, ObservableObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    let health = HKHealthStore()
    @Published var running = false
    @Published var paused = false
    @Published var heart = 0.0
    @Published var activeCalories = 0.0
    @Published var startDate: Date?
    @Published var message = "Listo para entrenar"
    @Published var swimMode: SwimMode = .pool25

    var session: HKWorkoutSession?
    var builder: HKLiveWorkoutBuilder?

    func start(_ type: HKWorkoutActivityType) async {
        do {
            let hr = HKQuantityType(.heartRate)
            let energy = HKQuantityType(.activeEnergyBurned)
            let runDistance = HKQuantityType(.distanceWalkingRunning)
            let cycleDistance = HKQuantityType(.distanceCycling)
            let swimDistance = HKQuantityType(.distanceSwimming)
            try await health.requestAuthorization(
                toShare: [HKObjectType.workoutType(), energy, runDistance, cycleDistance, swimDistance],
                read: [hr, energy, runDistance, cycleDistance, swimDistance]
            )

            let config = HKWorkoutConfiguration()
            config.activityType = type
            if type == .swimming {
                switch swimMode {
                case .pool25:
                    config.locationType = .indoor
                    config.swimmingLocationType = .pool
                    config.lapLength = HKQuantity(unit: .meter(), doubleValue: 25)
                case .pool50:
                    config.locationType = .indoor
                    config.swimmingLocationType = .pool
                    config.lapLength = HKQuantity(unit: .meter(), doubleValue: 50)
                case .openWater:
                    config.locationType = .outdoor
                    config.swimmingLocationType = .openWater
                }
            } else {
                config.locationType = .outdoor
            }

            let workout = try HKWorkoutSession(healthStore: health, configuration: config)
            let live = workout.associatedWorkoutBuilder()
            live.dataSource = HKLiveWorkoutDataSource(healthStore: health, workoutConfiguration: config)
            session = workout
            builder = live
            workout.delegate = self
            live.delegate = self

            let now = Date.now
            startDate = now
            heart = 0
            activeCalories = 0
            paused = false
            workout.startActivity(with: now)
            try await live.beginCollection(at: now)
            running = true
            message = "Grabando en el reloj"
            workout.startMirroringToCompanionDevice { _, _ in }
        } catch {
            message = error.localizedDescription
        }
    }

    func togglePause() {
        guard let session else { return }
        if paused {
            session.resume()
            paused = false
            message = "Grabando en el reloj"
        } else {
            session.pause()
            paused = true
            message = "En pausa"
        }
    }

    func stop() {
        session?.end()
    }

    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        guard toState == .ended else { return }
        Task { @MainActor in
            do {
                try await builder?.endCollection(at: date)
                _ = try await builder?.finishWorkout()
                message = "Guardado en Salud"
            } catch {
                message = error.localizedDescription
            }
            running = false
            paused = false
            startDate = nil
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            message = error.localizedDescription
            running = false
            paused = false
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let hrType = HKQuantityType(.heartRate)
        let energyType = HKQuantityType(.activeEnergyBurned)
        let hrValue = collectedTypes.contains(hrType)
            ? workoutBuilder.statistics(for: hrType)?.mostRecentQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
            : nil
        let kcalValue = collectedTypes.contains(energyType)
            ? workoutBuilder.statistics(for: energyType)?.sumQuantity()?.doubleValue(for: .kilocalorie())
            : nil

        Task { @MainActor in
            if let hrValue {
                heart = hrValue
                if let data = try? JSONEncoder().encode(hrValue) {
                    session?.sendToRemoteWorkoutSession(data: data) { _, _ in }
                }
            }
            if let kcalValue {
                activeCalories = kcalValue
            }
        }
    }
}

@main struct AthleteLabWatch: App {
    @StateObject var recorder = Recorder()

    var body: some Scene {
        WindowGroup {
            ScrollView {
                VStack(spacing: 12) {
                    Text("ATHLETE LAB")
                        .font(.caption.bold())
                        .foregroundStyle(.orange)

                    if recorder.running {
                        if let startDate = recorder.startDate {
                            TimelineView(.periodic(from: startDate, by: 1)) { context in
                                let elapsed = max(0, Int(context.date.timeIntervalSince(startDate)))
                                Text(formatElapsed(elapsed))
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Text("\(Int(recorder.heart))")
                            .font(.system(size: 48, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text("ppm · \(Int(recorder.activeCalories)) kcal")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Button(recorder.paused ? "Reanudar" : "Pausar") {
                            recorder.togglePause()
                        }
                        Button("Terminar", role: .destructive) {
                            recorder.stop()
                        }
                    } else {
                        Button("Carrera") { Task { await recorder.start(.running) } }
                        Button("Ciclismo") { Task { await recorder.start(.cycling) } }
                        Picker("Natación", selection: $recorder.swimMode) {
                            ForEach(SwimMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        Button("Natación") { Task { await recorder.start(.swimming) } }
                    }

                    Text(recorder.message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6)
            }
        }
    }

    private func formatElapsed(_ seconds: Int) -> String {
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

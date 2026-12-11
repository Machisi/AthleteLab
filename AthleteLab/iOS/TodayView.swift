import SwiftUI

struct Today: View {
    @EnvironmentObject var m: Model
    @Environment(\.dynamicTypeSize) private var dynamicType
    @AppStorage("weeklyKmGoal") var weeklyKmGoal = 0.0
    @AppStorage("sleepGoalHours") var sleepGoalHours = 0.0

    var dailyPlan: [Session] { m.plannedSessions(on: m.selectedDay) }
    var recorded: [Session] { m.recordedSessions(on: m.selectedDay) }
    var week: DateInterval { DashboardMath.week(containing: m.selectedDay) }
    var kilometres: Double { DashboardMath.kilometres(m.uniqueSessions, in: week) }
    var sleepHours: Double? {
        guard let date = m.nightDate, Calendar.current.isDate(date, inSameDayAs: m.selectedDay) else { return nil }
        return m.nightSleepHours
    }
    var food: [Meal] {
        guard let date = m.mealsDay, Calendar.current.isDate(date, inSameDayAs: m.selectedDay) else { return [] }
        return m.meals
    }

    private var kmSubtitle: String {
        guard weeklyKmGoal > 0 else { return "Sin objetivo semanal" }
        let current = kilometres.formatted(.number.precision(.fractionLength(1)))
        let goal = weeklyKmGoal.formatted(.number.precision(.fractionLength(0...1)))
        return "\(current) de \(goal) km"
    }

    private var sleepSubtitle: String {
        if let hours = sleepHours {
            guard sleepGoalHours > 0 else { return "Descanso registrado" }
            let current = hours.formatted(.number.precision(.fractionLength(1)))
            let goal = sleepGoalHours.formatted(.number.precision(.fractionLength(0...1)))
            return "\(current) de \(goal) h"
        }
        if sleepGoalHours > 0 {
            let goal = sleepGoalHours.formatted(.number.precision(.fractionLength(0...1)))
            return "Objetivo \(goal) h"
        }
        return "Sin datos nocturnos"
    }

    var body: some View {
        let matched = m.completedActivities(on: m.selectedDay)
        let matchedIDs = Set(matched.values.map(\.id))
        let extraRecorded = recorded.filter { !matchedIDs.contains($0.id) }

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                WeekStrip(selection: $m.selectedDay, marked: m.planDays)

                let ringLayout = dynamicType.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 12))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 12))

                ringLayout {
                    SummaryRingCard(
                        title: "Kilómetros",
                        value: kilometres.formatted(.number.precision(.fractionLength(1))),
                        unit: "km esta semana",
                        progress: weeklyKmGoal > 0 ? kilometres / weeklyKmGoal : nil,
                        color: LabPalette.accent,
                        subtitle: kmSubtitle,
                        symbol: "figure.run"
                    )
                    SummaryRingCard(
                        title: "Sueño",
                        value: sleepHours.map { $0.formatted(.number.precision(.fractionLength(1))) } ?? "—",
                        unit: "h de sueño",
                        progress: sleepHours.flatMap { sleepGoalHours > 0 ? $0 / sleepGoalHours : nil },
                        color: LabPalette.protein,
                        subtitle: sleepSubtitle,
                        symbol: "moon.zzz.fill"
                    )
                }
                .fixedSize(horizontal: false, vertical: true)

                if let heart = m.liveHeart {
                    Card {
                        Label("APPLE WATCH · EN DIRECTO", systemImage: "heart.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.red)
                        Text("\(Int(heart)) ppm")
                            .font(.largeTitle.bold())
                            .monospacedDigit()
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Tu entrenamiento")
                            .font(.title2.bold())
                        Spacer()
                        Text(m.selectedDay.formatted(.dateTime.day().month()))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if dailyPlan.isEmpty {
                        if extraRecorded.isEmpty {
                            HStack(spacing: 10) {
                                Image(systemName: "calendar")
                                    .foregroundStyle(.secondary)
                                Text("Sin sesión planificada")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 4)
                            .accessibilityElement(children: .combine)
                        } else {
                            ForEach(extraRecorded) { session in
                                NavigationLink { SessionDetail(session: session) } label: {
                                    SessionRow(session: session)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else {
                        ForEach(dailyPlan) { session in
                            let completedActivity = matched[session.id]
                            let isComplete = completedActivity != nil || m.completed.contains(session.id)
                            NavigationLink { SessionDetail(session: session) } label: {
                                TodayTrainingHeroCard(
                                    session: session,
                                    completedActivity: completedActivity,
                                    isComplete: isComplete
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !food.isEmpty {
                    Card {
                        Label("CALORÍAS INGERIDAS", systemImage: "fork.knife")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Text("\(Int(food.reduce(0) { $0 + $1.calories })) kcal")
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text("Comidas registradas el \(m.selectedDay.formatted(.dateTime.day().month()))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !dailyPlan.isEmpty && !extraRecorded.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Otra actividad registrada")
                            .font(.title3.bold())
                        ForEach(extraRecorded) { session in
                            NavigationLink { SessionDetail(session: session) } label: {
                                SessionRow(session: session)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .background(LabPalette.canvas)
        .refreshable { await m.sync() }
    }
}

private struct TodayTrainingHeroCard: View {
    let session: Session
    let completedActivity: Session?
    let isComplete: Bool

    private var sportColor: Color { LabPalette.sport(session.sport) }

    var body: some View {
        Card {
            HStack(spacing: 10) {
                SportIcon(session: session)
                Text(session.sport.uppercased())
                    .font(.caption2.bold())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .foregroundStyle(sportColor)
                    .background(sportColor.opacity(0.12), in: Capsule())
                Spacer(minLength: 4)
                if isComplete {
                    Label("Completado", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LabPalette.protein)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(session.title)
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(session.date.formatted(.dateTime.hour().minute()) + " · \(Int(session.minutes)) min")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if let completed = completedActivity {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Resultado registrado")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LabPalette.protein)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) { completedMetrics(for: completed) }
                        VStack(alignment: .leading, spacing: 6) { completedMetrics(for: completed) }
                    }
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                }
            } else {
                let preview = TrainingText(session.detail).preview
                if !preview.isEmpty {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
    }

    @ViewBuilder
    private func completedMetrics(for activity: Session) -> some View {
        if activity.sportKind != .strength, let distance = activity.distance, distance > 0 {
            Label(
                (distance / 1_000).formatted(.number.precision(.fractionLength(0...2))) + " km",
                systemImage: "point.topleft.down.to.point.bottomright.curvepath"
            )
            .fixedSize()
        }
        Label(
            Duration.seconds(max(0, activity.minutes * 60))
                .formatted(.time(pattern: activity.minutes >= 60 ? .hourMinuteSecond : .minuteSecond)),
            systemImage: "stopwatch"
        )
        .fixedSize()
        if let heart = activity.averageHR {
            Label("\(Int(heart)) ppm", systemImage: "heart")
                .fixedSize()
        } else if let calories = activity.calories {
            Label("\(Int(calories)) kcal", systemImage: "flame")
                .fixedSize()
        }
    }
}

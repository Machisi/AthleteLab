import SwiftUI

typealias ViewState<Value> = SwiftUI.State<Value>

enum LabPalette {
    static let coral = Color(red: 1, green: 107.0 / 255, blue: 94.0 / 255)
    static let ink = Color(red: 0.12, green: 0.06, blue: 0.05)
    static let accent = adaptive(UIColor(red: 0.69, green: 0.19, blue: 0.15, alpha: 1), UIColor(red: 1, green: 107.0 / 255, blue: 94.0 / 255, alpha: 1))
    static let canvas = adaptive(UIColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1), .black)
    static let surface = adaptive(.white, UIColor(white: 0.11, alpha: 1))
    static let outline = adaptive(UIColor.black.withAlphaComponent(0.07), UIColor.white.withAlphaComponent(0.10))
    static let protein = adaptive(.systemTeal, .systemMint)
    static let carbohydrates = adaptive(.systemIndigo, UIColor(red: 0.68, green: 0.68, blue: 1, alpha: 1))
    static let fats = adaptive(UIColor(red: 0.57, green: 0.32, blue: 0.06, alpha: 1), .systemYellow)

    private static func adaptive(_ light: UIColor, _ dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in traits.userInterfaceStyle == .dark ? dark : light })
    }

    static func sport(_ name: String) -> Color {
        switch name {
        case "Natación": protein
        case "Ciclismo": carbohydrates
        case "Fuerza": fats
        default: accent
        }
    }
}

struct LabActionStyle: ButtonStyle {
    var prominent = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .foregroundStyle(prominent ? LabPalette.ink : LabPalette.accent)
            .background(prominent ? LabPalette.coral : LabPalette.accent.opacity(0.10), in: Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.76 : 1) : 0.45)
    }
}

struct SportIcon: View {
    let session: Session
    var body: some View {
        let color = LabPalette.sport(session.sport)
        Image(systemName: session.symbol)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 42, height: 42)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 13))
            .accessibilityHidden(true)
    }
}

struct Card<Content: View>: View {
    var stretch = false
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .frame(maxWidth: .infinity, maxHeight: stretch ? .infinity : nil, alignment: .topLeading)
            .padding(16)
            .background(LabPalette.surface, in: RoundedRectangle(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(LabPalette.outline).allowsHitTesting(false) }
    }
}
struct MetricGrid: View {
    @EnvironmentObject var m: Model
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var columns: [GridItem] {
        dynamicType >= .xxxLarge
            ? [GridItem(.flexible())]
            : [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(m.metrics) { metric in
                Card(stretch: true) {
                    Label(metric.id, systemImage: metric.symbol)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(metric.value.formatted(.number.precision(.fractionLength(1))))
                            .font(.system(.title, design: .rounded, weight: .bold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text(metric.unit)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if let readingTime = metric.readingTime {
                        Spacer(minLength: 0)
                        Text(readingTime.formatted())
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
struct SessionRow: View {
    var session: Session
    var body: some View {
        Card {
            HStack(spacing: 12) {
                SportIcon(session: session)
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.title).font(.headline)
                    Text(session.date.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { metrics }
                VStack(alignment: .leading, spacing: 8) { metrics }
            }.font(.subheadline.weight(.semibold)).monospacedDigit()
        }.foregroundStyle(.primary)
    }

    @ViewBuilder private var metrics: some View {
        if let distance = session.distance, distance > 0 {
            Label((distance / 1_000).formatted(.number.precision(.fractionLength(0...2))) + " km", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                .fixedSize()
        }
        Label(Duration.seconds(max(0, session.minutes * 60)).formatted(.time(pattern: session.minutes >= 60 ? .hourMinuteSecond : .minuteSecond)), systemImage: "stopwatch")
            .fixedSize()
        if let heart = session.averageHR {
            Label("\(Int(heart)) ppm", systemImage: "heart").fixedSize()
        } else if let calories = session.calories {
            Label("\(Int(calories)) kcal", systemImage: "flame").fixedSize()
        }
    }
}

struct SummaryRingCard: View {
    let title: String
    let value: String
    let unit: String
    let progress: Double?
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType
    @ScaledMetric(relativeTo: .subheadline) private var badgeSize: CGFloat = 28
    let subtitle: String
    let symbol: String

    private var isStacked: Bool { dynamicType >= .xxxLarge }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(color)
                    .frame(width: min(badgeSize, 40), height: min(badgeSize, 40))
                    .background(color.opacity(0.13), in: Circle())
                    .accessibilityHidden(true)
                Text(title)
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .minimumScaleFactor(isStacked ? 0.85 : 0.72)
                    .lineLimit(1)
                Text(unit)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(isStacked ? 2 : 1)
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 6) {
                if let progress {
                    let clamped = min(max(progress, 0), 1)
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(color.opacity(0.16))
                            Capsule()
                                .fill(color)
                                .frame(width: max(0, geometry.size.width * clamped))
                        }
                    }
                    .frame(height: 6)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: clamped)
                    .accessibilityHidden(true)
                }

                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LabPalette.surface, in: RoundedRectangle(cornerRadius: 24))
        .overlay {
            RoundedRectangle(cornerRadius: 24)
                .strokeBorder(LabPalette.outline)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine)
    }
}

struct RecordedActivityCard: View {
    let session: Session
    var heart: [HeartPoint] = []
    private var sportColor: Color { LabPalette.sport(session.sport) }
    private var hasDistance: Bool { (session.distance ?? 0) > 0 }
    private var usesDistanceLayout: Bool { session.sportKind != .strength && hasDistance }

    var pace: String? {
        guard let distance = session.distance, distance > 0, session.minutes > 0 else { return nil }
        if session.sportKind == .cycling {
            return (distance / 1000 / (session.minutes / 60))
                .formatted(.number.precision(.fractionLength(1))) + " km/h"
        }
        let seconds = Int(session.minutes * 60 / (distance / (session.sportKind == .swimming ? 100 : 1000)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60) + (session.sportKind == .swimming ? " /100 m" : " /km")
    }

    private var formattedDistance: String {
        guard let distance = session.distance, distance > 0 else { return "—" }
        return (distance / 1000).formatted(.number.precision(.fractionLength(2))) + " km"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(session.sport.uppercased())
                    .font(.caption2.bold())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .foregroundStyle(sportColor)
                    .background(sportColor.opacity(0.12), in: Capsule())
                Spacer()
                SportIcon(session: session)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(session.title).font(.title2.bold())
                Text(session.date.formatted(.dateTime.day().month().hour().minute()))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if usesDistanceLayout {
                HStack(alignment: .top, spacing: 16) {
                    metric("Distancia", value: formattedDistance, prominent: true)
                    Spacer(minLength: 8)
                    if let pace {
                        metric(session.sportKind == .cycling ? "Velocidad media" : "Ritmo medio", value: pace, prominent: true)
                    } else {
                        metric("Duración", value: duration, prominent: true)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 16) {
                    metric("Duración", value: duration, prominent: true)
                    Spacer(minLength: 8)
                    if let averageHR = session.averageHR {
                        metric("Pulso medio", value: "\(Int(averageHR)) ppm", prominent: true)
                    } else if let calories = session.calories {
                        metric("Calorías", value: "\(Int(calories)) kcal", prominent: true)
                    }
                }
            }

            if !heart.isEmpty {
                HeartChart(points: heart, compact: true, color: sportColor)
            }

            let secondary = secondaryMetrics
            if !secondary.isEmpty {
                Divider()
                HStack(alignment: .top, spacing: 16) {
                    ForEach(Array(secondary.enumerated()), id: \.offset) { index, item in
                        if index > 0 { Spacer(minLength: 8) }
                        metric(item.title, value: item.value, prominent: false)
                    }
                }
            }

            if let footerCalories {
                Label(footerCalories, systemImage: "flame.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LabPalette.surface, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .strokeBorder(LabPalette.outline)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine)
    }

    private var secondaryMetrics: [(title: String, value: String)] {
        if usesDistanceLayout {
            var items: [(String, String)] = []
            if pace != nil {
                items.append(("Tiempo", duration))
            }
            if let averageHR = session.averageHR {
                items.append(("Pulso medio", "\(Int(averageHR)) ppm"))
            } else if let calories = session.calories {
                items.append(("Calorías", "\(Int(calories)) kcal"))
            }
            return items
        } else {
            var items: [(String, String)] = []
            if session.averageHR != nil, let calories = session.calories {
                items.append(("Calorías", "\(Int(calories)) kcal"))
            }
            if let maximumHR = session.maximumHR {
                items.append(("Pulso máximo", "\(Int(maximumHR)) ppm"))
            }
            return items
        }
    }

    private var footerCalories: String? {
        guard usesDistanceLayout, session.averageHR != nil, let calories = session.calories else { return nil }
        return "\(Int(calories)) kcal"
    }

    private var duration: String {
        let seconds = max(0, Int(session.minutes * 60))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func metric(_ title: String, value: String, prominent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(prominent ? .title2.bold() : .title3.bold())
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

struct TrainingInstructionView: View {
    let session: Session
    var content: TrainingText { TrainingText(session.detail) }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !content.steps.isEmpty {
                Text(session.sport == "Fuerza" ? "Ejercicios" : "Bloques de la sesión").font(.title2.bold())
                VStack(spacing: 0) {
                    ForEach(Array(content.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .top, spacing: 14) {
                            Text("\(step.number)-").font(.subheadline.bold().monospacedDigit()).foregroundStyle(LabPalette.accent).frame(width: 32, alignment: .leading)
                            Text(step.text).font(.body).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(.vertical, 16)
                        if index < content.steps.count - 1 { Divider() }
                    }
                }.padding(.horizontal, 20).background(LabPalette.surface, in: RoundedRectangle(cornerRadius: 24))
            }
            if !content.notes.isEmpty {
                Card {
                    Label("Indicaciones", systemImage: "info.circle").font(.headline)
                    ForEach(Array(content.notes.enumerated()), id: \.offset) { _, note in Text(note).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
        }.textSelection(.enabled)
    }
}

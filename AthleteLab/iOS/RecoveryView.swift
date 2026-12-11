import SwiftUI
import Charts

struct Recovery: View {
    @EnvironmentObject var m: Model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Card {
                    Label("CONSTRUYENDO TU REFERENCIA", systemImage: "waveform.path.ecg")
                        .font(.caption.bold())
                        .foregroundStyle(LabPalette.accent)
                    Text("Escucha tu evolución.")
                        .font(.title.bold())
                    Text("Tus mediciones reales aparecen aquí. Una puntuación de recuperación necesita historial suficiente y un modelo validado.")
                        .foregroundStyle(.secondary)
                }

                MetricGrid()

                if m.weights.count >= 2 {
                    WeightTrendCard(points: m.weights)
                }

                Card {
                    Text("Qué estás viendo")
                        .font(.headline)
                    Text("Últimas mediciones disponibles en los últimos 30 días. El sueño corresponde a las últimas 24 horas. No son lecturas continuas ni un diagnóstico.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .padding(.bottom, 12)
        }
        .background(LabPalette.canvas)
        .refreshable { await m.sync() }
    }
}

private struct WeightTrendCard: View {
    let points: [WeightPoint]

    private var minWeight: Double { (points.map(\.kg).min() ?? 60) - 1 }
    private var maxWeight: Double { (points.map(\.kg).max() ?? 80) + 1 }

    var body: some View {
        Card {
            HStack {
                Label("Evolución del peso", systemImage: "scalemass.fill")
                    .font(.headline)
                Spacer()
                if let latest = points.last {
                    Text("\(latest.kg.formatted(.number.precision(.fractionLength(1)))) kg")
                        .font(.subheadline.bold())
                        .monospacedDigit()
                        .foregroundStyle(LabPalette.accent)
                }
            }

            Chart(points) { point in
                AreaMark(
                    x: .value("Fecha", point.date),
                    yStart: .value("Base", minWeight),
                    yEnd: .value("Peso", point.kg)
                )
                .foregroundStyle(
                    .linearGradient(
                        colors: [LabPalette.accent.opacity(0.22), LabPalette.accent.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                LineMark(
                    x: .value("Fecha", point.date),
                    y: .value("Peso", point.kg)
                )
                .foregroundStyle(LabPalette.accent)
                .interpolationMethod(.catmullRom)
                PointMark(
                    x: .value("Fecha", point.date),
                    y: .value("Peso", point.kg)
                )
                .foregroundStyle(LabPalette.accent)
            }
            .chartYScale(domain: minWeight...maxWeight)
            .frame(height: 170)
            .accessibilityLabel("Evolución del peso en los últimos 30 días")
        }
    }
}

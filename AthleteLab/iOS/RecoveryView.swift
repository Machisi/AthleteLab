import SwiftUI
import Charts

struct Recovery: View {
    @EnvironmentObject var m: Model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var showingGuide = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if m.metrics.isEmpty {
                    Card {
                        Label(
                            m.healthReadingEnabled ? "Sin mediciones recientes" : "Salud de Apple sin conectar",
                            systemImage: "waveform.path.ecg"
                        )
                        .font(.headline)
                        Text(
                            m.healthReadingEnabled
                                ? "Aún no hay lecturas de sueño, pulso en reposo, VFC, peso o VO₂ máx. en los últimos 30 días."
                                : "Activa Salud de Apple desde Ajustes para consultar aquí tus mediciones más recientes y la fecha de cada lectura."
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                } else {
                    MetricGrid()
                }

                if m.weights.count >= 2 {
                    WeightTrendCard(points: m.weights)
                }

                Card {
                    DisclosureGroup(
                        isExpanded: $showingGuide.animation(reduceMotion ? nil : .easeInOut(duration: 0.22))
                    ) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Cada tarjeta muestra la última lectura disponible en los últimos 30 días junto con su fecha.")
                            Text("El sueño mostrado aquí suma las últimas 24 horas y puede diferir del sueño nocturno de la fecha seleccionada en «Hoy».")
                            Text("Tus mediciones reales se presentan tal como llegan de Salud; no son lecturas continuas ni un diagnóstico médico.")
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.top, 10)
                    } label: {
                        Label("Cómo leer estos datos", systemImage: "info.circle")
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .frame(minHeight: 36, alignment: .leading)
                    }
                    .tint(.secondary)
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

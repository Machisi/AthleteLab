import SwiftUI
import Charts
import MapKit

struct SessionDetail: View {
    @EnvironmentObject var m: Model
    let session: Session
    @ViewState private var data = ActivityDetail()
    @ViewState private var loading = false
    @ViewState private var error: String?
    @ViewState private var heartStyle = "range"
    @ViewState private var choosingMatch = false
    @ViewState private var matchError = false
    var isPlan: Bool { session.source == "Calendario Athlete Lab" || session.source == "Plan personal" }
    var activity: Session? {
        isPlan ? m.completedActivities(on: session.date)[session.id] : m.uniqueSessions.first { $0.id == session.id }
    }

    func enriched(_ activity: Session) -> Session {
        var value = activity
        value.calories = data.calories ?? activity.calories
        value.averageHR = data.averageHR ?? activity.averageHR
        return value
    }
    var body: some View {
        let activity = activity
        ScrollView { VStack(alignment: .leading, spacing: 20) {
            if let activity {
                if isPlan {
                    Label("Entrenamiento completado", systemImage: "checkmark.circle.fill")
                        .font(.headline).foregroundStyle(LabPalette.protein)
                }
                RecordedActivityCard(session: enriched(activity), heart: data.heart)
            } else if isPlan {
                if m.completed.contains(session.id) {
                    Label("Entrenamiento marcado como completado", systemImage: "checkmark.circle.fill")
                        .font(.headline).foregroundStyle(LabPalette.protein)
                }
                Label(session.sport, systemImage: session.symbol).foregroundStyle(.secondary)
                Text(session.date.formatted(.dateTime.day().month(.wide).year().hour().minute())).font(.subheadline).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    stat("Distancia", value: session.distance.map { ($0 / 1000).formatted(.number.precision(.fractionLength(2))) + " km" } ?? "—", icon: "point.topleft.down.to.point.bottomright.curvepath")
                    stat("Tiempo", value: "\(Int(session.minutes)) min", icon: "stopwatch")
                }
            }
            if let activity {
                Card {
                    Label("Frecuencia cardiaca", systemImage: "heart.fill").font(.headline).foregroundStyle(.red)
                    if let low = data.heart.map(\.bpm).min(), let high = data.heart.map(\.bpm).max() {
                        Text("\(Int(low))–\(Int(high)) ppm").font(.title.bold())
                    } else if let maximum = data.maximumHR ?? activity.maximumHR {
                        Label("Máxima: \(Int(maximum)) ppm", systemImage: "arrow.up")
                            .font(.subheadline)
                    }
                    if loading { ProgressView("Leyendo actividad…") }
                    else if data.heart.isEmpty {
                        Text("La actividad no incluye una serie de pulsaciones.").foregroundStyle(.secondary)
                    }
                    else {
                        Picker("Gráfica", selection: $heartStyle) { Text("Rangos").tag("range"); Text("Curva").tag("line") }.pickerStyle(.segmented)
                        HeartChart(points: data.heart, ranges: heartStyle == "range")
                    }
                }
                if let source = data.heartSource { Text(source).font(.caption).foregroundStyle(.secondary) }
                if activity.sport == "Carrera" || activity.sport == "Ciclismo" {
                    Card {
                        Label("Recorrido", systemImage: "map.fill").font(.headline)
                        if !data.route.isEmpty {
                            Map { MapPolyline(coordinates: data.route.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }).stroke(LabPalette.coral, lineWidth: 4) }
                                .frame(height: 250).clipShape(RoundedRectangle(cornerRadius: 16)).accessibilityLabel("Mapa del recorrido registrado")
                        } else { Text("El recorrido aparecerá si la actividad incluye GPS y has autorizado su lectura.").font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
            if isPlan {
                HStack(spacing: 12) {
                    Button("Cambiar actividad vinculada", systemImage: "link") { choosingMatch = true }
                    if activity == nil {
                        Spacer()
                        Button(
                            m.completed.contains(session.id) ? "Pendiente" : "Completar",
                            systemImage: m.completed.contains(session.id) ? "arrow.uturn.backward.circle" : "checkmark.circle"
                        ) {
                            m.toggleCompleted(session.id)
                        }
                    }
                }
                TrainingInstructionView(session: session)
            }
            else if let activity {
                Card { Text("Detalles").font(.title2.bold()); Text(activity.detail).textSelection(.enabled) }
            } else {
                ContentUnavailableView("Actividad no disponible", systemImage: "figure.run")
            }
            if let activity { Text("Origen: \(activity.source)").font(.caption).foregroundStyle(.secondary) }
        }.padding(16).padding(.bottom, 12) }.background(LabPalette.canvas)
        .navigationTitle(isPlan ? session.title : activity?.title ?? "Actividad").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Vincular actividad", isPresented: $choosingMatch, titleVisibility: .visible) {
            ForEach(isPlan ? m.recordedSessions(on: session.date).filter { $0.sport == session.sport } : []) { candidate in
                Button("\(candidate.date.formatted(.dateTime.hour().minute())) · \(candidate.title)") { chooseMatch(candidate.id) }
            }
            Button("Usar vinculación automática") { chooseMatch(nil) }
            Button("Dejar sin vincular") { chooseMatch("") }
        } message: {
            Text("Selecciona un registro del mismo día y deporte.")
        }
        .alert("No se pudo guardar la vinculación", isPresented: $matchError) { Button("Aceptar", role: .cancel) {} }
        .task(id: activity?.id) {
            data = ActivityDetail()
            error = nil
            loading = activity != nil
            guard let activity else { return }
            defer { if !Task.isCancelled { loading = false } }
            do {
                let detail = try await m.activityDetail(activity)
                if !Task.isCancelled { data = detail }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
    private func chooseMatch(_ activityID: String?) {
        do { try m.setManualMatch(activityID, for: session.id) }
        catch { matchError = true }
    }
    func stat(_ title: String, value: String, icon: String) -> some View {
        Card { Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary); Text(value).font(.title2.bold()).minimumScaleFactor(0.7).lineLimit(1) }
    }
}
private struct HeartRange: Identifiable {
    let minute: Int
    let low: Double
    let high: Double
    var id: Int { minute }
}

struct HeartChart: View {
    private let samples: [HeartPoint]
    private let ranges: Bool
    private let compact: Bool
    private let color: Color
    private let heartRanges: [HeartRange]
    private let baseline: Double
    private let ceiling: Double
    @ViewState private var selectedMinute: Double?

    init(points: [HeartPoint], ranges: Bool = false, compact: Bool = false, color: Color = .red) {
        let samples = points.filter { $0.seconds.isFinite && $0.seconds >= 0 && $0.bpm.isFinite && $0.bpm > 0 }
            .sorted { $0.seconds < $1.seconds }
        self.samples = samples
        self.ranges = ranges
        self.compact = compact
        self.color = color
        heartRanges = ranges ? Self.bins(samples) : []
        baseline = max(0, (samples.map(\.bpm).min() ?? 0) - 10)
        ceiling = (samples.map(\.bpm).max() ?? 1) + 10
    }

    var body: some View {
        let endMinute = max(1, (samples.last?.seconds ?? 0) / 60)
        let rangeEnd = floor(endMinute) + 1
        let selected = selectedMinute.flatMap { target in
            HeartPoint.nearest(in: samples, to: target * 60)
        }

        VStack(alignment: .leading, spacing: 4) {
            Text(selected.map { "\($0.bpm.formatted(.number.precision(.fractionLength(0...1)))) ppm · \(elapsed($0.seconds))" }
                ?? (compact ? "Pulsaciones durante el entrenamiento" : "Pulsaciones · minutos transcurridos"))
                .font(.caption.monospacedDigit())
                .foregroundStyle(selected == nil ? Color.secondary : color)

            Chart {
                if ranges {
                    ForEach(heartRanges) { bin in
                        RectangleMark(
                            xStart: .value("Inicio", Double(bin.minute) + 0.16),
                            xEnd: .value("Fin", Double(bin.minute) + 0.84),
                            yStart: .value("Mínima", bin.low - 0.65),
                            yEnd: .value("Máxima", bin.high + 0.65)
                        )
                        .cornerRadius(4)
                        .foregroundStyle(color)
                        .accessibilityLabel("Minuto \(bin.minute)")
                        .accessibilityValue("\(Int(bin.low)) a \(Int(bin.high)) pulsaciones por minuto")
                    }
                } else {
                    ForEach(Array(samples.enumerated()), id: \.offset) { _, point in
                        if !compact {
                            AreaMark(x: .value("Minuto", point.seconds / 60), yStart: .value("Base", baseline), yEnd: .value("Pulso", point.bpm))
                                .foregroundStyle(.linearGradient(colors: [color.opacity(0.24), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        }
                        if samples.count == 1 {
                            PointMark(x: .value("Minuto", point.seconds / 60), y: .value("Pulso", point.bpm))
                                .foregroundStyle(color)
                        } else {
                            LineMark(x: .value("Minuto", point.seconds / 60), y: .value("Pulso", point.bpm))
                                .foregroundStyle(color)
                        }
                    }
                }
                if let selected {
                    let x = ranges ? floor(selected.seconds / 60) + 0.5 : selected.seconds / 60
                    RuleMark(x: .value("Selección", x)).foregroundStyle(Color.secondary)
                    PointMark(x: .value("Minuto", x), y: .value("Pulso", selected.bpm))
                        .foregroundStyle(Color.primary)
                }
            }
            .chartXScale(domain: 0...(ranges ? rangeEnd : endMinute))
            .chartYScale(domain: baseline...ceiling)
            .chartXAxis(compact ? .hidden : .visible)
            .chartYAxis(compact ? .hidden : .visible)
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    if let frame = proxy.plotFrame {
                        let area = geometry[frame]
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { value in
                                guard area.contains(value.startLocation),
                                      abs(value.translation.width) >= abs(value.translation.height) || abs(value.translation.height) < 8 else { return }
                                let x = min(max(0, value.location.x - area.minX), area.width)
                                selectedMinute = proxy.value(atX: x, as: Double.self)
                            })
                    }
                }
            }
            .frame(height: compact ? 72 : 200)
            .accessibilityLabel(ranges ? "Rangos de pulso por minuto" : "Curva de pulsaciones")
        }
        .onChange(of: ranges) { _, _ in selectedMinute = nil }
    }

    private static func bins(_ samples: [HeartPoint]) -> [HeartRange] {
        Dictionary(grouping: samples, by: { Int($0.seconds / 60) }).compactMap { minute, points in
            guard let low = points.map(\.bpm).min(), let high = points.map(\.bpm).max() else { return nil }
            return HeartRange(minute: minute, low: low, high: high)
        }.sorted { $0.minute < $1.minute }
    }

    private func elapsed(_ seconds: Double) -> String {
        let elapsed = Int(seconds)
        return String(format: "%d:%02d", elapsed / 60, elapsed % 60)
    }
}

import SwiftUI
import Charts

struct History: View {
    @EnvironmentObject var m: Model
    @ViewState private var selectedSport: String? = nil
    @ViewState private var searchText = ""

    private let sportFilters = [
        SportKind.running.rawValue,
        SportKind.cycling.rawValue,
        SportKind.swimming.rawValue,
        SportKind.strength.rawValue
    ]

    private var filteredSessions: [Session] {
        m.uniqueSessions.filter { session in
            let matchesSport = selectedSport == nil || session.sport == selectedSport
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchesQuery = query.isEmpty
                || session.title.localizedCaseInsensitiveContains(query)
                || session.sport.localizedCaseInsensitiveContains(query)
                || session.source.localizedCaseInsensitiveContains(query)
            return matchesSport && matchesQuery
        }
    }

    private var chartSessions: [Session] {
        Array(filteredSessions.prefix(14))
    }

    private var chartSports: [String] {
        let knownOrder = SportKind.allCases.map(\.rawValue)
        let present = Set(chartSessions.map(\.sport))
        let extra = present.subtracting(knownOrder).sorted()
        return knownOrder.filter { present.contains($0) } + extra
    }

    private var chartScopeSubtitle: String {
        let count = chartSessions.count
        return count == 1 ? "Última sesión" : "Últimas \(count) sesiones"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if m.uniqueSessions.isEmpty {
                    ContentUnavailableView(
                        "Aún no hay actividades",
                        systemImage: "figure.run",
                        description: Text("Conecta Salud, Strava o Hevy desde tu perfil.")
                    )
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            filterChip(title: "Todos", value: nil)
                            ForEach(sportFilters, id: \.self) { sport in
                                filterChip(title: sport, value: sport)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .contentMargins(.horizontal, 16, for: .scrollContent)
                    .padding(.horizontal, -16)

                    if filteredSessions.isEmpty {
                        ContentUnavailableView(
                            "Sin resultados",
                            systemImage: "magnifyingglass",
                            description: Text("No hay actividades que coincidan con el filtro actual.")
                        )
                    } else {
                        let sports = chartSports
                        Card {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Minutos por día")
                                    .font(.headline)
                                Text(chartScopeSubtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Chart(chartSessions) { session in
                                BarMark(
                                    x: .value("Fecha", session.date, unit: .day),
                                    y: .value("Minutos", session.minutes)
                                )
                                .foregroundStyle(by: .value("Deporte", session.sport))
                                .cornerRadius(4)
                            }
                            .chartForegroundStyleScale(
                                domain: sports,
                                range: sports.map { LabPalette.sport($0) }
                            )
                            .frame(height: 180)
                            .accessibilityLabel("Gráfica de minutos por día, \(chartScopeSubtitle)")
                        }

                        ForEach(filteredSessions) { session in
                            NavigationLink {
                                SessionDetail(session: session)
                            } label: {
                                SessionRow(session: session)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16)
            .padding(.bottom, 12)
        }
        .background(LabPalette.canvas)
        .searchable(text: $searchText, prompt: "Buscar actividad o deporte")
        .refreshable { await m.sync() }
    }

    private func filterChip(title: String, value: String?) -> some View {
        let active = selectedSport == value
        let sportColor = value.map { LabPalette.sport($0) }
        let borderColor: Color = active
            ? (sportColor ?? Color.primary.opacity(0.45))
            : LabPalette.outline
        let fillColor: Color = active
            ? (sportColor?.opacity(0.16) ?? Color.primary.opacity(0.12))
            : LabPalette.surface

        return Button {
            selectedSport = value
        } label: {
            HStack(spacing: 6) {
                if let sportColor {
                    Circle()
                        .fill(sportColor)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.subheadline.weight(active ? .semibold : .medium))
                    .foregroundStyle(.primary)
                if active {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(sportColor ?? .primary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(fillColor, in: Capsule())
            .overlay {
                Capsule().strokeBorder(borderColor, lineWidth: active ? 1.5 : 1)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

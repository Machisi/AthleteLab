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
                    }

                    if filteredSessions.isEmpty {
                        ContentUnavailableView(
                            "Sin resultados",
                            systemImage: "magnifyingglass",
                            description: Text("No hay actividades que coincidan con el filtro actual.")
                        )
                    } else {
                        Card {
                            Text("Últimas sesiones")
                                .font(.headline)
                            Chart(filteredSessions.prefix(14)) { session in
                                BarMark(
                                    x: .value("Fecha", session.date, unit: .day),
                                    y: .value("Minutos", session.minutes)
                                )
                                .foregroundStyle(by: .value("Deporte", session.sport))
                            }
                            .frame(height: 180)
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
        return Button {
            selectedSport = value
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .foregroundStyle(active ? LabPalette.ink : .primary)
                .background(active ? LabPalette.coral : LabPalette.surface, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(LabPalette.outline)
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

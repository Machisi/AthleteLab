import SwiftUI

struct PlanView: View {
    @EnvironmentObject var m: Model
    @ViewState private var editingSession: Session?
    @ViewState private var creatingNew = false
    @ViewState private var month = false

    var body: some View {
        let sessions = m.plannedSessions(on: m.selectedDay)
        let matched = m.completedActivities(on: m.selectedDay)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                WeekStrip(selection: $m.selectedDay, marked: m.planDays)
                if month {
                    Card {
                        DatePicker("Calendario", selection: $m.selectedDay, displayedComponents: .date)
                            .datePickerStyle(.graphical)
                            .labelsHidden()
                    }
                }
                Text(m.selectedDay.formatted(date: .complete, time: .omitted)).font(.headline)
                if sessions.isEmpty {
                    Card { Text("Sin sesión planificada").foregroundStyle(.secondary) }
                }
                ForEach(sessions) { session in
                    let hasRecordedMatch = matched[session.id] != nil
                    let isComplete = hasRecordedMatch || m.completed.contains(session.id)
                    NavigationLink { SessionDetail(session: session) } label: {
                        Card {
                            HStack(alignment: .top, spacing: 12) {
                                Button {
                                    if !hasRecordedMatch { m.toggleCompleted(session.id) }
                                } label: {
                                    TrainingCompletionIcon(isComplete: isComplete)
                                }
                                .buttonStyle(.plain)
                                .disabled(hasRecordedMatch)

                                VStack(alignment: .leading, spacing: 6) {
                                    Text(session.title).font(.headline)
                                    Text(session.date.formatted(.dateTime.hour().minute()) + " · \(Int(session.minutes)) min")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text(TrainingText(session.detail).preview)
                                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if !hasRecordedMatch {
                            Button(
                                m.completed.contains(session.id) ? "Marcar como pendiente" : "Marcar como completada",
                                systemImage: m.completed.contains(session.id) ? "circle" : "checkmark.circle"
                            ) {
                                m.toggleCompleted(session.id)
                            }
                        }
                        Button("Editar sesión", systemImage: "pencil") {
                            editingSession = session
                        }
                        Button("Eliminar sesión", systemImage: "trash", role: .destructive) {
                            m.plan.removeAll { $0.id == session.id }
                            m.savePlan()
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .background(LabPalette.canvas)
        .toolbar {
            Button { month.toggle() } label: { Image(systemName: "calendar") }
                .accessibilityLabel(month ? "Ocultar calendario" : "Mostrar calendario")
            Button { creatingNew = true } label: { Image(systemName: "plus") }
                .accessibilityLabel("Añadir sesión")
        }
        .sheet(isPresented: $creatingNew) {
            SessionEditor(initialDate: m.selectedDay)
        }
        .sheet(item: $editingSession) { session in
            SessionEditor(existing: session)
        }
    }
}

struct TrainingCompletionIcon: View {
    let isComplete: Bool

    var body: some View {
        Image(systemName: isComplete ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(isComplete ? LabPalette.protein : Color.secondary)
            .accessibilityLabel(isComplete ? "Completado" : "Pendiente")
    }
}

struct SessionEditor: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) var dismiss

    private let existingID: String?
    private let existingSource: String
    @ViewState private var title: String
    @ViewState private var sport: String
    @ViewState private var date: Date
    @ViewState private var minutes: Double
    @ViewState private var detail: String

    init(existing: Session? = nil, initialDate: Date = .now) {
        existingID = existing?.id
        existingSource = existing?.source ?? "Plan personal"
        _title = ViewState(initialValue: existing?.title ?? "")
        _sport = ViewState(initialValue: existing?.sport ?? SportKind.swimming.rawValue)
        _date = ViewState(initialValue: existing?.date ?? initialDate)
        _minutes = ViewState(initialValue: existing?.minutes ?? 45.0)
        _detail = ViewState(initialValue: existing?.detail ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Nombre de la sesión", text: $title)
                Picker("Deporte", selection: $sport) {
                    ForEach([SportKind.swimming, .cycling, .running, .strength]) { kind in
                        Text(kind.rawValue).tag(kind.rawValue)
                    }
                }
                DatePicker("Fecha", selection: $date)
                Stepper("\(Int(minutes)) minutos", value: $minutes, in: 5...600, step: 5)
                Section("Calentamiento, bloques y descansos") {
                    TextEditor(text: $detail)
                        .frame(minHeight: 150)
                }
            }
            .navigationTitle(existingID == nil ? "Nueva sesión" : "Editar sesión")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        let session = Session(
                            id: existingID ?? UUID().uuidString,
                            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                            sport: sport,
                            date: date,
                            minutes: minutes,
                            source: existingSource,
                            detail: detail
                        )
                        m.updatePlanSession(session)
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

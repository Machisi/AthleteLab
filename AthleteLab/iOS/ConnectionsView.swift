import SwiftUI
import UniformTypeIdentifiers

struct Connections: View {
    @EnvironmentObject var m: Model
    @EnvironmentObject var appearance: AppearanceStore
    @ViewState private var runningActions: Set<String> = []
    @ViewState private var disconnecting: String?
    @AppStorage("weeklyKmGoal") var weeklyKmGoal = 0.0
    @AppStorage("sleepGoalHours") var sleepGoalHours = 0.0
    var body: some View { Form {
        Section {
            HStack(spacing: 14) {
                Image("BrandLogo").resizable().scaledToFit().frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) { Text("Athlete Lab").font(.title3.bold()); Text("Tu entrenamiento, en perspectiva.").font(.caption).foregroundStyle(.secondary); Text("Versión " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")).font(.caption2).foregroundStyle(.secondary) }
            }.padding(.vertical, 4)
        }

        Section("Atleta") {
            NavigationLink { AthleteProfileView() } label: { Label("Perfil y datos físicos", systemImage: "person.crop.circle") }
            NavigationLink { UpcomingRacesView() } label: { Label("Mis carreras y objetivos", systemImage: "flag.checkered") }
        }
        Section("Privacidad") {
            NavigationLink { PrivacyDataView() } label: { Label("Privacidad y datos", systemImage: "lock.shield") }
        }
        Section("Apariencia") {
            Toggle(isOn: $appearance.isDark) {
                Label("Modo negro", systemImage: "moon.fill")
            }.tint(LabPalette.accent)
        }
        Section("Objetivos de los anillos") {
            HStack { Text("Kilómetros por semana"); Spacer(); TextField("Sin objetivo", value: $weeklyKmGoal, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 100) }
                .onChange(of: weeklyKmGoal) { _, value in if !value.isFinite || value < 0 { weeklyKmGoal = 0 } }
            HStack { Text("Horas de sueño"); Spacer(); TextField("Sin objetivo", value: $sleepGoalHours, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 100) }
                .onChange(of: sleepGoalHours) { _, value in if !value.isFinite || value < 0 { sleepGoalHours = 0 } }
            Text("El anillo de recuperación muestra cuánto sueño has registrado respecto a tu objetivo. Un valor de 0 deja el objetivo sin definir.").font(.caption).foregroundStyle(.secondary)
        }

        Section("Salud y descanso") {
            Button { perform("health") { await m.connectHealth() } } label: {
                HStack { Label("Conectar / revisar Salud", systemImage: "heart.fill"); Spacer(); if runningActions.contains("health") { ProgressView() } else { Image(systemName: "chevron.right").font(.caption) } }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.borderless).disabled(runningActions.contains("health"))
            Text("Si ya decidiste los permisos, iOS no vuelve a mostrar la solicitud. La app te confirmará que la ha procesado.").font(.caption).foregroundStyle(.secondary)
            Text("Funciona directamente en tu iPhone. Sleep Cycle se lee a través de lo que publique en Salud.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Conectar mis cuentas") {
            ForEach(["fatsecret", "hevy", "strava"], id: \.self) { provider in
                Button {
                    perform(provider) { await m.connect(provider) }
                } label: {
                    let connected = m.connections[provider] == true
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(providerName(provider), systemImage: provider == "hevy" ? "dumbbell.fill" : provider == "strava" ? "figure.run" : "fork.knife")
                                .font(.headline)
                            if connected {
                                Label("Conectado", systemImage: "checkmark.circle.fill")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 6)
                        if runningActions.contains(provider) {
                            ProgressView().accessibilityLabel("Procesando conexión")
                        } else {
                            Text(connected ? "Gestionar" : "Conectar")
                                .font(.caption.weight(.semibold)).padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .foregroundStyle(connected ? LabPalette.accent : LabPalette.ink)
                                .background(connected ? LabPalette.accent.opacity(0.10) : LabPalette.coral, in: Capsule())
                        }
                    }.foregroundStyle(.primary).frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.borderless).disabled(runningActions.contains(provider) || !m.changingProviders.isEmpty || m.erasingDevice)
            }
            Text("Hevy reutiliza los entrenamientos importados a tu espacio privado mediante ChatGPT. Vincula este iPhone con un código de un solo uso; no necesitas una clave API ni abrir ChatGPT en el móvil. Los nuevos registros llegan cuando se actualiza esa importación.").font(.caption).foregroundStyle(.secondary)
            Text("Cada cuenta requiere su propia autorización. Salud es una conexión independiente y no se utiliza para vincular Hevy, FatSecret o Strava.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Estado de conexiones") {
            LabeledContent("Salud de Apple", value: (m.sourceStates["health"] ?? (m.healthReadingEnabled ? .waiting : .disconnected)).title)
            ForEach(Model.providers, id: \.self) { provider in
                let state = m.sourceStates[provider] ?? (m.connections[provider] == true ? .waiting : .disconnected)
                LabeledContent(providerName(provider), value: state.title)
            }
            Button("Actualizar conexiones") { perform("refresh") { await m.sync() } }
                .disabled(m.busy || m.erasingDevice || !m.changingProviders.isEmpty)
        }
        Section("Desconectar cuentas") {
            ForEach(["strava", "fatsecret", "hevy"].filter { m.connections[$0] == true }, id: \.self) { provider in
                Button("Desconectar \(providerName(provider))", role: .destructive) { disconnecting = provider }
                    .disabled(!m.changingProviders.isEmpty || m.erasingDevice)
            }
        }
    }.scrollContentBackground(.hidden).background(LabPalette.canvas)
    .confirmationDialog("¿Desconectar el servicio?", isPresented: Binding(
        get: { disconnecting != nil },
        set: { if !$0 { disconnecting = nil } }
    ), titleVisibility: .visible, presenting: disconnecting) { provider in
        Button("Desconectar \(providerName(provider))", role: .destructive) {
            perform(provider) { await m.disconnect(provider) }
        }
    } message: { _ in
        Text("Se quitará el vínculo de AthleteLab. Tu cuenta y tus registros originales seguirán disponibles en el servicio.")
    }
    .sensoryFeedback(.success, trigger: m.connections) { previous, current in
        current.contains { $0.value && previous[$0.key] != true }
    }
    .sheet(isPresented: $m.hevyPairingPresented) { HevyPairingView() }.alert(item: $m.connectionNotice) { notice in Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("Entendido"))) }
    .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Cerrar teclado") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) } } }
    }
    private func providerName(_ provider: String) -> String { provider == "hevy" ? "Hevy" : provider == "strava" ? "Strava" : "FatSecret" }
    private func perform(_ key: String, action: @escaping @MainActor () async -> Void) {
        guard !runningActions.contains(key) else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        runningActions.insert(key)
        Task { @MainActor in await action(); runningActions.remove(key) }
    }
}



struct HevyPairingView: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) var dismiss
    @ViewState private var code = ""
    @ViewState private var connecting = false
    @ViewState private var error: String?
    var body: some View {
        NavigationStack { Form {
            Section {
                Label("Tu importación de Hevy", systemImage: "dumbbell.fill").font(.headline)
                Text("Introduce el código de vinculación que te hemos facilitado para conectar este iPhone con tus entrenamientos de Hevy.")
                TextField("Código de 12 caracteres", text: $code).textInputAutocapitalization(.characters).autocorrectionDisabled().font(.system(.body, design: .monospaced))
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                Button {
                    connecting = true; error = nil
                    Task { @MainActor in
                        do { try await m.connectHevyCode(code); dismiss() }
                        catch { self.error = error.localizedDescription }
                        connecting = false
                    }
                } label: { HStack { Text("Vincular Hevy"); Spacer(); if connecting { ProgressView() } } }
                .buttonStyle(LabActionStyle())
                .disabled(connecting || code.filter { !$0.isWhitespace && $0 != "-" }.count != 12)
            } footer: {
                Text("El código caduca a las 24 horas y solo se utiliza una vez. Los datos proceden de la importación de Hevy de tu espacio privado, sin pasar por Salud. Si necesitas otro código, genera uno nuevo desde tu web de Athlete Lab.")
            }
        }.navigationTitle("Conectar Hevy").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() }.disabled(connecting) } } }
    }
}


private struct PrivacyDataView: View {
    @EnvironmentObject private var model: Model
    @EnvironmentObject private var athlete: AthleteProfileStore
    @ViewState private var showingExport = false
    @ViewState private var document: AthleteDataFile?
    @ViewState private var confirmation: Erasure?
    @ViewState private var feedback: String?

    private enum Erasure {
        case local, server
        var title: String {
            self == .local ? "Borrar perfil y copias locales" : "Borrar vínculos del servidor"
        }
        var explanation: String {
            switch self {
            case .local:
                "Se borrarán tu perfil, tus correcciones del plan y la caché del diario. El calendario se conserva. FatSecret podrá volver a cargar tus comidas mientras siga conectado."
            case .server:
                "Se eliminarán las sesiones y vínculos de este iPhone en el servicio de AthleteLab. Tu perfil y calendario seguirán en este iPhone. Los registros originales se gestionan en cada servicio."
            }
        }
    }

    var body: some View {
        Form {
            Section("Dónde se guardan tus datos") {
                LabeledContent("Perfil y calendario", value: "En este iPhone")
                LabeledContent("Salud de Apple", value: "Lectura en este iPhone")
                Text("El servidor de AthleteLab consulta Strava y FatSecret. Hevy muestra la importación de tu espacio privado. El servidor guarda las autorizaciones necesarias para esas consultas.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Button("Exportar datos en JSON", systemImage: "square.and.arrow.up", action: prepareExport)
                    .disabled(!athlete.canEdit || model.erasingDevice)
            } footer: {
                Text("Incluye tu perfil, calendario, actividades cargadas y diario en caché. El archivo contiene datos personales.")
            }
            Section {
                if model.healthReadingEnabled {
                    Button("Dejar de leer Salud", systemImage: "heart.slash") {
                        model.stopReadingHealth()
                        feedback = "Lectura detenida en AthleteLab."
                    }
                }
                Text("Gestiona los permisos de iOS en Salud → Perfil → Apps → AthleteLab.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("Permisos de Salud") }
            Section("Borrar datos") {
                Button(Erasure.local.title, role: .destructive) { confirmation = .local }
                    .disabled(model.erasingDevice)
                Button(Erasure.server.title, role: .destructive) { confirmation = .server }
                    .disabled(model.erasingDevice || !model.changingProviders.isEmpty)
                if model.erasingDevice { ProgressView("Eliminando vínculos…") }
                if let feedback { Text(feedback).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Privacidad y datos")
        .navigationBarTitleDisplayMode(.inline)
        .task { athlete.loadIfNeeded() }
        .confirmationDialog(confirmation?.title ?? "Borrar datos", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { choice in
            Button(choice.title, role: .destructive) { Task { await erase(choice) } }
        } message: { choice in
            Text(choice.explanation)
        }
        .fileExporter(isPresented: $showingExport, document: document, contentType: .json,
                      defaultFilename: "AthleteLab-mis-datos") { result in
            document = nil
            if case .failure = result { feedback = "No se pudo guardar el archivo de exportación." }
        }
    }

    private func prepareExport() {
        do {
            let snapshot = AthleteDataExport(profile: athlete.profile, plan: model.plan,
                                             activities: model.uniqueSessions, diary: model.nutritionCache.exportedDays,
                                             manualMatches: model.manualMatches)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            document = AthleteDataFile(data: try encoder.encode(snapshot))
            showingExport = true
        } catch { feedback = "No se pudo preparar la exportación." }
    }

    private func erase(_ choice: Erasure) async {
        do {
            switch choice {
            case .local:
                try athlete.erase()
                try model.eraseManualMatches()
                try model.eraseNutritionCache()
                feedback = "Perfil y copias locales borrados."
            case .server:
                try await model.eraseServerDevice()
                feedback = "Vínculos y credenciales de este iPhone borrados."
            }
        } catch {
            feedback = "El borrado no se completó. Vuelve a intentarlo con el iPhone desbloqueado y conectado."
        }
    }
}

private struct AthleteDataExport: Encodable {
    let profile: AthleteProfile
    let plan: [Session]
    let activities: [Session]
    let diary: [String: [Meal]]
    let manualMatches: [String: String]
}

private struct AthleteDataFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

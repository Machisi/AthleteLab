import SwiftUI

struct Root: View {
    @EnvironmentObject var m: Model
    @Environment(\.scenePhase) var phase
    @ViewState private var settings = false
    @EnvironmentObject var athlete: AthleteProfileStore
    @ViewState private var lastKnownToday = Calendar.current.startOfDay(for: Date.now)
    @ViewState private var diarySelection: Date?
    @EnvironmentObject var appearance: AppearanceStore
    var body: some View {
        AthleteTabController(model: m, athlete: athlete, appearance: appearance, settings: $settings)
        .ignoresSafeArea(.container)
        .tint(LabPalette.accent)
        .background(WindowAppearanceBridge(isDark: appearance.isDark).frame(width: 0, height: 0).allowsHitTesting(false))
        .preferredColorScheme(appearance.scheme)
        .sheet(isPresented: $settings) {
            NavigationStack {
                Connections().navigationTitle("Ajustes").toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button { settings = false } label: { Image(systemName: "checkmark").font(.body.weight(.semibold)).frame(minWidth: 44, minHeight: 44) }
                            .accessibilityLabel("Cerrar ajustes").buttonStyle(.borderless)
                    }
                }
            }.tint(LabPalette.accent).preferredColorScheme(appearance.scheme)
        }
        .task {
            while !Task.isCancelled {
                updateDayIfNeeded()
                if phase == .active { await m.syncIfStale(minimumInterval: 300) }
                do { try await Task.sleep(for: .seconds(600)) } catch { return }
            }
        }
        .onChange(of: m.selectedDay) { _, day in
            m.showCachedNutrition()
            diarySelection = day
        }
        .task(id: diarySelection) {
            guard let day = diarySelection else { return }
            // Load the settled date once after rapid taps and swipes.
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            async let night: Void = m.readNight(for: day)
            await m.refreshNutrition(for: day)
            await night
        }
        .onChange(of: phase) { _, value in
            if value == .active {
                updateDayIfNeeded()
                Task { await m.syncIfStale(minimumInterval: 300) }
            }
        }
    }
    private func updateDayIfNeeded() {
        let today = Calendar.current.startOfDay(for: Date.now)
        guard today != lastKnownToday else { return }
        if Calendar.current.isDate(m.selectedDay, inSameDayAs: lastKnownToday) { m.selectedDay = today }
        lastKnownToday = today
    }
}


private struct AthleteTabController: UIViewControllerRepresentable {
    let model: Model
    let athlete: AthleteProfileStore
    let appearance: AppearanceStore
    @Binding var settings: Bool

    func makeUIViewController(context: Context) -> UITabBarController {
        let controller = UITabBarController()
        controller.tabBar.tintColor = UIColor(LabPalette.accent)
        let settings = $settings
        controller.viewControllers = AthleteTab.allCases.map { tab in
            // Reuse the same hosting controller and navigation stack on every tab selection.
            let page = UIHostingController(rootView: AthleteTabPage(tab: tab) {
                settings.wrappedValue = true
            }
            .environmentObject(model)
            .environmentObject(athlete)
            .environmentObject(appearance)
            .tint(LabPalette.accent))
            page.tabBarItem = UITabBarItem(title: tab.title, image: UIImage(systemName: tab.symbol), selectedImage: nil)
            page.tabBarItem.accessibilityLabel = tab.title
            return page
        }
        return controller
    }

    func updateUIViewController(_ controller: UITabBarController, context: Context) {
        controller.overrideUserInterfaceStyle = appearance.isDark ? .dark : .light
    }
}

private struct AthleteTabPage: View {
    let tab: AthleteTab
    let openSettings: () -> Void

    var body: some View {
        NavigationStack {
            switch tab {
            case .today:
                Today().navigationTitle(tab.title).navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        Button(action: openSettings) { Image(systemName: "person.crop.circle") }
                            .accessibilityLabel("Ajustes")
                    }
            case .plan:
                PlanView().navigationTitle("Mi plan").navigationBarTitleDisplayMode(.inline)
            case .history:
                History().navigationTitle(tab.title)
            case .nutrition:
                Nutrition(openSettings: openSettings).navigationTitle(tab.title).navigationBarTitleDisplayMode(.inline)
            case .recovery:
                Recovery().navigationTitle(tab.title)
            }
        }
    }
}

private enum AthleteTab: CaseIterable {
    case today, plan, history, nutrition, recovery

    var title: String {
        switch self {
        case .today: "Hoy"
        case .plan: "Plan"
        case .history: "Actividad"
        case .nutrition: "Nutrición"
        case .recovery: "Recuperación"
        }
    }

    var symbol: String {
        switch self {
        case .today: "house"
        case .plan: "calendar"
        case .history: "figure.run"
        case .nutrition: "fork.knife"
        case .recovery: "heart.text.square"
        }
    }
}

@MainActor final class AppearanceStore: ObservableObject {
    @Published var isDark: Bool {
        didSet { defaults.set(isDark ? "dark" : "light", forKey: "appearance") }
    }
    private let defaults: UserDefaults
    var scheme: ColorScheme { isDark ? .dark : .light }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.string(forKey: "appearance")
        if saved == "dark" { isDark = true }
        else if saved == "light" { isDark = false }
        else { isDark = false }
    }
}

struct WindowAppearanceBridge: UIViewRepresentable {
    let isDark: Bool
    func makeUIView(context: Context) -> AppearanceAnchor { AppearanceAnchor() }
    func updateUIView(_ view: AppearanceAnchor, context: Context) {
        view.style = isDark ? .dark : .light
        view.applyStyle()
    }
}
final class AppearanceAnchor: UIView {
    var style: UIUserInterfaceStyle = .light
    override func didMoveToWindow() { super.didMoveToWindow(); applyStyle() }
    func applyStyle() {
        guard window?.overrideUserInterfaceStyle != style else { return }
        window?.overrideUserInterfaceStyle = style
    }
}

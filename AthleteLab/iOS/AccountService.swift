import Foundation
import Security

enum AppConfiguration {
    // Public deployment address configured by Athlete Lab, never by the end user.
    static var apiBaseURL: String {
        Bundle.main.object(forInfoDictionaryKey: "AthleteLabAPIBaseURL") as? String ?? ""
    }
}

struct ProviderSession: Decodable {
    let token: String
}

extension Model {
    func ensureProviderSession(force: Bool = false) async throws {
        if !force, try Vault.read("providerSession") != nil { return }
        if let pending = providerSessionTask { return try await pending.value }
        let task = Task { @MainActor in
            var key = try Vault.read("installationKey").map { String(decoding: $0, as: UTF8.self) } ?? ""
            if key.isEmpty {
                var bytes = [UInt8](repeating: 0, count: 32)
                guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                    throw URLError(.cannotCreateFile)
                }
                key = bytes.map { String(format: "%02x", $0) }.joined()
                try Vault.set(key, "installationKey")
            }
            let data = try await request("auth/device", method: "POST", body: ["installation_key": key])
            let session = try JSONDecoder().decode(ProviderSession.self, from: data)
            try Vault.set(session.token, "providerSession")
        }
        providerSessionTask = task
        defer { providerSessionTask = nil }
        try await task.value
    }

    func beginProviderChange(_ provider: String) -> Bool {
        guard !erasingDevice, changingProviders.isEmpty else { return false }
        changingProviders.insert(provider)
        providerRevisions[provider, default: 0] += 1
        if provider == IntegrationProvider.fatsecret.rawValue { invalidateNutritionRefresh() }
        return true
    }

    func finishProviderChange(_ provider: String) {
        changingProviders.remove(provider)
        providerRevisions[provider, default: 0] += 1
    }

    func disconnect(_ provider: String) async {
        guard Self.providers.contains(provider), beginProviderChange(provider) else { return }
        defer { finishProviderChange(provider) }
        do {
            _ = try await request("api/connections/\(provider)", method: "DELETE")
            removeProviderData(provider)
            if provider == IntegrationProvider.fatsecret.rawValue { try eraseNutritionCache() }
            connectionNotice = ConnectionNotice(
                title: "Cuenta desconectada",
                message: "Se ha eliminado el vínculo de Athlete Lab."
            )
        } catch {
            connectionNotice = ConnectionNotice(
                title: "No se completó la desconexión",
                message: "Revisa tu conexión y vuelve a intentarlo."
            )
        }
    }

    func removeProviderData(_ provider: String) {
        sessions.removeAll { $0.source.lowercased() == provider }
        if provider == IntegrationProvider.hevy.rawValue { hevyLastImportAt = nil }
        connections[provider] = false
        sourceStates[provider] = .disconnected
    }

    func eraseServerDevice() async throws {
        guard !erasingDevice, changingProviders.isEmpty else { throw URLError(.resourceUnavailable) }
        erasingDevice = true
        defer { erasingDevice = false }
        for provider in Self.providers { providerRevisions[provider, default: 0] += 1 }
        invalidateNutritionRefresh()
        if try Vault.read("installationKey") != nil || Vault.read("providerSession") != nil {
            let data = try await request("api/device", method: "DELETE")
            guard try JSONDecoder().decode([String: Bool].self, from: data)["ok"] == true else {
                throw URLError(.badServerResponse)
            }
        }
        pauseProviderAccess()
        for provider in Self.providers { removeProviderData(provider) }
        try eraseNutritionCache()
        try Vault.set("", "providerSession")
        try Vault.set("", "installationKey")
    }
}

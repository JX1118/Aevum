import SwiftUI
import Security

struct LocalRoot: View {
    @State private var model = AevumModel()
    var body: some View {
        ContentView(model: model)
            .task { retireLogin() }
    }

    private func retireLogin() {
        for key in ["usage.optIn", "usage.next"] { UserDefaults.standard.removeObject(forKey: key) }
        try? FileManager.default.removeItem(at: URL.applicationSupportDirectory.appending(path: "usage-id"))
        // Keep accountScope unchanged so upgrades open only the last active local store.
        for name in ["Account-v1.json", "AevumLicense.json"] {
            try? FileManager.default.removeItem(at: URL.applicationSupportDirectory.appending(path: name))
        }
        let query = [kSecClass as String: kSecClassGenericPassword,
                     kSecAttrService as String: "Aevum.TrustedLogin.v1"] as [String: Any]
        SecItemDelete(query as CFDictionary)
    }
}

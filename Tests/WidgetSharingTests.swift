import Foundation

// Build with Aevum/Shared/WidgetSharing.swift on macOS. The inputs are throwaway
// ad-hoc signed fixtures, never a real identity or a user's provisioning profile.
@main
enum WidgetSharingTests {
    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let host = dir.appendingPathComponent("Aevum.app")
        let ext = host.appendingPathComponent("PlugIns/AevumWidgets.appex")
        try FileManager.default.createDirectory(at: ext, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let hostID = "org.example.student"
        let old = "group.app.aevum.shared"
        let a = "group.test-A.custom.1", b = "group.test-B.custom.2"
        func plist(_ value: [String: Any]) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
        }
        func run(_ command: String, _ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: command)
            process.arguments = args
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            precondition(process.terminationStatus == 0)
        }
        let src = dir.appendingPathComponent("empty.c")
        try Data("int main(void) { return 0; }".utf8).write(to: src)
        let original = dir.appendingPathComponent("fixture")
        try run("/usr/bin/xcrun", ["clang", "-arch", "arm64", src.path, "-o", original.path])
        func fixture(_ root: URL, _ id: String, _ groups: [String]?, build: String = "43") throws {
            let name = root == host ? "Aevum" : "AevumWidgets"
            var info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleExecutable": name, "CFBundleVersion": build,
                                       "CFBundleShortVersionString": "3.7", "AevumAppGroup": old]
            if root == ext { info["NSExtension"] = ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"] }
            try plist(info).write(to: root.appendingPathComponent("Info.plist"))
            let exe = root.appendingPathComponent(name)
            let entitlements = ["com.apple.security.application-groups": groups ?? [b]]
            if let groups {
                let file = dir.appendingPathComponent("test.plist")
                try plist(entitlements).write(to: file)
                let input = dir.appendingPathComponent(UUID().uuidString)
                try FileManager.default.copyItem(at: original, to: input)
                try run("/usr/bin/codesign", ["-fs", "-", "--entitlements", file.path, input.path])
                try Data(contentsOf: input).write(to: exe, options: .atomic)
                precondition(GroupHints.signedGroups(exe) == Set(groups))
            } else {
                try Data(repeating: 0xff, count: 64).write(to: exe)
                let profile = try plist(["Entitlements": entitlements])
                try (Data([0xff]) + profile + Data([0xfe])).write(to: root.appendingPathComponent("embedded.mobileprovision"))
            }
        }
        func inspect(_ url: URL, _ allowed: Set<String>) -> WidgetSharing {
            WidgetSharing.inspect(url) { allowed.contains($0) ? dir.appendingPathComponent($0) : nil }
        }
        let wid = hostID + ".renamed"
        try fixture(host, hostID, [a, b])
        precondition(inspect(host, [a]).issue == .missingExtension)
        try fixture(ext, wid, [b])
        let current = inspect(host, [a,b])
        precondition(current.group == b && current.folder == inspect(ext, [b]).folder)
        precondition(current.folder?.lastPathComponent == hostID)
        precondition(inspect(ext, [a]).issue == .inaccessible)
        try fixture(host, hostID, [a])
        precondition(inspect(host, [a]).issue == .mismatch)
        try fixture(ext, wid, [a])
        precondition(inspect(host, [a]).group == a && inspect(ext, [a]).group == a)
        try fixture(ext, wid, [])
        precondition(inspect(host, [a]).issue == .missingWidgetGroup)
        try fixture(host, hostID, [])
        precondition(inspect(host, [a]).issue == .missingAppGroup)
        try fixture(host, hostID, [b,a])
        try fixture(ext, wid, [a,b])
        precondition(inspect(host, [a,b]).issue == .ambiguous)
        try fixture(ext, "org.invalid.widget", [b])
        precondition(inspect(host, [b]).issue == .invalidExtension)
        try fixture(ext, wid, [b], build: "42")
        precondition(inspect(host, [b]).issue == .invalidExtension)
        try fixture(host, hostID, nil)
        try fixture(ext, wid, nil)
        precondition(inspect(host, [b]).group == b && inspect(ext, [b]).group == b)
        precondition(inspect(host, []).issue == .inaccessible)
        try plist(["Entitlements": ["com.apple.security.application-groups": [a]]])
            .write(to: host.appendingPathComponent("embedded.mobileprovision"))
        precondition(inspect(host, [a]).issue == .mismatch && inspect(ext, [b]).issue == .mismatch)
        try fixture(host, "com.dayline.student", [old])
        try fixture(ext, "com.dayline.student.widgets", [old])
        let unchanged = inspect(host, [old])
        precondition(unchanged.group == old && unchanged.folder?.lastPathComponent == "AevumWidget")
        precondition(!GroupHints.valid("group.*") && !GroupHints.valid("group.../bad"))
        print("PASS: signed app and widget, distinct teams, renamed IDs, profile fallback, no access, mismatches, ambiguous groups and legacy directory")
    }
}

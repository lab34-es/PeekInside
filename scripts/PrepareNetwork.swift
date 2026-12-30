import Foundation

typealias Plist = [String: Any]
let files = FileManager.default
let options = ProcessInfo.processInfo.environment
let networkKey = "com.apple.developer.networking.networkextension"
let installKey = "com.apple.developer.system-extension.install"
let groupsKey = "com.apple.security.application-groups"
let identifierKey = "com.apple.application-identifier"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("Network signing error. " + message + "\n").utf8))
    exit(1)
}

func plist(_ data: Data) throws -> Plist {
    guard let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? Plist else {
        fail("Invalid property list.")
    }
    return dict
}

func save(_ dict: Plist, to location: URL) throws {
    let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    try data.write(to: location, options: .atomic)
}

struct Profile {
    let bytes: Data
    let team: String
    let app: String
    let values: Plist
    let flavor: String

    init(_ variable: String) throws {
        guard let path = options[variable], !path.isEmpty else { fail("Set \(variable) to a macOS provisioning profile.") }
        bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        let decode = Process()
        let pipe = Pipe()
        decode.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        decode.arguments = ["cms", "-D", "-i", path]
        decode.standardOutput = pipe
        try decode.run()
        let decoded = pipe.fileHandleForReading.readDataToEndOfFile()
        decode.waitUntilExit()
        guard decode.terminationStatus == 0 else { fail("Unable to decode \(variable).") }
        let profile = try plist(decoded)
        guard let expires = profile["ExpirationDate"] as? Date, expires > Date(),
              let values = profile["Entitlements"] as? Plist,
              let team = values["com.apple.developer.team-identifier"] as? String,
              team.range(of: #"^[A-Z0-9]{10}\z"#, options: .regularExpression) != nil,
              let id = values[identifierKey] as? String, id.hasPrefix(team + "."),
              id.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+\z"#, options: .regularExpression) != nil,
              let modes = values[networkKey] as? [String],
              let flavor = modes.first(where: { ["content-filter-provider", "content-filter-provider-systemextension"].contains($0) })
        else { fail("\(variable) must grant the content filter capability for an explicit, unexpired macOS App ID.") }
        self.team = team
        self.values = values
        self.flavor = flavor
        app = String(id.dropFirst(team.count + 1))
    }

    func entitlements(group: String, installer: Bool) -> Plist {
        var result: Plist = [identifierKey: "\(team).\(app)", "com.apple.developer.team-identifier": team,
                             networkKey: [flavor], groupsKey: [group]]
        if installer {
            guard values[installKey] as? Bool == true else { fail("The app profile must grant System Extension installation.") }
            result[installKey] = true
        }
        return result
    }
}

func prepare() throws {
    let args = CommandLine.arguments
    guard args.count == 4 else { fail("Run build.sh to prepare the network extension.") }
    let container = URL(fileURLWithPath: args[1]).appendingPathComponent("Contents")
    let target = URL(fileURLWithPath: args[2])
    let output = URL(fileURLWithPath: args[3])
    let app = try Profile("NETWORK_APP_PROFILE")
    let ext = try Profile("NETWORK_EXTENSION_PROFILE")
    guard app.team == ext.team, app.flavor == ext.flavor, ext.app.hasPrefix(app.app + ".") else {
        fail("The profiles need matching teams and signing types, and the extension ID must start with the app ID.")
    }
    let group = "\(app.team).\(app.app)"
    let identity = ["App": app.app, "Provider": ext.app, "Team": app.team]
    let appInfo = container.appendingPathComponent("Info.plist")
    var host = try plist(Data(contentsOf: appInfo))
    var provider = try plist(Data(contentsOf: URL(fileURLWithPath: "features/Connections/resources/Extension.plist")))
    guard var net = provider["NetworkExtension"] as? Plist else { fail("Missing network extension settings.") }
    net["NEMachServiceName"] = group + ".connections"
    provider["NetworkExtension"] = net
    provider["CFBundleIdentifier"] = ext.app
    host["CFBundleIdentifier"] = app.app
    for field in ["CFBundleVersion", "CFBundleShortVersionString"] { provider[field] = host[field] }
    host["NSSystemExtensionUsageDescription"] = provider["NSSystemExtensionUsageDescription"]
    host["PeekInsideNetwork"] = identity
    provider["PeekInsideNetwork"] = identity
    let bundle = container.appendingPathComponent("Library/SystemExtensions/\(ext.app).systemextension/Contents")
    let bin = bundle.appendingPathComponent("MacOS")
    try files.createDirectory(at: bin, withIntermediateDirectories: true)
    try files.copyItem(at: target, to: bin.appendingPathComponent("ConnectionsExtension"))
    try save(host, to: appInfo)
    try save(provider, to: bundle.appendingPathComponent("Info.plist"))
    try app.bytes.write(to: container.appendingPathComponent("embedded.provisionprofile"))
    try ext.bytes.write(to: bundle.appendingPathComponent("embedded.provisionprofile"))
    try save(app.entitlements(group: group, installer: true), to: output.appendingPathComponent("app.entitlements"))
    try save(ext.entitlements(group: group, installer: false), to: output.appendingPathComponent("extension.entitlements"))
}

do { try prepare() } catch { fail(error.localizedDescription) }

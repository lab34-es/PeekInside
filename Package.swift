// swift-tools-version: 5.10
import PackageDescription
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let features = root.appendingPathComponent("features")
var targets: [Target] = [
    .target(name: "Contracts", path: "packages/Contracts"),
    .target(name: "NativeUI", dependencies: ["Contracts"], path: "packages/NativeUI")
]
var host: [Target.Dependency] = ["Contracts"]
var client: [Target.Dependency] = ["Contracts", "NativeUI", "Host"]

// A feature gets its own Swift modules. Only the composition roots wire features together.
for id in try! FileManager.default.contentsOfDirectory(atPath: features.path).sorted() where !id.hasPrefix(".") {
    func exists(_ layer: String) -> Bool {
        FileManager.default.fileExists(atPath: features.appendingPathComponent("\(id)/\(layer)").path)
    }
    var tests: [Target.Dependency] = ["Contracts"]
    var hostDependencies: [Target.Dependency] = ["Contracts"]
    if exists("wire") {
        targets.append(.target(name: id + "Wire", dependencies: ["Contracts"], path: "features/\(id)/wire"))
        hostDependencies.append(.target(name: id + "Wire"))
        tests.append(.target(name: id + "Wire"))
    }
    if exists("provider") {
        targets.append(.target(name: id + "Provider", dependencies: ["Contracts", .byName(name: id + "Wire")],
                               path: "features/\(id)/provider", linkerSettings: [.linkedLibrary("bsm")]))
        targets.append(.executableTarget(name: id + "Extension", dependencies: [.byName(name: id + "Provider")],
                                         path: "features/\(id)/extension"))
        tests.append(.target(name: id + "Provider"))
    }
    if exists("native") {
        targets.append(.target(name: id + "Native", path: "features/\(id)/native"))
        hostDependencies.append(.target(name: id + "Native"))
    }
    if exists("host") {
        targets.append(.target(name: id + "Host", dependencies: hostDependencies, path: "features/\(id)/host"))
        host.append(.target(name: id + "Host"))
        tests.append(.target(name: id + "Host"))
    }
    if exists("ui") {
        targets.append(.target(name: id + "UI", dependencies: ["Contracts", "NativeUI"], path: "features/\(id)/ui"))
        client.append(.target(name: id + "UI"))
        tests.append(.target(name: id + "UI"))
    }
    if exists("tests") {
        targets.append(.testTarget(name: id + "Tests", dependencies: tests, path: "features/\(id)/tests"))
    }
}
targets.append(.target(name: "Host", dependencies: host, path: "app/host"))
targets.append(.testTarget(name: "HostTests", dependencies: ["Host", "Contracts"], path: "app/tests"))
targets.append(.executableTarget(name: "PeekInside", dependencies: client, path: "app/client"))
targets.append(.testTarget(name: "ClientTests", dependencies: ["PeekInside", "Host", "Contracts", "ConnectionsHost", "ProcessListUI"], path: "app/clientTests"))
let package = Package(name: "PeekInside", platforms: [.macOS(.v14)], targets: targets)

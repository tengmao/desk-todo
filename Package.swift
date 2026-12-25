// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeskTodo",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "DeskTodo", targets: ["DeskTodo"])],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "TodoCore", dependencies: ["CSQLite"]),
        .executableTarget(name: "DeskTodo", dependencies: ["TodoCore"]),
        .testTarget(name: "TodoCoreTests", dependencies: ["TodoCore"])
    ],
    swiftLanguageModes: [.v5]
)

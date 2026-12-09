// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Mole",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Mole", targets: ["Mole"]),
               .executable(name: "MolePrivilegedHelper", targets: ["MolePrivilegedHelper"]),
               .executable(name: "MolePrivilegeClient", targets: ["MolePrivilegeClient"])],
    targets: [
        .target(name: "MolePrivilege"),
        .target(name: "MoleCore", dependencies: ["MolePrivilege"]),
        .executableTarget(name: "MolePrivilegedHelper", dependencies: ["MolePrivilege"]),
        .executableTarget(name: "MolePrivilegeClient", dependencies: ["MolePrivilege"]),
        .executableTarget(name: "Mole", dependencies: ["MoleCore", "MolePrivilege"]),
        .testTarget(name: "MoleCoreTests", dependencies: ["MoleCore", "MolePrivilege"]),
        .testTarget(name: "MoleUITests", dependencies: ["Mole", "MoleCore"])
    ]
)

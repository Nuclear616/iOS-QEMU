// swift-tools-version: 6.0
// Runs Sources/VirtualPhone.swift of the app on a computer, see main.swift. It needs the packages of Light Touch in
// upstream-lighttouchmac, with prepare-converter.sh applied. On Linux, lzfse unpacks what Apple's library does on iOS:
// swift build -Xcc -I<lzfse>/src -Xlinker <liblzfse.a>
import PackageDescription

let packages = "../../../upstream-lighttouchmac/Packages/"
let package = Package(
    name: "VirtualPhoneTest",
    platforms: [.macOS(.v13)],
    dependencies: [.package(path: packages + "FirmwareKit"), .package(path: packages + "HostRuntime")],
    targets: [
        .target(name: "IOS64Disk", linkerSettings: [.linkedLibrary("z"), .linkedLibrary("compression", .when(platforms: [.macOS]))]),
        .executableTarget(
            name: "VirtualPhoneTest",
            dependencies: [
                .product(name: "FirmwareKit", package: "FirmwareKit"),
                .product(name: "HostRuntime", package: "HostRuntime"),
                "IOS64Disk"
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)

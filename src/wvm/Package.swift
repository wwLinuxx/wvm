// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "wvm",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "wvm", targets: ["wvm"]), .executable(name: "WVMApp", targets: ["WVMApp"]), .library(name: "WVMKit", targets: ["WVMKit"])],
    targets: [
        .target(name: "WVMKit"),
        .executableTarget(name: "wvm", dependencies: ["WVMKit"]),
        .executableTarget(name: "WVMApp", dependencies: ["WVMKit"]),
        .testTarget(name: "WVMKitTests", dependencies: ["WVMKit"]),
        .testTarget(name: "wvmTests", dependencies: ["wvm"]),
    ],
    swiftLanguageModes: [.v5]
)

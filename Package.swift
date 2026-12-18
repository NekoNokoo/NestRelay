// swift-tools-version: 5.10
import PackageDescription

let package = Package(
  name: "Relay", platforms: [.macOS(.v14)],
  targets: [
    .target(name: "RelayCore", path: "Sources/Core"),
    .testTarget(name: "RelayTests", dependencies: ["RelayCore"], path: "Tests"),
  ])

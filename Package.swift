// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

let commonCompileSettings: [SwiftSetting] = [
  .enableUpcomingFeature("MemberImportVisibility")
  // .unsafeFlags(["-warnings-as-errors"])
  // .enableExperimentalFeature("StrictConcurrency")
  // .unsafeFlags(["-strict-concurrency=complete", "-warn-concurrency"])
]

let toolCompileSettings =
  commonCompileSettings + [
    .unsafeFlags(
      ["-parse-as-library"],
      .when(platforms: [.windows]
      ))
  ]

let package = Package(
  name: "hylo-lsp",

  platforms: [
    .macOS(.v26)
  ],

  products: [
    .library(name: "HyloLanguageServerCore", targets: ["HyloLanguageServerCore"]),
    .executable(name: "hylo-language-server", targets: ["hylo-language-server"]),
  ],
  dependencies: [
    .package(url: "https://github.com/groue/Semaphore", from: "0.0.8"),
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.1.4"),
    .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
    .package(url: "https://github.com/ChimeHQ/JSONRPC.git", from: "0.9.0"),
    .package(
      url: "https://github.com/ChimeHQ/LanguageServer",
      revision: "2bbf9508fdf6f7a17b2c34776b7485af73de338a"),
    .package(
      url: "https://github.com/ChimeHQ/LanguageServerProtocol",
      revision: "48ab36295c56c6cc5ba783a37a0c1324fef54ff6"),
    .package(path: "./hylo-new"),
  ],
  targets: [

    .target(
      name: "HyloLanguageServerCore",
      dependencies: [
        .product(name: "Logging", package: "swift-log"),
        "JSONRPC",
        "LanguageServerProtocol",
        .product(name: "HyloFrontEnd", package: "hylo-new"),
      ],
      swiftSettings: commonCompileSettings
    ),

    .executableTarget(
      name: "hylo-language-server",
      dependencies: [
        "HyloLanguageServerCore",
        "Semaphore",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "Logging", package: "swift-log"),
        "JSONRPC",
        "LanguageServer",
        "LanguageServerProtocol",
        .product(name: "HyloFrontEnd", package: "hylo-new"),
        .product(name: "HyloStandardLibrary", package: "hylo-new"),
      ],
      swiftSettings: toolCompileSettings
    ),

    .target(
      name: "MessageDriver",
      dependencies: [
        "HyloLanguageServerCore",
        .product(name: "Logging", package: "swift-log"),
        "JSONRPC",
        "LanguageServerProtocol",
        .product(name: "HyloFrontEnd", package: "hylo-new"),
      ],
      swiftSettings: commonCompileSettings
    ),

    .testTarget(
      name: "MessageDriverTests",
      dependencies: [
        "MessageDriver",
        "HyloLanguageServerCore",
        .product(name: "Logging", package: "swift-log"),
        "JSONRPC",
        "LanguageServerProtocol",
        .product(name: "HyloFrontEnd", package: "hylo-new"),
        .product(name: "HyloStandardLibrary", package: "hylo-new"),
      ],
      swiftSettings: commonCompileSettings
    ),

    .testTarget(
      name: "NativeDriverTests",
      dependencies: [
        "hylo-language-server",
        "HyloLanguageServerCore",
        .product(name: "Logging", package: "swift-log"),
        "JSONRPC",
        "LanguageServer",
        "LanguageServerProtocol",
        "Semaphore",
      ],
      swiftSettings: commonCompileSettings
    ),

    .testTarget(
      name: "HyloLanguageServerCoreTests",
      dependencies: [
        "HyloLanguageServerCore",
        "JSONRPC",
        "LanguageServerProtocol",
        .product(name: "Logging", package: "swift-log"),
        .product(name: "HyloFrontEnd", package: "hylo-new"),
        .product(name: "HyloStandardLibrary", package: "hylo-new"),
      ],
      swiftSettings: commonCompileSettings
    ),
  ]
)

/// `true` iff the WebAssembly driver is built, which needs a WebAssembly Swift SDK.
let buildsWebAssemblyDriver = ProcessInfo.processInfo.environment["HYLO_LSP_WASM"] != nil

/// The size in bytes of the WebAssembly driver's stack, 8 MB because the frontend recurses once
/// per nesting level of a program.
let reactorStackSize = 8 << 20

/// The linker flags of the WebAssembly driver.
///
/// The driver is a reactor: it has no main loop, and its host calls the functions it exports. Its
/// stack comes first in memory, so that overflowing the stack traps instead of overwriting data.
/// Data must then start past the stack, overriding the address at which the Swift driver makes it
/// start.
let reactorLinkerFlags = [
  "-Xclang-linker", "-mexec-model=reactor",
  "-Xlinker", "--stack-first",
  "-Xlinker", "-z", "-Xlinker", "stack-size=\(reactorStackSize)",
  "-Xlinker", "--global-base=\(reactorStackSize)",
]

if buildsWebAssemblyDriver {
  package.products.append(
    .executable(name: "hylo-language-server-wasm", targets: ["hylo-language-server-wasm"]))
  package.targets.append(
    .executableTarget(
      name: "hylo-language-server-wasm",
      dependencies: ["MessageDriver"],
      swiftSettings: commonCompileSettings,
      linkerSettings: [.unsafeFlags(reactorLinkerFlags)]))
}

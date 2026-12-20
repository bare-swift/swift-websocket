// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import PackageDescription

let package = Package(
    name: "swift-websocket",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "WebSocket", targets: ["WebSocket"])
    ],
    dependencies: [
        .package(url: "https://github.com/bare-swift/swift-sha1", from: "0.1.0"),
        .package(url: "https://github.com/bare-swift/swift-base64.git", from: "1.0.0"),
        .package(url: "https://github.com/bare-swift/swift-http.git", from: "0.1.0"),
        .package(url: "https://github.com/bare-swift/swift-http1.git", from: "0.1.0"),
        .package(url: "https://github.com/bare-swift/swift-httparse.git", from: "0.1.0"),
        .package(url: "https://github.com/bare-swift/swift-deflate.git", from: "0.8.0"),
        .package(url: "https://github.com/bare-swift/swift-bytes.git", from: "1.0.0"),
        .package(url: "https://github.com/swiftlang/swift-docc-plugin.git", from: "1.4.0")
    ],
    targets: [
        .target(
            name: "WebSocket",
            dependencies: [
                .product(name: "SHA1", package: "swift-sha1"),
                .product(name: "Base64", package: "swift-base64"),
                .product(name: "HTTP", package: "swift-http"),
                .product(name: "HTTP1", package: "swift-http1"),
                .product(name: "HTTPParse", package: "swift-httparse"),
                .product(name: "Deflate", package: "swift-deflate"),
                .product(name: "Bytes", package: "swift-bytes")
            ]
        ),
        .testTarget(
            name: "WebSocketTests",
            dependencies: [
                "WebSocket",
                .product(name: "HTTP", package: "swift-http"),
                .product(name: "Deflate", package: "swift-deflate"),
                .product(name: "Bytes", package: "swift-bytes")
            ]
        )
    ]
)

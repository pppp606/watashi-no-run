// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RunKit",
    defaultLocalization: "ja",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "RunCore", targets: ["RunCore"]),
        .library(name: "RunServices", targets: ["RunServices"]),
    ],
    dependencies: [
        // シリーズ共有のコード（隣に置いた watashi-no-kihon）
        .package(path: "../../../watashi-no-kihon"),
    ],
    targets: [
        /// 純粋な計算ロジック（距離・ペース・ラップ・読み上げの判定と文言・コーチの文脈）。UI・通信に依存しない
        .target(name: "RunCore"),
        /// 通信・端末内保存（LLM、コーチ、Keychain）
        .target(name: "RunServices", dependencies: ["RunCore", .product(name: "SeriesShared", package: "watashi-no-kihon")]),
        .testTarget(name: "RunCoreTests", dependencies: ["RunCore"]),
        .testTarget(name: "RunServicesTests", dependencies: ["RunServices", "RunCore", .product(name: "SeriesShared", package: "watashi-no-kihon")]),
    ]
)

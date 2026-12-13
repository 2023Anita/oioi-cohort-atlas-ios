// swift-tools-version:6.0
// CohortCore — pure-Swift logic of OiOi Cohort Atlas · 队列图谱 (no Apple UI frameworks).
//   CohortCore  : data model, field dictionary, CSV/XLSX, lab-report parser, unit conversion,
//                 derivation rules, missing-data analysis, QC, exporters, de-identification, demo data.
//   CohortStore : SQLite persistence (GRDB) — schema, migrations, repository, audit log, frozen versions.
// Both build and test on Linux (`swift test`) and are linked into the iOS app target.
import PackageDescription

let package = Package(
    name: "CohortCore",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "CohortCore", targets: ["CohortCore"]),
        .library(name: "CohortStore", targets: ["CohortStore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        // CryptoKit on Linux (tests): swift-crypto has the same API. Apple platforms use CryptoKit itself.
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0"),
    ],
    targets: [
        .target(name: "CohortCore", dependencies: [
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        .target(name: "CohortStore", dependencies: [
            "CohortCore",
            .product(name: "GRDB", package: "GRDB.swift"),
        ]),
        .testTarget(name: "CohortCoreTests", dependencies: ["CohortCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "CohortStoreTests", dependencies: ["CohortStore", "CohortCore"]),
    ]
)

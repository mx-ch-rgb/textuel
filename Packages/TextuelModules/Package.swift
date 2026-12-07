// swift-tools-version: 6.0
// Textuel — modules SwiftPM. Aucune dépendance tierce.
import PackageDescription

let testSettings: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "TextuelModules",
    defaultLocalization: "fr",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TextuelKit", targets: ["TextuelKit"]),
        .library(name: "Crypto", targets: ["Crypto"]),
        .library(name: "Sanitizer", targets: ["Sanitizer"]),
        .library(name: "Storage", targets: ["Storage"]),
        .library(name: "ProtocolAdapters", targets: ["ProtocolAdapters"]),
        .library(name: "MailCore", targets: ["MailCore"]),
        .library(name: "UI", targets: ["UI"]),
    ],
    targets: [
        // Modèles du domaine. Aucune dépendance de protocole.
        .target(name: "TextuelKit"),
        // Empreintes, chiffrement symétrique local, détection PGP (PGP reporté).
        .target(name: "Crypto", dependencies: ["TextuelKit"]),
        // Moteur « texte brut absolu » : MIME → texte, jamais de rendu.
        .target(name: "Sanitizer", dependencies: ["TextuelKit", "Crypto"]),
        // SQLite chiffré (colonnes AES-GCM), Keychain, quarantaine.
        .target(name: "Storage", dependencies: ["TextuelKit", "Crypto"],
                linkerSettings: [.linkedLibrary("sqlite3")]),
        // IMAP/SMTP, JMAP, Microsoft Graph, OAuth2.
        .target(name: "ProtocolAdapters", dependencies: ["TextuelKit", "Sanitizer", "Crypto"]),
        // Logique métier : synchronisation, file d'envoi, résolution de liens.
        .target(name: "MailCore", dependencies: ["TextuelKit", "Sanitizer", "Crypto", "Storage", "ProtocolAdapters"]),
        // Interface SwiftUI.
        .target(name: "UI", dependencies: ["TextuelKit", "MailCore", "Sanitizer", "Crypto", "Storage", "ProtocolAdapters"]),

        // Tests en mode de langage Swift 5 : les doublures (mocks) n'ont pas besoin de la vérification stricte.
        .testTarget(name: "TextuelKitTests", dependencies: ["TextuelKit"], swiftSettings: testSettings),
        .testTarget(name: "CryptoTests", dependencies: ["Crypto"], swiftSettings: testSettings),
        .testTarget(name: "SanitizerTests", dependencies: ["Sanitizer", "TextuelKit"], swiftSettings: testSettings),
        .testTarget(name: "StorageTests", dependencies: ["Storage", "Crypto", "TextuelKit"], swiftSettings: testSettings),
        .testTarget(name: "ProtocolAdaptersTests", dependencies: ["ProtocolAdapters", "TextuelKit", "Sanitizer", "Crypto"], swiftSettings: testSettings),
        .testTarget(name: "MailCoreTests", dependencies: ["MailCore", "ProtocolAdapters", "Storage", "TextuelKit", "Sanitizer", "Crypto"], swiftSettings: testSettings),
        .testTarget(name: "UITests", dependencies: ["UI", "MailCore", "TextuelKit", "Storage"], swiftSettings: testSettings),
    ]
)

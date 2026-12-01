import Foundation

enum ETFBasketHistoryPaths {
    static let folderName = "ETFTurnover/v1"

    static func localRoot() throws -> URL {
        try Database.defaultDirectory()
            .appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent("days", isDirectory: true)
    }

    static func localBase() throws -> URL {
        try Database.defaultDirectory()
            .appendingPathComponent(folderName, isDirectory: true)
    }

    static func cloudRoot() -> URL? {
        guard FileManager.default.ubiquityIdentityToken != nil,
              let ubiq = FileManager.default.url(forUbiquityContainerIdentifier: nil) else { return nil }
        return ubiq.appendingPathComponent(folderName, isDirectory: true)
    }

    static func dayFileName(_ day: String) -> String { "\(day).bin.lzfn" }
}

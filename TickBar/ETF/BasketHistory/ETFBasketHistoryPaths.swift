import Foundation

enum ETFBasketHistoryPaths {
    static let folderName = "ETFTurnover/v1"

    static func localRoot() throws -> URL {
        try localBase().appendingPathComponent("days", isDirectory: true)
    }

    static func localBase() throws -> URL {
        try Database.defaultDirectory()
            .appendingPathComponent(folderName, isDirectory: true)
    }

    static func dayFileName(_ day: String) -> String { "\(day).bin.lzfn" }
}

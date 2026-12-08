import Compression
import Foundation

enum ETFBasketHistoryCompression {
    private static let magic = Data("TBH1".utf8)

    private static func cachedEncoder() -> JSONEncoder {
        let key = "TickBar.ArchiveEncoder"
        if let existing = Thread.current.threadDictionary[key] as? JSONEncoder {
            return existing
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        Thread.current.threadDictionary[key] = encoder
        return encoder
    }

    private static func cachedDecoder() -> JSONDecoder {
        let key = "TickBar.ArchiveDecoder"
        if let existing = Thread.current.threadDictionary[key] as? JSONDecoder {
            return existing
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        Thread.current.threadDictionary[key] = decoder
        return decoder
    }

    static func compress(_ archive: ETFBasketSessionArchive) throws -> Data {
        let json = try cachedEncoder().encode(archive)
        let bufferSize = max(json.count + json.count / 16 + 64, 64)
        var out = Data(count: bufferSize)
        let written = json.withUnsafeBytes { src -> Int in
            guard let srcBase = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return out.withUnsafeMutableBytes { dst -> Int in
                guard let dstBase = dst.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(dstBase, bufferSize, srcBase, json.count, nil, COMPRESSION_LZFSE)
            }
        }
        guard written > 0, written < bufferSize else { throw ETFBasketHistoryError.compressionFailed }
        out.count = written
        return magic + out
    }

    static func decompress(_ data: Data) throws -> ETFBasketSessionArchive {
        guard data.count > magic.count, data.prefix(magic.count) == magic else {
            throw ETFBasketHistoryError.invalidFormat
        }
        let payload = Data(data.suffix(from: magic.count))
        let guess = payload.count * 4 + 4096
        var buffer = Data(count: guess)
        var decoded = 0
        var capacity = guess
        while true {
            decoded = payload.withUnsafeBytes { src -> Int in
                guard let srcBase = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return buffer.withUnsafeMutableBytes { dst -> Int in
                    guard let dstBase = dst.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(dstBase, capacity, srcBase, payload.count, nil, COMPRESSION_LZFSE)
                }
            }
            if decoded > 0 && decoded < capacity { break }
            capacity *= 2
            if capacity > 8 * 1024 * 1024 { throw ETFBasketHistoryError.compressionFailed }
            buffer = Data(count: capacity)
        }
        buffer.count = decoded
        return try cachedDecoder().decode(ETFBasketSessionArchive.self, from: buffer)
    }
}

enum ETFBasketHistoryError: Error {
    case compressionFailed
    case invalidFormat
    case dayNotFound
}

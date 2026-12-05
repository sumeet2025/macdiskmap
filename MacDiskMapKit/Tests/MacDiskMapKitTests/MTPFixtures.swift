import Foundation
@testable import MacDiskMapKit

/// Packets built byte-by-byte from the PTP/MTP spec layouts by a separate script
/// (macdiskmap-notes/mtp-fixtures/gen.py), so the decoder is checked against something other than
/// MacDiskMap's own encoder. Modelled on what an Android phone sends; not a USB capture.
enum MTPFixtures {
    static let openSession = "10000000010002100000000001000000"
    static let deviceInfoData = "e900000002000110010000006400060000006400266d006900630072006f0073006f00660074002e0063006f006d003a00200031002e0030003b00200061006e00640072006f00690064002e0063006f006d003a00200031002e0030003b00000000000c0000000110021003100410051007100810091001980298039805980400000002400340044005400200000001d402d400000000030000000030013001380747006f006f0067006c00650000000850006900780065006c002000380000000431002e00300000000f33004100320038003100460044004a004800300030004100420043000000"
    static let okResponse = "0c0000000300012001000000"
    static let storageIDsData = "1c000000020004100200000003000000010001000000020001000200"
    static let storageInfoData = "5800000002000510030000000300020000000000ca9a3b00000000e8764817000000ffffffff1849006e007400650072006e0061006c0020007300680061007200650064002000730074006f007200610067006500000000"
    static let objectInfoData = "aa0000000200081004000000010001000b300000ffffffff00000000000000000000000000000000000000000000000000002a00000000000000000000000000115600490044005f00320030003200340030003100300031002e006d00700034000000103200300032003400300031003000310054003100320030003000300030000000123200300032003400300031003000320054003000380033003000310035002e003000000000"
    static let propListData = "af0000000200059805000000070000000101000007dcffff07430061006d0065007200610000000101000002dc040001300201000007dcffff086200690067002e006d006b00760000000201000004dc080000000040010000000201000009dcffff113200300032003300310032003300310054003200330035003900350039005a00000002010000341204400300000001000200030003010000ffdc0a00000102030405060708090a0b0c0d0e0f"

    static func bytes(_ hex: String) -> [UInt8] {
        var result: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            result.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return result
    }

    static func okResponse(transactionID: UInt32) -> [UInt8] {
        MTPContainer(type: .response, code: MTPResponseCode.ok, transactionID: transactionID).encoded()
    }
}

/// Replays scripted USB transfers and records what was written.
final class ScriptedTransport: MTPTransport {
    var transfers: [[UInt8]]
    var written: [[UInt8]] = []
    /// Split every transfer into reads of at most this many bytes (simulates a small read buffer).
    var maxRead: Int?

    init(_ transfers: [[UInt8]]) { self.transfers = transfers }

    func write(_ bytes: [UInt8], timeout: TimeInterval) throws { written.append(bytes) }

    func read(maxLength: Int, timeout: TimeInterval) throws -> [UInt8] {
        guard !transfers.isEmpty else { throw MTPError.timeout }
        let limit = min(maxLength, maxRead ?? maxLength)
        var first = transfers.removeFirst()
        if first.count > limit {
            transfers.insert(Array(first[limit...]), at: 0)
            first = Array(first[..<limit])
        }
        return first
    }

    func close() {}
}

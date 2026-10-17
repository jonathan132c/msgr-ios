import Foundation

/// `GET /accounts/blocks` response (MSGR-2.5-SERVER): the acis the calling account blocked, lowercase, oldest block
/// first. The relay keeps only this list; message requests stay client-side. Its description never prints the acis
/// (who blocks whom is social-graph metadata).
public struct BlockList: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let blocks: [String]

    public init(blocks: [String]) {
        self.blocks = blocks
    }

    public var description: String {
        "BlockList(\(blocks.count) acis)"
    }

    public var debugDescription: String {
        description
    }
}

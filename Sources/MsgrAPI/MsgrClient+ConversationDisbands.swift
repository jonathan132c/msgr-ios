import Foundation

public struct ConversationDisbandEvent: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case direct, group
    }

    public let id: UUID
    public let kind: Kind
    public let target: UUID
    public let cutoff: Int64
}

private struct DisbandPage: Decodable {
    let events: [ConversationDisbandEvent]
}

private struct DirectDisbandRequest: Encodable {
    let peer: String
}

public extension MsgrClient {
    func disbandDirect(peer: String) async throws(MsgrAPIError) -> ConversationDisbandEvent {
        try await send(
            .post, ["conversation-disbands", "direct"], auth: .device, body: DirectDisbandRequest(peer: peer)
        )
    }

    func fetchConversationDisbands() async throws(MsgrAPIError) -> [ConversationDisbandEvent] {
        let page: DisbandPage = try await send(.get, ["conversation-disbands"], auth: .device)
        return page.events
    }

    func acknowledgeConversationDisband(_ id: UUID) async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(.delete, ["conversation-disbands", id.uuidString.lowercased()], auth: .device)
    }
}

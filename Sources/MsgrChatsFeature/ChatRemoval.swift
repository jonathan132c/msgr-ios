/// The chat-list's injected local-delete and disband actions.
public struct ChatRemoval {
    let canDisbandGroup: @MainActor (String) -> Bool
    let perform: @MainActor (String, Bool, Bool) async throws -> Void

    public init(
        canDisbandGroup: @escaping @MainActor (String) -> Bool,
        perform: @escaping @MainActor (String, Bool, Bool) async throws -> Void
    ) {
        self.canDisbandGroup = canDisbandGroup
        self.perform = perform
    }
}

struct ChatRemovalRequest {
    let row: ChatRow
    let disband: Bool

    var action: String {
        disband ? "Disband" : "Delete for me"
    }

    var title: String {
        "\(disband ? "Disband" : "Delete") \(row.name)?"
    }

    var message: String {
        if !disband {
            return "This removes the conversation and its messages from this device."
        }
        return row.isGroup
            ? "This removes the group and its messages for every member."
            : "This removes the conversation and its messages for both people."
    }
}

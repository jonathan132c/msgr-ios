import MsgrProtocol

/// Protects every encrypted call step, including ICE sent by the coordinator after a CallKit action returns.
@MainActor
enum CallDatabaseSignaling {
    private final class Send {
        var task: Task<Result<Void, MessageSendFailure>, Never>?
        var expired = false
    }

    static func send(
        _ call: CallContent,
        to aci: String,
        lifecycle: BackgroundDatabaseLifecycle,
        resolve: @escaping @Sendable () throws -> MessageSender
    ) async throws(MessageSendFailure) {
        guard !Task.isCancelled else { throw .network }
        let send = Send()
        guard let lease = lifecycle.beginWake(name: "msgr.call.signaling", stop: {
            send.expired = true
            send.task?.cancel()
        }) else { throw .storage }
        defer { lifecycle.finish(lease) }
        let task = Task { () -> Result<Void, MessageSendFailure> in
            guard !Task.isCancelled else { return .failure(.network) }
            do {
                let sender = try resolve()
                try await sender.sendCall(call, to: aci)
                return .success(())
            } catch let failure as MessageSendFailure {
                return .failure(failure)
            } catch {
                return .failure(.storage)
            }
        }
        send.task = task
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard !send.expired else { throw .network }
        try result.get()
    }
}

/// The envelope type typing indicators travel in (MSGR-4.22-IOS, MSGR-5.16-SERVER): the relay keys its push decision on
/// it, so a typing indicator never wakes the recipient with an alert. `MessageSender.sendTyping` tags every item of the
/// batch with it; the ciphertext inside is a PreKeySignalMessage or a SignalMessage, exactly as in a `prekey` /
/// `ciphertext` envelope, and `EnvelopeProcessor` tells them apart by parsing. It applies only a typing document from
/// this envelope type; any other document is decrypted (the ratchet stays in step) and recorded guid-only.
public enum TypingEnvelope {
    public static let type = "typing"
}

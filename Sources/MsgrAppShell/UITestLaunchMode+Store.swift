#if DEBUG
    import Foundation

    /// DEBUG builds only (MSGR-5.13-IOS): `-msgr-ui-test-store <name>` pins a UI-test launch's throwaway SQLCipher
    /// database and attachment store to `<temporary directory>/msgr-ui-test-store-<name>`, so a UI test can terminate
    /// the app and relaunch it onto the same store (a card rendered "after restart"). The name is the test's own (a
    /// UUID), letters, digits and `-` only; anything else pins nothing. The directory is always inside the app's
    /// temporary directory — never `msgr.sqlite`, Application Support or the real Keychain — and its in-memory
    /// keychain is given `pinnedStoreKey`, a test-only key, so the reopened file decrypts. Compiled out of Release.
    extension UITestLaunchMode {
        static let storeArgument = "-msgr-ui-test-store"

        /// The test-only SQLCipher key of a pinned store (32 bytes, like a real `dbKey`).
        static let pinnedStoreKey = Data(repeating: 0x5C, count: 32)

        /// The pinned store's directory, or nil without (or with an invalid) `-msgr-ui-test-store <name>`.
        static func pinnedStoreDirectory(arguments: [String] = ProcessInfo.processInfo.arguments) -> URL? {
            guard isActive(arguments: arguments),
                  let index = arguments.firstIndex(of: storeArgument), arguments.indices.contains(index + 1)
            else { return nil }
            let name = arguments[index + 1]
            guard !name.isEmpty, name.count <= 64,
                  name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            else { return nil }
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("msgr-ui-test-store-\(name)", isDirectory: true)
        }
    }
#endif

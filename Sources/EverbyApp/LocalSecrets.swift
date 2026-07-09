enum LocalSecrets {
    /// Optional build-time seed. If non-empty, it is moved into the macOS Keychain on
    /// first launch and never stored in the JSON state file. Leave empty for normal
    /// builds; enter the key once in Preferences instead.
    static let bundledOpenRouterAPIKey = ""
}

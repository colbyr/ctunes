import Foundation

public enum PlexError: Error, Sendable {
    case keychain(OSStatus)
    case http(status: Int, body: String?)
    case decoding(underlying: String, body: String?)
    case noServerReachable
    case authorizationTimedOut
    case notAuthenticated
    /// The library is a snapshot; the server has to answer for this.
    case offline
}

extension PlexError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .keychain(let status):
            return "Keychain error \(status)."
        case .http(let status, let body):
            return "Server returned HTTP \(status).\(body.map { " \($0)" } ?? "")"
        case .decoding(let underlying, _):
            return "Couldn't read the server's response: \(underlying)"
        case .noServerReachable:
            return "Couldn't reach a Plex server. Check that Local Network is on for Disc Changer in Settings › Privacy & Security."
        case .authorizationTimedOut:
            return "Plex didn't approve the sign-in in time. Try again?"
        case .notAuthenticated:
            return "Not signed in to Plex."
        case .offline:
            return "Not available offline."
        }
    }
}

import Foundation

/// Keeps notification banners readable without changing the complete message
/// retained in Everby's local transcript.
public enum NotificationText {
    public static let maximumBannerLength = 120

    public static func bannerBody(
        from value: String,
        maximumLength: Int = maximumBannerLength
    ) -> String {
        let text = value.trimmedAndCollapsedWhitespace()
        guard maximumLength > 1, text.count > maximumLength else {
            return text
        }

        let prefix = String(text.prefix(maximumLength - 1))
        let shortened: String
        if let boundary = prefix.lastIndex(where: { $0.isWhitespace }) {
            let candidate = String(prefix[..<boundary]).trimmedAndCollapsedWhitespace()
            shortened = candidate.isEmpty ? prefix : candidate
        } else {
            shortened = prefix
        }
        return shortened + "…"
    }
}

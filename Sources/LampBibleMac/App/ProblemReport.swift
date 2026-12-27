import Foundation

/// A report of something wrong with Lamp, begun for the person who will finish
/// and send it: an email, or an issue on GitHub. It says which Lamp and which
/// macOS. An email is all in view before it goes; opening the issue's form
/// tells GitHub the two versions, and nothing is published until it is sent.
struct ProblemReport {
    let version: String
    let build: String
    let system: String

    var text: String {
        """
        What happened:


        What you expected:


        How to make it happen again, if you know:


        Lamp Bible for Mac \(version) (\(build)), macOS \(system)
        """
    }

    var email: URL? {
        // Mail reads a query's lines as CRLF (RFC 6068).
        url("mailto:hello@lampbible.com", ["subject": "Lamp Bible for Mac: a problem",
                                             "body": text.replacingOccurrences(of: "\n", with: "\r\n")])
    }

    var issue: URL? {
        url("https://github.com/mattsbennett/lamp-bible-macos/issues/new", ["body": text])
    }

    private func url(_ address: String, _ query: KeyValuePairs<String, String>) -> URL? {
        // Only what needs no escaping anywhere: a "+" or "&" of the text's own
        // would otherwise be read as a space or the end of it.
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let fields = query.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }
        return URL(string: address + "?" + fields.joined(separator: "&"))
    }
}

extension ProblemReport {
    init(bundle: Bundle = .main, system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) {
        func value(_ key: String) -> String { bundle.object(forInfoDictionaryKey: key) as? String ?? "unknown" }
        self.init(
            version: value("CFBundleShortVersionString"), build: value("CFBundleVersion"),
            system: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
        )
    }
}

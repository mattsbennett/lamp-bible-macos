import Foundation
import Testing
@testable import LampBibleMac

struct ProblemReportTests {
    private let report = ProblemReport(version: "0.1.0+a&b", build: "2", system: "15.6.1")

    private func fields(_ url: URL?) throws -> [String: String] {
        let parts = try #require(url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        // A form reads a "+" as a space, so none may be left bare.
        #expect(parts.percentEncodedQuery?.contains("+") == false)
        return Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    @Test func anEmailSaysWhichLampAndWhichMacOS() throws {
        let email = try #require(report.email)
        #expect(email.scheme == "mailto")
        #expect(URLComponents(url: email, resolvingAgainstBaseURL: false)?.path.hasSuffix("@lampbible.com") == true)
        let fields = try fields(email)
        #expect(fields == [
            "subject": "Lamp Bible for Mac: a problem",
            "body": report.text.split(separator: "\n", omittingEmptySubsequences: false).joined(separator: "\r\n"),
        ])
        #expect(report.text.hasSuffix("Lamp Bible for Mac 0.1.0+a&b (2), macOS 15.6.1"))
    }

    @Test func anIssueIsBegunInTheMacsRepository() throws {
        let issue = try #require(report.issue)
        #expect(issue.absoluteString.hasPrefix("https://github.com/mattsbennett/lamp-bible-macos/issues/new?"))
        #expect(try fields(issue) == ["body": report.text])
    }
}

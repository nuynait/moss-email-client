import XCTest
@testable import MossMailCore

final class GoogleClientTests: XCTestCase {
    private func write(_ json: String) throws -> String {
        let path = NSTemporaryDirectory() + "client-\(UUID().uuidString).json"
        try json.write(toFile: path, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        return path
    }

    /// The JSON's project id links the app to the right project in the Cloud console.
    func testClientKnowsItsProject() throws {
        let path = try write(#"{"installed":{"client_id":"id-1","project_id":"some-project-1","client_secret":"x"}}"#)
        XCTAssertEqual(try OAuthClientConfig.load(path: path).projectId, "some-project-1")
        XCTAssertTrue(OAuthClientConfig.isDesktopClient(path: path))
    }

    func testClientWithoutAProjectStillLoads() throws {
        let path = try write(#"{"installed":{"client_id":"id-1"}}"#)
        let c = try OAuthClientConfig.load(path: path)
        XCTAssertEqual(c.clientId, "id-1")
        XCTAssertNil(c.projectId)
    }

    /// Only Google's "API not turned on" 403 leads to the Gmail API's page; other refusals keep their own text.
    func testAPISwitchedOffIsRecognized() {
        let off = #"{"error":{"code":403,"message":"Gmail API has not been used in project 123 before or it is disabled. Enable it by visiting the console then retry.","errors":[{"reason":"accessNotConfigured"}],"status":"PERMISSION_DENIED"}}"#
        let scopes = #"{"error":{"code":403,"message":"Request had insufficient authentication scopes.","errors":[{"reason":"insufficientPermissions"}]}}"#
        XCTAssertTrue(LiveGmailClient.isAPIDisabled(LiveGmailClient.reason(Data(off.utf8)) ?? ""))
        XCTAssertFalse(LiveGmailClient.isAPIDisabled(LiveGmailClient.reason(Data(scopes.utf8)) ?? ""))
        XCTAssertFalse(LiveGmailClient.isAPIDisabled("rateLimitExceeded: Quota exceeded"))
        XCTAssertFalse(GmailError.apiDisabled.isTransient)
    }
}

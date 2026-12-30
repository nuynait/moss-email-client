import XCTest
@testable import MossMailCore

final class SettingsCarryOverTests: XCTestCase {
    private var domain = ""
    private var store: UserDefaults!

    override func setUp() {
        domain = "mossmail-test-\(UUID().uuidString)"
        store = UserDefaults(suiteName: domain)
    }

    override func tearDown() { store.removePersistentDomain(forName: domain) }

    func testCopiesOldSettingsOnce() {
        let old: [String: Any] = ["dataFolderPath": "/Volumes/Mail", "look": "mail", "mossRepoPath": "~/moss"]
        XCTAssertEqual(SettingsCarryOver.run(old: old, into: store, newDomain: domain), ["dataFolderPath", "look"])
        XCTAssertEqual(store.string(forKey: "dataFolderPath"), "/Volumes/Mail")
        XCTAssertNil(store.object(forKey: "mossRepoPath"))
        // A later launch leaves the new settings alone, whatever the old ones say.
        store.set("terminal", forKey: "look")
        store.removeObject(forKey: "dataFolderPath")
        XCTAssertEqual(SettingsCarryOver.run(old: old, into: store, newDomain: domain), [])
        XCTAssertEqual(store.string(forKey: "look"), "terminal")
        XCTAssertNil(store.string(forKey: "dataFolderPath"))
    }

    func testKeepsWhatTheNewAppAlreadyHas() {
        store.set("terminal", forKey: "look")
        XCTAssertEqual(SettingsCarryOver.run(old: ["look": "mail", "agentLast": "codex"], into: store, newDomain: domain), ["agentLast"])
        XCTAssertEqual(store.string(forKey: "look"), "terminal")
    }

    func testAMacWithoutTheOldApp() {
        XCTAssertEqual(SettingsCarryOver.run(old: nil, into: store, newDomain: domain), [])
        // An old app installed afterwards is not picked up.
        XCTAssertEqual(SettingsCarryOver.run(old: ["look": "mail"], into: store, newDomain: domain), [])
    }
}

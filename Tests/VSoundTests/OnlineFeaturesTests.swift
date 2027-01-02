import Foundation
import MusicCore
@testable import VSound
import XCTest

final class OnlineFeaturesTests: XCTestCase {
    @MainActor
    func testFailedStreamTriesNextScriptAndSkipsUnusedBackups() async throws {
        let scripts = ["bad", "working", "unused"].map { OnlineSourceScript(urlString: "https://example.test/\($0).js") }
        var attempted: [String] = []

        let chosen = try await AppModel.firstPlayableSource(in: scripts) { script in
            attempted.append(script.id)
            if script == scripts[0] { throw RemotePlaybackError.failed("Fixture stream failed to open") }
        }

        XCTAssertEqual(chosen, scripts[1])
        XCTAssertEqual(attempted, Array(scripts.prefix(2)).map(\.id))
    }

    @MainActor
    func testCancelledStreamDoesNotTryAnotherScript() async throws {
        let scripts = ["first", "second"].map { OnlineSourceScript(urlString: "https://example.test/\($0).js") }
        var attempted: [String] = []

        do {
            _ = try await AppModel.firstPlayableSource(in: scripts) { script in
                attempted.append(script.id)
                throw CancellationError()
            }
            XCTFail("Expected cancellation")
        } catch is CancellationError {}

        XCTAssertEqual(attempted, [scripts[0].id])
    }

    @MainActor
    func testEmptySavedSourcesStayEmpty() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(AppModel.loadOnlineSources(from: defaults), OnlineSourceScript.defaults)
        defaults.set(try JSONEncoder().encode([OnlineSourceScript]()), forKey: "vsound.online.sources")
        XCTAssertTrue(AppModel.loadOnlineSources(from: defaults).isEmpty)
    }
}

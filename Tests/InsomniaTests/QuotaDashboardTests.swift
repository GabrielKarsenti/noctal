import XCTest
import WebKit
@testable import Insomnia

@MainActor final class QuotaDashboardTests: XCTestCase {
    func testOfflineDashboard() async throws {
        guard ProcessInfo.processInfo.environment["NOCTAL_OFFLINE"] == "1",
              ProcessInfo.processInfo.environment["AI_USAGE_DATA_DIR"] != nil else { throw XCTSkip("Requires an isolated analytics copy") }
        let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dashboard = UsageDashboard()
        dashboard.loadTestAssets(root.appending(path:"Analytics"))
        defer { dashboard.shutdown() }
        for _ in 0..<300 {
            if dashboard.usageSummary != nil { break }
            try await Task.sleep(for:.milliseconds(200))
        }
        XCTAssertNotNil(dashboard.usageSummary?.claude)
        let view = try XCTUnwrap(dashboard.web)
        for _ in 0..<100 {
            if (try? await view.evaluateJavaScript("document.querySelectorAll('nav button').length") as? Int) == 6 { break }
            try await Task.sleep(for:.milliseconds(200))
        }
        for provider in ["chatgpt","claude"] {
            for tab in ["overview","web","chats","tools","models","coverage"] {
                let ok = try await view.evaluateJavaScript("""
                (()=>{document.querySelector('[data-provider="\(provider)"]').click();
                document.querySelector('[data-view="\(tab)"]').click();
                return document.querySelector('nav [aria-current=page]').dataset.view==='\(tab)' &&
                document.querySelector('main').innerText.length > 40;})()
                """)
                XCTAssertEqual(ok as? Bool, true)
            }
        }
    }
}

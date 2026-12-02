import XCTest
@testable import ContainerDeck

final class UpdateAllTests: XCTestCase {
    func testSummaryNamesWhatWorkedAndWhatDidNot() {
        XCTAssertEqual(ComponentsCenter.updateAllSummary(updated: ["Ollama"], failed: []), "Updated Ollama.")
        XCTAssertEqual(ComponentsCenter.updateAllSummary(updated: ["a", "b", "c"], failed: []), "Updated 3 tools.")
        XCTAssertEqual(ComponentsCenter.updateAllSummary(updated: ["a", "b"], failed: ["Ollama"]), "Updated 2 tools. Could not update Ollama.")
        XCTAssertEqual(ComponentsCenter.updateAllSummary(updated: [], failed: ["uv", "helm"]), "Could not update uv, helm.")
        XCTAssertEqual(ComponentsCenter.updateAllSummary(updated: [], failed: []), "Nothing was updated.")
    }
}

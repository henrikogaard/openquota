import Foundation
import XCTest
@testable import OpenQuotaCore

final class AccountOrderTests: XCTestCase {
    func test_emptyOrderKeepsExistingOrder() {
        XCTAssertEqual(AccountOrder.apply([], to: ["b", "a", "c"], keys: { [$0] }), ["b", "a", "c"])
    }

    func test_orderedItemsLeadAndUnknownItemsKeepTheirRelativeOrder() {
        let items = ["antigravity", "claude-1", "claude-2", "codex", "grok"]
        let ordered = AccountOrder.apply(["codex", "claude-2"], to: items, keys: { [$0] })
        XCTAssertEqual(ordered, ["codex", "claude-2", "antigravity", "claude-1", "grok"])
    }

    func test_firstKnownKeyWinsSoAccountsFallBackToTheirProvider() {
        struct Row { var account: String; var provider: String }
        let rows = [Row(account: "grok@1", provider: "grok"),
                    Row(account: "claude@a", provider: "claude"),
                    Row(account: "claude@tagged", provider: "claude")]
        let order = ["claude@a", AccountOrder.providerKey("grok")]
        let ordered = AccountOrder.apply(order, to: rows) { [$0.account, AccountOrder.providerKey($0.provider)] }
        XCTAssertEqual(ordered.map(\.account), ["claude@a", "grok@1", "claude@tagged"])
    }

    func test_duplicateKeysUseTheirFirstPosition() {
        XCTAssertEqual(AccountOrder.apply(["b", "a", "b"], to: ["a", "b"], keys: { [$0] }), ["b", "a"])
    }

    func test_movingMatchesListDragSemantics() {
        let keys = ["a", "b", "c", "d"]
        // Drag "a" below "c": SwiftUI reports destination 3 (before "d").
        XCTAssertEqual(AccountOrder.moving(keys, fromOffsets: [0], toOffset: 3), ["b", "c", "a", "d"])
        // Drag "d" to the top.
        XCTAssertEqual(AccountOrder.moving(keys, fromOffsets: [3], toOffset: 0), ["d", "a", "b", "c"])
        // Drag to the very end.
        XCTAssertEqual(AccountOrder.moving(keys, fromOffsets: [1], toOffset: 4), ["a", "c", "d", "b"])
        // Several rows keep their relative order.
        XCTAssertEqual(AccountOrder.moving(keys, fromOffsets: [0, 2], toOffset: 4), ["b", "d", "a", "c"])
        // Dropping in place changes nothing; out-of-range input is ignored.
        XCTAssertEqual(AccountOrder.moving(keys, fromOffsets: [1], toOffset: 1), keys)
        XCTAssertEqual(AccountOrder.moving(keys, fromOffsets: [9], toOffset: 0), keys)
    }

    func test_mergedKeepsMissingSavedKeysAfterShownOnes() {
        let merged = AccountOrder.merged(shown: ["c", "a", "c"], previous: ["a", "gone", "c", "later"])
        XCTAssertEqual(merged, ["c", "a", "gone", "later"])
    }
}

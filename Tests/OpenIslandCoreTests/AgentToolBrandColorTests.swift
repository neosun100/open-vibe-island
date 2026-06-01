import Foundation
import Testing
@testable import OpenIslandCore

/// Pins the `AgentTool.brandColorHex` contract: every case returns a
/// well-formed `#RRGGBB` value (leading `#`, exactly six lowercase hex
/// digits). Callers building `Color(hex:)` rely on this and treat any parse
/// failure as a programmer error rather than a runtime fallback.
struct AgentToolBrandColorTests {
    @Test
    func everyAgentToolBrandColorIsValidHex() {
        for tool in AgentTool.allCases {
            #expect(
                AgentTool.isValidBrandColorHex(tool.brandColorHex),
                "\(tool) brandColorHex \(tool.brandColorHex) violates the #RRGGBB contract"
            )
        }
    }

    @Test
    func everyAgentToolBrandColorIsLowercaseSixDigits() {
        for tool in AgentTool.allCases {
            let hex = tool.brandColorHex
            #expect(hex.hasPrefix("#"))
            #expect(hex.count == 7)
            #expect(hex.dropFirst() == hex.dropFirst().lowercased())
        }
    }

    @Test
    func isValidBrandColorHexRejectsMalformedStrings() {
        let malformed = [
            "",                 // empty
            "d97742",           // missing leading '#'
            "#d9774",           // too short (5 digits)
            "#d977422",         // too long (7 digits)
            "#gggggg",          // non-hex digits
            "#d977 2",          // space in the digits
            "##d9774",          // double hash, wrong length
            "blue",             // not hex at all
        ]

        for value in malformed {
            #expect(
                !AgentTool.isValidBrandColorHex(value),
                "\(value) should be rejected by isValidBrandColorHex"
            )
        }
    }
}

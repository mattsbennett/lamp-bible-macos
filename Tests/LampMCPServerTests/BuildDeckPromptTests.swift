import Foundation
@testable import LampMCPServer
import Testing

/// The deck prompt an MCP agent is served teaches what the workspace skill
/// does: an agent that reads it designs a slide with the same fields.
struct BuildDeckPromptTests {
    @Test func theServedPromptTeachesAFramesColoursAndASlidesOwnTheme() {
        let text = LampMCPPromptCatalog.buildDeckInstructions
        #expect(!text.contains("Do not choose text colours"))
        for taught in ["`ink`", "`backing`", "`rule`", "its own `theme`", "`type`", "`plain: true`"] {
            #expect(text.contains(taught), "\(taught)")
        }
    }
}

import Foundation
@testable import LampMCPServer
import Testing

/// The deck prompt an MCP agent is served teaches what the workspace skill
/// does: an agent that reads it designs a slide with the same fields.
struct BuildDeckPromptTests {
    @Test func theServedPromptTeachesAFramesColoursAndASlidesOwnTheme() {
        let text = LampMCPPromptCatalog.buildDeckInstructions
        #expect(!text.contains("Do not choose text colours"))
        // The darkening it forbade is what made the best deck read without
        // a cover (the slide design layer plan's first loosening).
        #expect(!text.contains("Do not add a darkening layer"))
        for taught in [
            "`ink`", "`backing`", "`rule`", "its own `theme`", "`type`", "`plain: true`",
            "`survey_backdrop`", "`muted`", "`wash`", "## Design review",
        ] {
            #expect(text.contains(taught), "\(taught)")
        }
    }
}

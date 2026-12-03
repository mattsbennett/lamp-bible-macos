import Foundation
import LampCore
import Synchronization

/// What the app still needs in the library's `Presentations/Assets` that no
/// saved deck names: the one thing this Mac's asset prune trusts beyond the
/// decks themselves (core record 0137). Studio's undo history and the deck on
/// screen hold theirs (`LampDeckEditHistory`), a still being drawn holds its
/// name from before it is written until the deck on screen takes it, and a
/// picture being added holds its own until the edit naming it is on screen.
///
/// A hold is recorded before its file exists, and the prune lists the folder
/// before it reads the holds (`pruneUnreferencedAssets(keeping:)`), so a
/// file a hold covers is never removed, with no clock or counter. A hold is
/// a token its owner lets go: released, or gone with its owner. One leaked
/// only keeps a file until the app is next opened.
public enum LampPresentationAssetHolds {
    /// One owner's hold: names, or decks whose names are read when a prune
    /// asks, so a history of many decks costs nothing until then.
    public final class Hold: Sendable {
        private let id = UUID()

        fileprivate init() {}

        deinit { release() }

        /// Holds `names` in place of whatever this held.
        public func hold(names: Set<String>) {
            let id = self.id
            LampPresentationAssetHolds.holds.withLock { $0[id] = .names(names) }
        }

        /// Holds every name `decks` give (`referencedAssetNames`) in place of
        /// whatever this held.
        public func hold(decks: [LampPresentationDeck]) {
            let id = self.id
            LampPresentationAssetHolds.holds.withLock { $0[id] = .decks(decks) }
        }

        /// Lets go of everything this held.
        public func release() {
            let id = self.id
            LampPresentationAssetHolds.holds.withLock { $0[id] = nil }
        }
    }

    private enum Held: Sendable {
        case names(Set<String>)
        case decks([LampPresentationDeck])
    }

    private static let holds = Mutex<[UUID: Held]>([:])

    /// A new hold, holding `names`.
    public static func hold(names: Set<String> = []) -> Hold {
        let made = Hold()
        if !names.isEmpty { made.hold(names: names) }
        return made
    }

    /// Every name held now, by any owner.
    public static func held() -> Set<String> {
        let all = holds.withLock { Array($0.values) }
        return all.reduce(into: []) { names, held in
            switch held {
            case .names(let held): names.formUnion(held)
            case .decks(let decks): for deck in decks { names.formUnion(deck.referencedAssetNames) }
            }
        }
    }
}

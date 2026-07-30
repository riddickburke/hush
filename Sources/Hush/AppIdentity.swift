import Foundation

/// The only file that differs between hush and its sibling scrub. Everything in
/// Core/ is byte-identical across both repos, kept that way by tools/sync-core.sh.
enum AppIdentity {
    static let name = "Hush"
    static let supportFolder = "Hush"
}

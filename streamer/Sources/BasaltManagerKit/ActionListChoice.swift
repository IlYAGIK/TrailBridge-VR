import Foundation

/// The action picked in a short list of actions that the app shows in a
/// popover, such as a game card's "…" or the session log's "Save".
///
/// These lists used to be pull-down menus. On macOS 27 such a menu could
/// leave the window without mouse and keyboard events once it had closed:
/// the picked action never ran, and the app showed the spinning cursor
/// until another app came to the front. A popover holds ordinary buttons
/// and starts no menu tracking.
///
/// A row closes the list first, and its action runs once the list has
/// closed, so a sheet or a save panel that the action opens never meets a
/// list that is still on screen. A list closed without a pick runs
/// nothing, and a pick runs only once.
public struct ActionListChoice<Action> {
    private var picked: Action?

    public init() {}

    /// A picked action waits for the list to close.
    public var isPending: Bool { picked != nil }

    /// A row was picked and the list is closing. A second pick before it
    /// has closed replaces the first: one action runs.
    public mutating func pick(_ action: Action) {
        picked = action
    }

    /// The list has closed: the action to run now, handed out only once.
    public mutating func takeOnClose() -> Action? {
        defer { picked = nil }
        return picked
    }
}

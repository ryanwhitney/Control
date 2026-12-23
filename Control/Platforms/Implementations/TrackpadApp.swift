import Foundation

/// Moves the Mac's pointer, clicks and scrolls, from a touch surface on the
/// phone. Events are posted from JavaScript on the pointer channel (see
/// `PointerScript`), never through this platform's AppleScript actions.
///
/// It has no app of its own, so its readout is blank. The status check is
/// still Keyboard's, for its assistive-access guard: posting events needs the
/// same Accessibility grant, and a refused `CGEventPost` fails silently, so
/// that guard is the only place a missing grant can surface.
struct TrackpadApp: AppPlatform {
    let id = "trackpad"
    let name = "Trackpad"
    let listDescription: String? = "Moves the pointer on your Mac."
    let defaultEnabled = true
    let controlStyle: ControlStyle = .trackpad

    var supportedActions: [ActionConfig] { [] }
    var menuActions: [ActionConfig] { [] }
    var fetchStateIsSelfGuarding: Bool { true }
    var targetsFrontmostApp: Bool { true }

    var assistiveAccessNeed: AssistiveAccessNeed { .allApps(device: "trackpad", sends: "trackpad gestures") }

    private let readout = KeyboardApp()

    func fetchState() -> String { readout.fetchState() }

    /// Guarded every time, whatever has passed before. Keyboard can drop the
    /// guard because a refused key press puts it back; nothing reports a
    /// refused pointer event, so a grant removed or narrowed later would
    /// never show here.
    func combinedStatusScript(assumingAssistiveAccess: Bool) -> String {
        readout.combinedStatusScript(assumingAssistiveAccess: false)
    }

    func executeAction(_ action: AppAction) -> String { "" }

    func actionWithStatus(_ action: AppAction) -> String { fetchState() }

    /// Blank: the frontmost app's name, which the check also returns, isn't
    /// the trackpad's to show.
    func parseState(_ output: String) -> AppState { AppState(title: "", subtitle: "") }
}

import Foundation

/// Invoked once per retry iteration in the Warp precision jump cycling
/// loop. The protocol name is historical — earlier implementations posted
/// a synthetic Cmd+Shift+] keystroke, which is Warp's bound shortcut for
/// "Switch to Next Tab". The current production implementation takes a
/// more reliable path (see DefaultKeystrokeInjector below) but the
/// protocol contract is the same: "advance Warp by one tab".
public protocol KeystrokeInjector {
    func sendCmdShiftRightBracket()
}

/// Production implementation that advances Warp to its next tab by
/// clicking the `Tab ▸ Switch to Next Tab` menu item via the macOS
/// Accessibility API, not by synthesizing a Cmd+Shift+] key event.
///
/// Why not synthesize the keystroke? Two earlier attempts failed, both
/// because synthetic key events and physical key events are not
/// interchangeable on macOS:
///
/// 1. `CGEventPost(.cghidEventTap, ...)` silently produced NSBeep
///    without cycling tabs. Accessibility/HID filtering drops untrusted
///    synthetic events before they reach any app's keyEquivalent lookup.
/// 2. `tell application "System Events" to keystroke "]" using
///    {command down, shift down}` cycled exactly one tab on the very
///    first invocation after each fresh Accessibility grant, then
///    beeped on every subsequent call. The Apple Event boundary plus
///    the asynchronous WindowServer "frontmost app ↔ key window"
///    handoff creates a state where System Events' synthetic event
///    reaches Warp's process queue but does not walk the normal
///    NSWindow → responder chain → menu key-equivalent path, so the
///    `Next Tab` action never fires.
///
/// Clicking the menu item via AX side-steps all of that. The action
/// bound to the menu item runs directly, regardless of which Warp
/// window is key, which view is first responder, whether a TUI app
/// (claude) is running inside the focused pane, or whether modifier-key
/// state from a previous synthetic event is still "stuck". It is the
/// same dispatch path that fires when a user physically clicks the menu
/// with their mouse.
///
/// Menu path validated empirically against Warp Stable (April 2026):
///   menu bar → menu bar item "Tab" → menu "Tab" → menu item "Switch to Next Tab"
///
/// Locale / version robustness (FIX 1): the menu item's English title
/// ("Switch to Next Tab") is *not* hardcoded as the sole lookup key.
/// Warp localizes its menu titles, may rename the item, and Warp Preview
/// can ship a different layout, so matching only the English string
/// silently breaks tab cycling on a non-English system. Instead the
/// AppleScript resolves the item by *position within the "Tab" menu*
/// first (`menu item N`, language-independent), and only falls back to a
/// chain of known localized/English titles if positional click fails.
/// If the whole AX path fails, we synthesize Warp's bound next-tab
/// shortcut (Cmd+]) as a last resort, and log exactly once on total
/// failure instead of NSLog-spamming every cycle.
///
/// The "Tab" menu bar item itself is still referenced by title because
/// menu *bar* item ordering is far less stable than item ordering inside
/// a single menu, and Warp keeps a "Tab" menu across locales in practice;
/// if that title ever changes the title-chain fallback below picks it up
/// via the second branch, and the Cmd+] keystroke covers the remainder.
///
/// Permission: The Accessibility permission the user grants to the
/// Open Island host app authorizes `click menu item` on other
/// processes. Automation permission for `System Events` is also
/// required on the first call; macOS presents its standard consent
/// prompt.
public struct DefaultKeystrokeInjector: KeystrokeInjector {
    public init() {}

    /// Ensures the "all strategies failed" diagnostic is logged at most
    /// once per process, so a persistent failure (e.g. revoked AX grant)
    /// does not flood the system log on every retry-loop iteration.
    private static let loggedTotalFailure = OneShotFlag()

    /// 1-based positional index of "Switch to Next Tab" within Warp's
    /// "Tab" menu, validated empirically against Warp Stable (April 2026).
    /// Position is locale-independent (titles are not), so we click by
    /// index first. If Warp reorders the menu this index goes stale and
    /// the title-chain + Cmd+] fallbacks below take over.
    private static let nextTabMenuItemIndex = 4

    /// Localized + English titles for the next-tab menu item, tried in
    /// order if the positional click misses. Extend as new locales are
    /// confirmed; the Cmd+] keystroke is the locale-independent backstop.
    private static let nextTabTitleCandidates = [
        "Switch to Next Tab", // en
        "切换到下一个标签页", // zh-Hans
        "切換到下一個分頁", // zh-Hant
        "次のタブに切り替える", // ja
        "Passer à l’onglet suivant", // fr
        "Zum nächsten Tab wechseln", // de
        "Cambiar a la pestaña siguiente", // es
    ]

    public func sendCmdShiftRightBracket() {
        if runMenuClickScript() {
            return
        }
        // AX menu path failed (renamed item, locale drift, Preview layout,
        // revoked Automation grant, …). Fall back to Warp's bound next-tab
        // keyboard shortcut Cmd+] before giving up.
        if runKeyboardShortcutFallback() {
            return
        }
        Self.loggedTotalFailure.runOnce {
            NSLog("[OpenIsland] Warp tab advance: all strategies failed (positional click, title chain, Cmd+] keystroke). Precision focus will degrade to plain activation.")
        }
    }

    /// Attempts the Accessibility menu-click path: positional index first,
    /// then a title fallback chain. Returns true if either succeeded
    /// without an AppleScript error. Logging is suppressed here because
    /// failure is expected when a strategy is stale; the caller decides
    /// whether to escalate.
    private func runMenuClickScript() -> Bool {
        // Build a single AppleScript that tries the positional click and,
        // on failure, walks the localized/English title candidates. Each
        // attempt is wrapped in `try ... end try` so one miss doesn't abort
        // the rest. The script returns "ok" only when a click landed.
        var titleAttempts = ""
        for title in Self.nextTabTitleCandidates {
            let escaped = title
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            titleAttempts += """

                    try
                        if didClick is false then
                            click menu item "\(escaped)" of tabMenu
                            set didClick to true
                        end if
                    end try
            """
        }

        let source = """
        tell application id "dev.warp.Warp-Stable" to activate
        delay 0.08
        tell application "System Events"
            tell process "Warp"
                set didClick to false
                try
                    set tabMenu to menu "Tab" of menu bar item "Tab" of menu bar 1
                    try
                        click menu item \(Self.nextTabMenuItemIndex) of tabMenu
                        set didClick to true
                    end try
        \(titleAttempts)
                end try
                if didClick then
                    return "ok"
                else
                    return ""
                end if
            end tell
        end tell
        """
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else {
            return false
        }
        let result = script.executeAndReturnError(&error)
        if error != nil {
            return false
        }
        return result.stringValue == "ok"
    }

    /// Last-resort fallback: synthesize Warp's bound next-tab shortcut
    /// Cmd+] via System Events `key code`. `]` is key code 30 on the ANSI
    /// layout. This is less reliable than the AX click (synthetic key
    /// events can be dropped — see the type-level doc comment) which is
    /// why it runs only after the menu path fails. Returns true when the
    /// script executed without an AppleScript-level error.
    private func runKeyboardShortcutFallback() -> Bool {
        let source = """
        tell application id "dev.warp.Warp-Stable" to activate
        delay 0.08
        tell application "System Events"
            key code 30 using command down
        end tell
        """
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else {
            return false
        }
        script.executeAndReturnError(&error)
        return error == nil
    }
}

/// Minimal thread-safe one-shot latch. Used to ensure a given diagnostic
/// fires at most once for the lifetime of the process.
private final class OneShotFlag: @unchecked Sendable {
    private var fired = false
    private let lock = NSLock()

    func runOnce(_ body: () -> Void) {
        lock.lock()
        let shouldRun = !fired
        fired = true
        lock.unlock()
        if shouldRun {
            body()
        }
    }
}

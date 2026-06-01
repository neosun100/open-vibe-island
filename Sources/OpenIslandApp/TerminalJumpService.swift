import AppKit
import Foundation
import OpenIslandCore

struct TerminalJumpService {
    typealias ApplicationResolver = @Sendable (String) -> URL?
    typealias AppRunningChecker = @Sendable (String) -> Bool
    typealias OpenAction = @Sendable ([String]) throws -> Void
    typealias AppleScriptRunner = @Sendable (String) throws -> String
    typealias ProcessRunner = @Sendable (String, [String]) -> Bool
    typealias WarpFocusedPaneReader = @Sendable () -> String?
    typealias WarpTabCountReader = @Sendable () -> Int
    /// Returns true when Warp is the system's frontmost app and ready to
    /// receive the next tab-advance command. Production asks
    /// `NSWorkspace.shared.frontmostApplication`; tests inject `{ true }`
    /// to skip the polling loop entirely.
    typealias WarpFrontmostChecker = @Sendable () -> Bool

    private struct TerminalAppDescriptor {
        let displayName: String
        let bundleIdentifier: String
        let aliases: [String]
        let alternateBundleIdentifiers: [String]
        let preferredBundleIdentifiersByAlias: [String: String]

        init(
            displayName: String,
            bundleIdentifier: String,
            aliases: [String],
            alternateBundleIdentifiers: [String] = [],
            preferredBundleIdentifiersByAlias: [String: String] = [:]
        ) {
            self.displayName = displayName
            self.bundleIdentifier = bundleIdentifier
            self.aliases = aliases
            self.alternateBundleIdentifiers = alternateBundleIdentifiers
            self.preferredBundleIdentifiersByAlias = preferredBundleIdentifiersByAlias
        }

        var allBundleIdentifiers: [String] {
            [bundleIdentifier] + alternateBundleIdentifiers
        }
    }

    private static let knownApps: [TerminalAppDescriptor] = [
        TerminalAppDescriptor(
            displayName: "iTerm",
            bundleIdentifier: "com.googlecode.iterm2",
            aliases: ["iterm", "iterm2", "iterm.app"]
        ),
        TerminalAppDescriptor(
            displayName: "cmux",
            bundleIdentifier: "com.cmuxterm.app",
            aliases: ["cmux"]
        ),
        TerminalAppDescriptor(
            displayName: "Ghostty",
            bundleIdentifier: "com.mitchellh.ghostty",
            aliases: ["ghostty"]
        ),
        TerminalAppDescriptor(
            displayName: "Terminal",
            bundleIdentifier: "com.apple.Terminal",
            aliases: ["terminal", "apple_terminal"]
        ),
        TerminalAppDescriptor(
            displayName: "Warp",
            bundleIdentifier: "dev.warp.Warp-Stable",
            aliases: ["warp", "warpterminal", "warp preview", "warp-preview"],
            // Warp Preview ships under a distinct bundle id but the same
            // AppKit process name ("Warp") and identical menu/AX layout, so
            // precision targeting works against either once we stop pinning
            // the Stable bundle id. See `warpBundleIdentifiers`.
            alternateBundleIdentifiers: ["dev.warp.Warp-Preview"]
        ),
        TerminalAppDescriptor(
            displayName: "WezTerm",
            bundleIdentifier: "com.github.wez.wezterm",
            aliases: ["wezterm"]
        ),
        TerminalAppDescriptor(
            displayName: "Codex.app",
            bundleIdentifier: "com.openai.codex",
            aliases: ["codex.app"]
        ),
        TerminalAppDescriptor(
            displayName: "Kaku",
            bundleIdentifier: "fun.tw93.kaku",
            aliases: ["kaku"]
        ),
        TerminalAppDescriptor(
            displayName: "Cursor",
            bundleIdentifier: "com.todesktop.230313mzl4w4u92",
            aliases: ["cursor"]
        ),
        TerminalAppDescriptor(
            displayName: "VS Code",
            bundleIdentifier: "com.microsoft.VSCode",
            aliases: ["vscode", "code", "visual studio code"]
        ),
        TerminalAppDescriptor(
            displayName: "VS Code Insiders",
            bundleIdentifier: "com.microsoft.VSCodeInsiders",
            aliases: ["vscode-insiders", "code-insiders"]
        ),
        TerminalAppDescriptor(
            displayName: "Windsurf",
            bundleIdentifier: "com.exafunction.windsurf",
            aliases: ["windsurf"]
        ),
        TerminalAppDescriptor(
            displayName: "Trae",
            bundleIdentifier: "com.trae.app",
            aliases: ["trae", "trae cn", "trae-cn", "traecn"],
            alternateBundleIdentifiers: ["cn.trae.app"],
            preferredBundleIdentifiersByAlias: [
                "trae": "com.trae.app",
                "trae cn": "cn.trae.app",
                "trae-cn": "cn.trae.app",
                "traecn": "cn.trae.app",
            ]
        ),
        TerminalAppDescriptor(
            displayName: "IntelliJ IDEA",
            bundleIdentifier: "com.jetbrains.intellij",
            aliases: ["intellij", "idea"]
        ),
        TerminalAppDescriptor(
            displayName: "WebStorm",
            bundleIdentifier: "com.jetbrains.WebStorm",
            aliases: ["webstorm"]
        ),
        TerminalAppDescriptor(
            displayName: "PyCharm",
            bundleIdentifier: "com.jetbrains.pycharm",
            aliases: ["pycharm"]
        ),
        TerminalAppDescriptor(
            displayName: "GoLand",
            bundleIdentifier: "com.jetbrains.goland",
            aliases: ["goland"]
        ),
        TerminalAppDescriptor(
            displayName: "CLion",
            bundleIdentifier: "com.jetbrains.CLion",
            aliases: ["clion"]
        ),
        TerminalAppDescriptor(
            displayName: "RubyMine",
            bundleIdentifier: "com.jetbrains.rubymine",
            aliases: ["rubymine"]
        ),
        TerminalAppDescriptor(
            displayName: "PhpStorm",
            bundleIdentifier: "com.jetbrains.PhpStorm",
            aliases: ["phpstorm"]
        ),
        TerminalAppDescriptor(
            displayName: "Rider",
            bundleIdentifier: "com.jetbrains.rider",
            aliases: ["rider"]
        ),
        TerminalAppDescriptor(
            displayName: "RustRover",
            bundleIdentifier: "com.jetbrains.rustrover",
            aliases: ["rustrover"]
        ),
    ]

    /// Bundle identifiers of JetBrains IDEs.
    private static let jetbrainsBundleIDs: Set<String> = Set(
        knownApps
            .filter { $0.bundleIdentifier.hasPrefix("com.jetbrains.") }
            .map(\.bundleIdentifier)
    )

    /// Bundle identifiers of VS Code family editors. Derived from
    /// `vscodeFamilyCLI` so the two maps cannot drift.
    private static let vscodeFamilyBundleIDs: Set<String> = Set(vscodeFamilyCLI.keys)

    /// Bundle identifiers of terminal emulators that commonly host Zellij,
    /// derived from `knownApps` so it stays in sync automatically.
    private static let zellijParentTerminals = knownApps.map(\.bundleIdentifier)

    private static let ghosttyFocusSettleDelay = 0.08
    private static let ghosttyWindowActivationDelay = 0.04
    private static let ghosttyFocusAttempts = 3

    /// Maximum time to wait for Warp to become the system frontmost app after
    /// an activation request. macOS app activation is async at the WindowServer
    /// level. Without waiting for `frontmostApplication` to actually be Warp,
    /// the first few Cmd+Shift+] keystrokes can land on whatever app was
    /// focused before activation, producing system beeps and never cycling
    /// Warp tabs. The poll loop exits as soon as Warp becomes frontmost (often
    /// 50-200ms on Apple Silicon); this constant is the cap. 1.5s tolerates
    /// machines under load where activation takes longer.
    private static let warpFrontmostMaxWait = 1.5
    /// Poll interval inside the frontmost-wait loop. Smaller = lower latency
    /// once Warp arrives but more SyscallChurn.
    private static let warpFrontmostPollInterval = 0.025
    /// How long to wait after each Cmd+Shift+] keystroke before re-reading
    /// `windows.active_tab_index` from Warp's SQLite. Warp persists the new
    /// active tab index a few tens of milliseconds after processing the
    /// keystroke; reading too soon can return stale state and cause the
    /// cycling loop to terminate at the wrong tab.
    private static let warpTabCycleSettleDelay = 0.1

    /// Warp bundle identifiers, Stable first then Preview. Precision
    /// targeting (activation + frontmost wait + AX tab cycling) works
    /// against whichever channel is installed/running because both share
    /// the same AppKit process name and menu layout. Centralized here so
    /// the activation, frontmost-check, and dispatch paths can no longer
    /// drift to a single hardcoded id.
    static let warpBundleIdentifiers = ["dev.warp.Warp-Stable", "dev.warp.Warp-Preview"]

    /// AppKit process name shared by both Warp channels. Used for
    /// `System Events` AX targeting (`tell process "Warp"`).
    static let warpProcessName = "Warp"

    private let applicationResolver: ApplicationResolver
    private let appRunningChecker: AppRunningChecker
    private let openAction: OpenAction
    private let appleScriptRunner: AppleScriptRunner
    private let processRunner: ProcessRunner
    private let warpFocusedPaneReader: WarpFocusedPaneReader
    private let warpTabCountReader: WarpTabCountReader
    private let warpKeystroker: KeystrokeInjector
    private let warpFrontmostChecker: WarpFrontmostChecker

    init(
        applicationResolver: @escaping ApplicationResolver = { bundleIdentifier in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
        },
        appRunningChecker: @escaping AppRunningChecker = { bundleIdentifier in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty == false
        },
        openAction: @escaping OpenAction = Self.defaultOpenAction(arguments:),
        appleScriptRunner: @escaping AppleScriptRunner = Self.defaultAppleScriptRunner(script:),
        processRunner: @escaping ProcessRunner = Self.defaultProcessRunner(executable:arguments:),
        warpFocusedPaneReader: @escaping WarpFocusedPaneReader = { WarpSQLiteReader().currentFocusedPaneUUID() },
        warpTabCountReader: @escaping WarpTabCountReader = { WarpSQLiteReader().tabCountInActiveWindow() },
        warpKeystroker: KeystrokeInjector = DefaultKeystrokeInjector(),
        warpFrontmostChecker: @escaping WarpFrontmostChecker = {
            // Use NSWorkspace.frontmostApplication (live workspace state)
            // rather than NSRunningApplication.isActive (a cached property
            // updated via KVO that can lag the real frontmost transition).
            // Accept either Warp channel (Stable / Preview).
            guard let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else {
                return false
            }
            return TerminalJumpService.warpBundleIdentifiers.contains(frontID)
        }
    ) {
        self.applicationResolver = applicationResolver
        self.appRunningChecker = appRunningChecker
        self.openAction = openAction
        self.appleScriptRunner = appleScriptRunner
        self.processRunner = processRunner
        self.warpFocusedPaneReader = warpFocusedPaneReader
        self.warpTabCountReader = warpTabCountReader
        self.warpKeystroker = warpKeystroker
        self.warpFrontmostChecker = warpFrontmostChecker
    }

    /// Back-compat entry point. Treats the target as local because the
    /// `JumpTarget` value (defined in `AgentSession.swift`, which this file
    /// must not edit) carries no remote flag. Callers that know the owning
    /// `AgentSession.isRemote` should prefer `jump(to:isRemote:)` so the
    /// remote SSH gate (FIX 1) can fire authoritatively.
    func jump(to target: JumpTarget) throws -> String {
        try jump(to: target, isRemote: isLikelyRemote(target))
    }

    /// Jump entry point that accepts the authoritative remote signal from the
    /// owning session.
    ///
    /// REMOTE GATE (SSH): a remote session's `workingDirectory`, `terminalTTY`
    /// and `terminalSessionID` describe the REMOTE host, not this Mac. Running
    /// the normal local cwd/TTY resolution against those values would either
    /// mis-focus an unrelated local pane (a path that coincidentally exists on
    /// both hosts) or Finder-open a bogus local directory and then claim a
    /// successful jump. So when `isRemote` is true we skip all local cwd/TTY
    /// resolution: we make a best-effort activation of the LOCAL terminal app
    /// that hosts the ssh client (when it is cleanly resolvable from
    /// `terminalApp`) and return a clear, non-deceptive status string instead
    /// of a false "Focused" success.
    ///
    /// LIMITATION: `JumpTarget` exposes no remote flag and the production call
    /// site (`AppModel.terminalJumpAction`) does not yet forward
    /// `AgentSession.isRemote`, so the back-compat `jump(to:)` overload falls
    /// back to a conservative field heuristic (`isLikelyRemote`). Wiring the
    /// session's real `isRemote` through to `jump(to:isRemote:)` is the
    /// authoritative fix and supersedes the heuristic.
    func jump(to target: JumpTarget, isRemote: Bool) throws -> String {
        if isRemote {
            return try jumpToRemoteHostingTerminal(target)
        }

        // tmux sessions: switch pane first, then use the terminal-specific
        // jump to focus the correct window/tab (not just activate the app).
        if let tmuxTarget = target.tmuxTarget, !tmuxTarget.isEmpty {
            let paneSelected = jumpToTmuxPane(target)

            let descriptor = resolveTerminalApp(preferredName: target.terminalApp)

            // Use the full terminal-specific jump (AppleScript for Ghostty/iTerm,
            // CLI for WezTerm, etc.) to focus the correct window/tab.
            if let descriptor {
                switch descriptor.bundleIdentifier {
                case "com.mitchellh.ghostty":
                    if try jumpToGhosttyTerminal(target) {
                        return "Focused the matching tmux pane in Ghostty."
                    }
                case "com.googlecode.iterm2":
                    if try jumpToITermSession(target) {
                        return "Focused the matching tmux pane in iTerm."
                    }
                case "com.apple.Terminal":
                    if try jumpToTerminalTab(target) {
                        return "Focused the matching tmux pane in Terminal."
                    }
                default:
                    break
                }

                // Fallback: at least activate the app
                try openAction(["-b", descriptor.bundleIdentifier])
                return paneSelected
                    ? "Focused the matching tmux pane and activated \(descriptor.displayName)."
                    : "Activated \(descriptor.displayName). tmux pane targeting failed."
            }

            if paneSelected {
                return "Focused the matching tmux pane."
            }
        }

        let normalizedPreferredName = normalizeTerminalAppName(target.terminalApp)
        let descriptor = resolveTerminalApp(preferredName: target.terminalApp)
        let hasWorkingDirectory = target.workingDirectory.map { FileManager.default.fileExists(atPath: $0) } ?? false
        let hasPreciseLocator = [target.terminalSessionID, target.terminalTTY].contains {
            guard let value = $0?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                return false
            }
            return !value.isEmpty
        }
        let preferredBundleIdentifier: String?
        if let descriptor {
            preferredBundleIdentifier = preferredBundleIdentifierForAlias(
                for: descriptor,
                normalizedPreferredName: normalizedPreferredName
            )
        } else {
            preferredBundleIdentifier = nil
        }

        let resolvedBundleIdentifier: String?
        if let descriptor {
            resolvedBundleIdentifier = resolveBundleIdentifier(
                for: descriptor,
                preferredBundleIdentifier: preferredBundleIdentifier
            )
        } else {
            resolvedBundleIdentifier = nil
        }
        let appIsRunning = resolvedBundleIdentifier.map(appRunningChecker) ?? false

        // Zellij is a terminal multiplexer, not a macOS .app. Handle it
        // before the descriptor-based dispatch since it won't have one.
        if target.terminalApp.lowercased() == "zellij" {
            if jumpToZellijPane(target) {
                return "Focused the matching Zellij pane."
            }
            // Fallback: activate whichever parent terminal is running.
            if let parentBundleID = Self.zellijParentTerminals.first(where: { appRunningChecker($0) }) {
                try openAction(["-b", parentBundleID])
                return "Activated parent terminal. Zellij pane targeting could not find the pane."
            }
            throw TerminalJumpError.unsupportedTerminal("Zellij (no parent terminal found)")
        }

        if let descriptor {
            switch resolvedBundleIdentifier ?? descriptor.bundleIdentifier {
            case "com.openai.codex":
                // If we have a thread ID, use the codex:// URL scheme to
                // open the specific conversation directly.  Otherwise just
                // activate the app.
                if let threadID = target.codexThreadID, !threadID.isEmpty {
                    try openAction(["codex://threads/\(threadID)"])
                    return "Focused the Codex.app conversation."
                }
                try openAction(["-b", "com.openai.codex"])
                return "Activated Codex.app."
            case "com.googlecode.iterm2":
                if try jumpToITermSession(target) {
                    return "Focused the matching iTerm session."
                }
            case "com.cmuxterm.app":
                if jumpToCmuxTerminal(target) {
                    return "Focused the matching cmux terminal."
                }
            case "com.mitchellh.ghostty":
                if try jumpToGhosttyTerminal(target) {
                    return "Focused the matching Ghostty terminal."
                }
            case "com.apple.Terminal":
                if try jumpToTerminalTab(target) {
                    return "Focused the matching Terminal tab."
                }
            case let id where Self.warpBundleIdentifiers.contains(id):
                return try jumpToWarpPane(target, bundleIdentifier: id)
            case "fun.tw93.kaku", "com.github.wez.wezterm":
                if let cliPath = weztermFamilyCLIPath(for: descriptor.bundleIdentifier),
                   jumpToWeztermFamilyTerminal(target, cliPath: cliPath, bundleIdentifier: descriptor.bundleIdentifier) {
                    return "Focused the matching \(descriptor.displayName) pane."
                }
            case let id where Self.vscodeFamilyBundleIDs.contains(id):
                if let workingDirectory = target.workingDirectory {
                    let opened = jumpToVSCodeFamilyWorkspace(workingDirectory, bundleIdentifier: id)
                    if opened {
                        // "Opened" not "Focused": the CLI gives no confirmed
                        // window-focus signal, so we only claim what we know.
                        return "Opened the matching \(descriptor.displayName) workspace."
                    }
                }
                if appIsRunning {
                    try openAction(["-b", id])
                    return "Activated \(descriptor.displayName)."
                }
            case let id where Self.jetbrainsBundleIDs.contains(id):
                if let workingDirectory = target.workingDirectory {
                    let opened = jumpToJetBrainsProject(workingDirectory, bundleIdentifier: id)
                    if opened {
                        // "Opened" not "Focused": LaunchServices routes the
                        // path to the IDE but returns no focus confirmation.
                        return "Opened the matching \(descriptor.displayName) project."
                    }
                }
                if appIsRunning {
                    try openAction(["-b", id])
                    return "Activated \(descriptor.displayName)."
                }
            default:
                break
            }
        }

        if let descriptor, hasPreciseLocator, appIsRunning {
            try openAction(["-b", resolvedBundleIdentifier ?? descriptor.bundleIdentifier])
            return "Activated \(descriptor.displayName). Exact pane targeting could not find the live terminal."
        }

        if let descriptor, hasWorkingDirectory, let workingDirectory = target.workingDirectory {
            try openAction(["-b", resolvedBundleIdentifier ?? descriptor.bundleIdentifier, workingDirectory])
            return "Opened \(target.workspaceName) in \(descriptor.displayName). Exact pane targeting is still best-effort."
        }

        if let descriptor {
            try openAction(["-b", resolvedBundleIdentifier ?? descriptor.bundleIdentifier])
            return "Activated \(descriptor.displayName). Exact pane targeting is still best-effort."
        }

        if hasWorkingDirectory, let workingDirectory = target.workingDirectory {
            try openAction([workingDirectory])
            return "Opened \(target.workspaceName) in Finder because no supported terminal app could be resolved."
        }

        throw TerminalJumpError.unsupportedTerminal(target.terminalApp)
    }

    // MARK: - Remote (SSH) gate

    /// Best-effort handling for a remote SSH session. NEVER resolves the
    /// remote cwd/TTY against the local machine and NEVER Finder-opens the
    /// path. If the local terminal app hosting the ssh client is cleanly
    /// resolvable we activate it (so the user lands in front of their SSH
    /// terminal) and say so; otherwise we return a clear non-success status
    /// that the UI must not present as a confirmed jump.
    private func jumpToRemoteHostingTerminal(_ target: JumpTarget) throws -> String {
        guard let descriptor = resolveTerminalApp(preferredName: target.terminalApp) else {
            return "Remote session — focus your SSH terminal. (Local terminal app not resolvable.)"
        }

        let normalizedPreferredName = normalizeTerminalAppName(target.terminalApp)
        let preferredBundleIdentifier = preferredBundleIdentifierForAlias(
            for: descriptor,
            normalizedPreferredName: normalizedPreferredName
        )
        let bundleIdentifier = resolveBundleIdentifier(
            for: descriptor,
            preferredBundleIdentifier: preferredBundleIdentifier
        )

        // Only activate if the app is actually present/running — never launch
        // a fresh window for a remote session, and never fall through to a
        // local path open.
        guard appRunningChecker(bundleIdentifier) || applicationResolver(bundleIdentifier) != nil else {
            return "Remote session — focus your SSH terminal. (\(descriptor.displayName) not running locally.)"
        }

        try openAction(["-b", bundleIdentifier])
        return "Remote session — activated \(descriptor.displayName); focus your SSH terminal pane."
    }

    /// Conservative heuristic used only by the back-compat `jump(to:)`
    /// overload, which has no authoritative `isRemote` signal. We deliberately
    /// keep this NARROW (no false positives that would break local jumps):
    /// the hook payload for an SSH session typically carries a remote-shaped
    /// session id (e.g. an `ssh`/`tmux@host` style locator) while the cwd does
    /// not exist on this machine. If a workingDirectory is present and resolves
    /// locally, we treat the target as local. The authoritative path is to call
    /// `jump(to:isRemote:)` with `AgentSession.isRemote`.
    private func isLikelyRemote(_ target: JumpTarget) -> Bool {
        let sessionID = target.terminalSessionID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        let looksRemoteSessionID = sessionID.hasPrefix("ssh:") || sessionID.contains("@")
        guard looksRemoteSessionID else { return false }

        // If the cwd resolves on THIS machine the locators are local; don't
        // misclassify as remote.
        if let cwd = target.workingDirectory, FileManager.default.fileExists(atPath: cwd) {
            return false
        }
        return true
    }

    private func jumpToITermSession(_ target: JumpTarget) throws -> Bool {
        let script = """
        tell application "iTerm"
            if not (it is running) then return ""
            activate
            repeat with aWindow in windows
                repeat with aTab in tabs of aWindow
                    repeat with aSession in sessions of aTab
                        set matched to false
                        if "\(escapeAppleScript(target.terminalSessionID))" is not "" and (id of aSession as text) is "\(escapeAppleScript(target.terminalSessionID))" then
                            set matched to true
                        end if
                        if not matched and "\(escapeAppleScript(target.terminalTTY))" is not "" and (tty of aSession as text) is "\(escapeAppleScript(target.terminalTTY))" then
                            set matched to true
                        end if
                        if matched then
                            select aWindow
                            tell aWindow to select aTab
                            select aSession
                            return "matched"
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        return ""
        """

        return try runAppleScript(script) == "matched"
    }

    // MARK: - VS Code family (VS Code, Insiders, Cursor, Windsurf, Trae, Qoder)

    /// Maps bundle identifiers to the CLI command used to open a workspace.
    /// Single source of truth — `vscodeFamilyBundleIDs` is derived from these
    /// keys, so adding a fork here automatically routes its activation case.
    private static let vscodeFamilyCLI: [String: String] = [
        "com.microsoft.VSCode": "code",
        "com.microsoft.VSCodeInsiders": "code-insiders",
        "com.todesktop.230313mzl4w4u92": "cursor",
        "com.exafunction.windsurf": "windsurf",
        "com.trae.app": "trae",
        "cn.trae.app": "trae",
        "com.qoder.qoder": "qoder",
    ]

    /// Maps VS Code family bundle identifiers to the on-disk relative path of
    /// the bundled CLI shim, so we can resolve it via LaunchServices (which
    /// works regardless of the GUI app's empty `$PATH`) before falling back to
    /// the user's shell `$PATH`.
    private static let vscodeFamilyCLIBundlePath: [String: String] = [
        "com.microsoft.VSCode": "Contents/Resources/app/bin/code",
        "com.microsoft.VSCodeInsiders": "Contents/Resources/app/bin/code-insiders",
        "com.todesktop.230313mzl4w4u92": "Contents/Resources/app/bin/cursor",
        "com.exafunction.windsurf": "Contents/Resources/app/bin/windsurf",
        "com.trae.app": "Contents/Resources/app/bin/trae",
        "cn.trae.app": "Contents/Resources/app/bin/trae",
        "com.qoder.qoder": "Contents/Resources/app/bin/qoder",
    ]

    private func jumpToVSCodeFamilyWorkspace(_ workspacePath: String, bundleIdentifier: String) -> Bool {
        guard let cli = Self.vscodeFamilyCLI[bundleIdentifier] else {
            return false
        }

        // Prefer the explicit `--folder-uri` form so the editor reuses the
        // window already bound to this exact folder rather than guessing from
        // a bare path; `--reuse-window` avoids spawning a second window when
        // the folder isn't open yet. This is a best-effort *open*, not a
        // confirmed focus (VS Code gives no machine-readable focus result).
        let folderURI = URL(fileURLWithPath: workspacePath).absoluteString
        let args = ["--reuse-window", "--folder-uri", folderURI]

        // Resolve the CLI shim via the .app bundle first (GUI-launched apps do
        // not inherit the shell `$PATH`, so a bare `code`/`cursor` name is
        // often unfound), then fall back to `$PATH` via the env-based runner.
        if let cliPath = resolveVSCodeFamilyCLIPath(bundleIdentifier: bundleIdentifier),
           processRunner(cliPath, args) {
            return true
        }
        return processRunner(cli, args)
    }

    /// Resolves the absolute path to a VS Code family CLI shim by locating the
    /// installed `.app` bundle through LaunchServices and appending the known
    /// relative CLI path. Mirrors `weztermFamilyCLIPath`'s bundle-first
    /// strategy. Returns nil when the bundle or shim cannot be found.
    private func resolveVSCodeFamilyCLIPath(bundleIdentifier: String) -> String? {
        guard let relativeCLIPath = Self.vscodeFamilyCLIBundlePath[bundleIdentifier],
              let appURL = applicationResolver(bundleIdentifier) else {
            return nil
        }
        let cliURL = appURL.appendingPathComponent(relativeCLIPath)
        return FileManager.default.isExecutableFile(atPath: cliURL.path) ? cliURL.path : nil
    }

    // MARK: - JetBrains IDE family

    /// Maps bundle identifiers to the CLI launcher script name (typically in
    /// `/usr/local/bin/` or `~/Library/Application Support/JetBrains/Toolbox/scripts/`).
    private static let jetbrainsCLI: [String: String] = [
        "com.jetbrains.intellij": "idea",
        "com.jetbrains.WebStorm": "webstorm",
        "com.jetbrains.pycharm": "pycharm",
        "com.jetbrains.goland": "goland",
        "com.jetbrains.CLion": "clion",
        "com.jetbrains.rubymine": "rubymine",
        "com.jetbrains.PhpStorm": "phpstorm",
        "com.jetbrains.rider": "rider",
        "com.jetbrains.rustrover": "rustrover",
    ]

    private func jumpToJetBrainsProject(_ projectPath: String, bundleIdentifier: String) -> Bool {
        // Prefer LaunchServices: `open -b <bundleID> <path>` routes the path to
        // the ALREADY-RUNNING IDE (which raises the existing project window if
        // the folder is open) and does NOT depend on the shell `$PATH` — so it
        // survives the GUI-launch empty-PATH problem that breaks Toolbox `idea`
        // shims. This is a best-effort *open*, not a confirmed window focus.
        if (try? openAction(["-b", bundleIdentifier, projectPath])) != nil {
            return true
        }

        // Fallback: Toolbox/standalone CLI launcher. Resolve the absolute path
        // first (bundle then `$PATH`); only as a last resort hand the bare CLI
        // name to the env-based runner.
        guard let cli = Self.jetbrainsCLI[bundleIdentifier] else {
            return false
        }
        if let cliPath = resolveJetBrainsCLIPath(bundleIdentifier: bundleIdentifier, cliName: cli),
           processRunner(cliPath, [projectPath]) {
            return true
        }
        return processRunner(cli, [projectPath])
    }

    /// Resolves a JetBrains CLI launcher absolute path. Checks the standard
    /// Toolbox scripts directory and the common Homebrew/standalone bin paths
    /// before giving up (callers then fall back to `$PATH`). Mirrors the
    /// bundle-first resolution used for WezTerm/tmux.
    private func resolveJetBrainsCLIPath(bundleIdentifier: String, cliName: String) -> String? {
        let candidates = [
            NSHomeDirectory() + "/Library/Application Support/JetBrains/Toolbox/scripts/\(cliName)",
            "/usr/local/bin/\(cliName)",
            "/opt/homebrew/bin/\(cliName)",
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    private func jumpToCmuxTerminal(_ target: JumpTarget) -> Bool {
        // Try the cmux Unix socket API to focus a specific surface.
        guard let surfaceID = target.terminalSessionID,
              !surfaceID.isEmpty else {
            // No surface ID — fall back to generic app activation.
            return false
        }

        guard let socketPath = Self.resolveCmuxSocketPath() else {
            return false
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        precondition(pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path))
        withUnsafeMutableBytes(of: &addr.sun_path) { sunPath in
            for (i, byte) in pathBytes.enumerated() {
                sunPath[i] = UInt8(bitPattern: byte)
            }
        }

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                Darwin.connect(fd, sockaddrPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else { return false }

        // Keep the timeout short so a wedged cmux server cannot hang the jump.
        // Applied to both send and recv. A failed read/write below makes us
        // fall through to `return false`, letting the caller fall back to
        // plain app activation.
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        // Build the JSON-RPC surface.focus request via JSONSerialization so a
        // surfaceID containing a quote/backslash/control char cannot corrupt
        // the payload (the previous string interpolation broke the JSON).
        let requestID = 1
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "method": "surface.focus",
            "params": ["surface_id": surfaceID],
            "id": requestID,
        ]
        guard var requestData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            return false
        }
        requestData.append(0x0A)  // newline frame delimiter

        let sent = requestData.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.send(fd, base, raw.count, 0)
        }
        guard sent == requestData.count else { return false }

        // Read and parse the JSON-RPC reply. The server replies with a single
        // newline-terminated JSON envelope; accumulate until we see a newline
        // or the recv times out / closes. We only treat an explicit success
        // (a `result` for our id, and no `error`) as a hit — a server-side
        // surface-not-found arrives as an `error` object and must NOT be
        // reported to the user as success.
        var replyBuffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        readLoop: while replyBuffer.count < 64 * 1024 {
            let received = Darwin.recv(fd, &chunk, chunk.count, 0)
            if received > 0 {
                replyBuffer.append(contentsOf: chunk[0..<received])
                if replyBuffer.contains(0x0A) {
                    break readLoop
                }
            } else {
                // 0 = peer closed, -1 = timeout/error. Stop reading.
                break readLoop
            }
        }

        guard cmuxReplyIndicatesSuccess(replyBuffer, requestID: requestID) else {
            return false
        }

        // Reply confirmed the focus succeeded — bring the cmux window forward.
        try? openAction(["-b", "com.cmuxterm.app"])

        return true
    }

    /// Parses a (possibly multi-line) JSON-RPC reply buffer and returns true
    /// only when it contains a successful response for `requestID`: a `result`
    /// field present, no `error` field. An `error` reply (e.g. surface not
    /// found) or an absent/unparseable reply returns false so the caller falls
    /// back to plain app activation.
    private func cmuxReplyIndicatesSuccess(_ buffer: Data, requestID: Int) -> Bool {
        guard !buffer.isEmpty else { return false }

        // The server frames replies with newlines; evaluate each complete line.
        let lines = buffer.split(separator: 0x0A, omittingEmptySubsequences: true)
        for line in lines {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else {
                continue
            }

            // An error object means the request failed (surface not found, etc.).
            if object["error"] != nil {
                return false
            }

            // Match the response to our request id when the server echoes it,
            // tolerating either an integer or a numeric/string encoding.
            if let id = object["id"] {
                let matches: Bool
                if let intID = id as? Int {
                    matches = intID == requestID
                } else if let numID = id as? NSNumber {
                    matches = numID.intValue == requestID
                } else if let strID = id as? String {
                    matches = strID == String(requestID)
                } else {
                    matches = false
                }
                if matches, object["result"] != nil {
                    return true
                }
            } else if object["result"] != nil {
                // Some servers omit the id echo; accept a bare result envelope.
                return true
            }
        }

        return false
    }

    private static func resolveCmuxSocketPath() -> String? {
        let fm = FileManager.default

        // 1. cmux writes the active socket path here on startup.
        if let redirected = try? String(contentsOfFile: "/tmp/cmux-last-socket-path", encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !redirected.isEmpty,
           fm.fileExists(atPath: redirected) {
            return redirected
        }

        // 2. Standard Application Support location.
        let appSupportPath = NSHomeDirectory() + "/Library/Application Support/cmux/cmux.sock"
        if fm.fileExists(atPath: appSupportPath) {
            return appSupportPath
        }

        // 3. Legacy fallback.
        let legacyPath = "/tmp/cmux.sock"
        if fm.fileExists(atPath: legacyPath) {
            return legacyPath
        }

        return nil
    }

    // MARK: - Tmux CLI-based jump

    private func jumpToTmuxPane(_ target: JumpTarget) -> Bool {
        guard let tmuxTarget = target.tmuxTarget, !tmuxTarget.isEmpty else {
            return false
        }

        guard let tmuxPath = resolveTmuxPath() else {
            return false
        }

        // tmuxTarget is "session:window.pane" (e.g. "oss-contributions:3.0")
        // When running from a macOS GUI app (outside tmux), there is no
        // "current client" — $TMUX is not set. We must explicitly find the
        // client TTY and pass it via -c to switch-client.

        func socketArgs() -> [String] {
            if let socketPath = target.tmuxSocketPath, !socketPath.isEmpty {
                return ["-S", socketPath]
            }
            return []
        }

        // Extract "session:window" and "session" from "session:window.pane"
        let sessionWindow: String
        if let dotIndex = tmuxTarget.lastIndex(of: ".") {
            sessionWindow = String(tmuxTarget[tmuxTarget.startIndex..<dotIndex])
        } else {
            sessionWindow = tmuxTarget
        }

        let sessionName: String
        if let colonIndex = tmuxTarget.firstIndex(of: ":") {
            sessionName = String(tmuxTarget[tmuxTarget.startIndex..<colonIndex])
        } else {
            sessionName = tmuxTarget
        }

        // Find the client TTY so we can explicitly target it with switch-client.
        let clientTTY = runTmuxCommand(tmuxPath: tmuxPath, socketArgs: socketArgs(),
                                       args: ["list-clients", "-F", "#{client_tty}"])?
            .components(separatedBy: "\n").first { !$0.isEmpty }

        // Step 1: switch-client — point the client at the target session.
        if let clientTTY = clientTTY {
            _ = runTmuxCommand(tmuxPath: tmuxPath, socketArgs: socketArgs(),
                               args: ["switch-client", "-c", clientTTY, "-t", sessionName])
        }

        // Step 2: select-window — switch to the correct window.
        _ = runTmuxCommand(tmuxPath: tmuxPath, socketArgs: socketArgs(),
                           args: ["select-window", "-t", sessionWindow])

        // Step 3: select-pane — focus the exact pane.
        let spResult = runTmuxCommand(tmuxPath: tmuxPath, socketArgs: socketArgs(),
                                      args: ["select-pane", "-t", tmuxTarget])

        return spResult != nil
    }

    /// Run a tmux command and return its stdout (nil on failure).
    /// Uses the same direct-exec pattern as ActiveAgentProcessDiscovery.commandOutput.
    private func runTmuxCommand(tmuxPath: String, socketArgs: [String], args: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tmuxPath)
        process.arguments = socketArgs + args

        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()

            guard process.terminationStatus == 0 else { return nil }

            return String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        } catch {
            return nil
        }
    }

    private func resolveTmuxPath() -> String? {
        let candidates = [
            "/opt/homebrew/bin/tmux",
            "/usr/local/bin/tmux",
            "/usr/bin/tmux",
        ]

        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return found
        }

        // Fallback to 'which'
        let whichTask = Process()
        whichTask.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        whichTask.arguments = ["tmux"]
        let pipe = Pipe()
        whichTask.standardOutput = pipe
        whichTask.standardError = FileHandle.nullDevice
        guard (try? whichTask.run()) != nil else { return nil }
        whichTask.waitUntilExit()
        guard whichTask.terminationStatus == 0 else { return nil }
        let path = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return path.isEmpty ? nil : path
    }

    // MARK: - Zellij CLI-based jump

    /// Parses the encoded `terminalSessionID` (format: `paneId:sessionName`)
    /// and uses `zellij action` to switch to the tab containing that pane.
    private func jumpToZellijPane(_ target: JumpTarget) -> Bool {
        guard let encoded = target.terminalSessionID, !encoded.isEmpty else {
            return false
        }

        let parts = encoded.split(separator: ":", maxSplits: 1)
        let paneIDString = String(parts[0])
        let sessionName = parts.count > 1 ? String(parts[1]) : nil

        guard let paneID = Int(paneIDString) else {
            return false
        }

        guard let zellijPath = resolveZellijPath() else {
            return false
        }

        // Query all panes to find which tab contains our target pane.
        guard let tabPosition = zellijTabPosition(
            zellijPath: zellijPath,
            sessionName: sessionName,
            paneID: paneID
        ) else {
            return false
        }

        // Switch to the tab (1-indexed).
        let goToTab = Process()
        goToTab.executableURL = URL(fileURLWithPath: zellijPath)
        if let sessionName, !sessionName.isEmpty {
            goToTab.arguments = ["--session", sessionName, "action", "go-to-tab", "\(tabPosition + 1)"]
        } else {
            goToTab.arguments = ["action", "go-to-tab", "\(tabPosition + 1)"]
        }
        goToTab.standardOutput = FileHandle.nullDevice
        goToTab.standardError = FileHandle.nullDevice
        guard (try? goToTab.run()) != nil else { return false }
        goToTab.waitUntilExit()

        // Activate the parent terminal app window.
        if let parentBundleID = Self.zellijParentTerminals.first(where: { appRunningChecker($0) }) {
            try? openAction(["-b", parentBundleID])
        }

        return goToTab.terminationStatus == 0
    }

    private func resolveZellijPath() -> String? {
        let candidates = [
            NSHomeDirectory() + "/.local/bin/zellij",
            "/usr/local/bin/zellij",
            "/opt/homebrew/bin/zellij",
        ]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return found
        }

        // Fallback: which.
        let whichTask = Process()
        whichTask.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        whichTask.arguments = ["zellij"]
        let pipe = Pipe()
        whichTask.standardOutput = pipe
        whichTask.standardError = FileHandle.nullDevice
        guard (try? whichTask.run()) != nil else { return nil }
        whichTask.waitUntilExit()
        guard whichTask.terminationStatus == 0 else { return nil }
        let path = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return path.isEmpty ? nil : path
    }

    private struct ZellijPaneInfo: Decodable {
        let id: Int
        let tabPosition: Int?

        enum CodingKeys: String, CodingKey {
            case id
            case tabPosition = "tab_position"
        }
    }

    /// Queries Zellij for pane info and returns the tab position of the given pane.
    private func zellijTabPosition(
        zellijPath: String,
        sessionName: String?,
        paneID: Int
    ) -> Int? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: zellijPath)
        var args: [String] = []
        if let sessionName, !sessionName.isEmpty {
            args += ["--session", sessionName]
        }
        args += ["action", "list-panes", "--json", "--tab"]
        task.arguments = args

        let outputPipe = Pipe()
        task.standardOutput = outputPipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return nil }
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }

        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        guard let panes = try? JSONDecoder().decode([ZellijPaneInfo].self, from: data) else {
            return nil
        }

        return panes.first(where: { $0.id == paneID })?.tabPosition
    }

    private func jumpToGhosttyTerminal(_ target: JumpTarget) throws -> Bool {
        try runAppleScript(ghosttyJumpScript(for: target)) == "matched"
    }

    func ghosttyJumpScript(for target: JumpTarget) -> String {
        let terminalSessionID = escapeAppleScript(target.terminalSessionID)
        let workingDirectory = escapeAppleScript(target.workingDirectory)
        let paneTitle = escapeAppleScript(target.paneTitle)

        return """
        tell application "Ghostty"
            if not (it is running) then return ""
            activate

            set targetWindow to missing value
            set targetTab to missing value
            set targetTerminal to missing value

            repeat with aWindow in windows
                repeat with aTab in tabs of aWindow
                    repeat with aTerminal in terminals of aTab
                        if "\(terminalSessionID)" is not "" and (id of aTerminal as text) is "\(terminalSessionID)" then
                            set targetWindow to aWindow
                            set targetTab to aTab
                            set targetTerminal to aTerminal
                            exit repeat
                        end if
                    end repeat

                    if targetTerminal is not missing value then
                        exit repeat
                    end if
                end repeat

                if targetTerminal is not missing value then
                    exit repeat
                end if
            end repeat

            if targetTerminal is missing value and "\(workingDirectory)" is not "" then
                repeat with aWindow in windows
                    repeat with aTab in tabs of aWindow
                        repeat with aTerminal in terminals of aTab
                            if (working directory of aTerminal as text) is "\(workingDirectory)" then
                                set targetWindow to aWindow
                                set targetTab to aTab
                                set targetTerminal to aTerminal
                                exit repeat
                            end if
                        end repeat

                        if targetTerminal is not missing value then
                            exit repeat
                        end if
                    end repeat

                    if targetTerminal is not missing value then
                        exit repeat
                    end if
                end repeat
            end if

            if targetTerminal is missing value and "\(paneTitle)" is not "" then
                repeat with aWindow in windows
                    repeat with aTab in tabs of aWindow
                        repeat with aTerminal in terminals of aTab
                            if (name of aTerminal as text) contains "\(paneTitle)" then
                                set targetWindow to aWindow
                                set targetTab to aTab
                                set targetTerminal to aTerminal
                                exit repeat
                            end if
                        end repeat

                        if targetTerminal is not missing value then
                            exit repeat
                        end if
                    end repeat

                    if targetTerminal is not missing value then
                        exit repeat
                    end if
                end repeat
            end if

            if targetTerminal is missing value then return ""

            if "\(terminalSessionID)" is "" then
                if targetWindow is not missing value then
                    activate window targetWindow
                    delay \(Self.ghosttyWindowActivationDelay)
                end if

                if targetTab is not missing value then
                    select tab targetTab
                    delay \(Self.ghosttyWindowActivationDelay)
                end if

                focus targetTerminal
                delay \(Self.ghosttyFocusSettleDelay)
                return "matched"
            end if

            repeat \(Self.ghosttyFocusAttempts) times
                if targetWindow is not missing value then
                    activate window targetWindow
                    delay \(Self.ghosttyWindowActivationDelay)
                end if

                if targetTab is not missing value then
                    select tab targetTab
                    delay \(Self.ghosttyWindowActivationDelay)
                end if

                focus targetTerminal
                -- Ghostty updates the focused split asynchronously after focus returns.
                delay \(Self.ghosttyFocusSettleDelay)

                try
                    if (id of focused terminal of selected tab of front window as text) is "\(terminalSessionID)" then
                        return "matched"
                    end if
                end try
            end repeat
        end tell
        return ""
        """
    }

    private func jumpToTerminalTab(_ target: JumpTarget) throws -> Bool {
        let script = """
        tell application "Terminal"
            if not (it is running) then return ""
            activate
            repeat with aWindow in windows
                repeat with aTab in tabs of aWindow
                    if "\(escapeAppleScript(target.terminalTTY))" is not "" and (tty of aTab as text) is "\(escapeAppleScript(target.terminalTTY))" then
                        set selected of aTab to true
                        set frontmost of aWindow to true
                        return "matched"
                    end if
                    if "\(escapeAppleScript(target.paneTitle))" is not "" and (custom title of aTab as text) contains "\(escapeAppleScript(target.paneTitle))" then
                        set selected of aTab to true
                        set frontmost of aWindow to true
                        return "matched"
                    end if
                end repeat
            end repeat
        end tell
        return ""
        """

        return try runAppleScript(script) == "matched"
    }

    // MARK: - WezTerm-family (Kaku / WezTerm) CLI-based jump

    private func weztermFamilyCLIPath(for bundleIdentifier: String) -> String? {
        let cliName: String
        let appName: String
        switch bundleIdentifier {
        case "fun.tw93.kaku":
            cliName = "kaku"
            appName = "Kaku"
        case "com.github.wez.wezterm":
            cliName = "wezterm"
            appName = "WezTerm"
        default: return nil
        }

        // Try well-known .app bundle paths first (most reliable).
        let bundleCandidates = [
            "/Applications/\(appName).app/Contents/MacOS/\(cliName)",
            NSHomeDirectory() + "/Applications/\(appName).app/Contents/MacOS/\(cliName)",
        ]
        if let found = bundleCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return found
        }

        // Fallback: try PATH via /usr/bin/which.
        let whichTask = Process()
        whichTask.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        whichTask.arguments = [cliName]
        let pipe = Pipe()
        whichTask.standardOutput = pipe
        whichTask.standardError = FileHandle.nullDevice
        if let _ = try? whichTask.run() {
            whichTask.waitUntilExit()
            if whichTask.terminationStatus == 0 {
                let path = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !path.isEmpty { return path }
            }
        }

        return nil
    }

    /// Strip `file://` scheme and percent-encoding from a WezTerm/Kaku cwd URL.
    private static func weztermFamilyNormalizeCWD(_ cwd: String) -> String {
        if cwd.hasPrefix("file://"), let url = URL(string: cwd) {
            return url.path
        }
        return cwd
    }

    private func jumpToWeztermFamilyTerminal(
        _ target: JumpTarget,
        cliPath: String,
        bundleIdentifier: String
    ) -> Bool {
        guard let panes = weztermFamilyListPanes(cliPath: cliPath) else {
            return false
        }

        // Match by pane_id (stored in terminalSessionID).
        if let sessionID = target.terminalSessionID,
           let paneID = Int(sessionID),
           panes.contains(where: { $0.paneID == paneID }) {
            if weztermFamilyActivatePane(cliPath: cliPath, paneID: paneID) {
                try? openAction(["-b", bundleIdentifier])
                return true
            }
        }

        // Match by TTY.
        if let targetTTY = target.terminalTTY,
           !targetTTY.isEmpty,
           let matched = panes.first(where: { $0.ttyName == targetTTY }) {
            if weztermFamilyActivatePane(cliPath: cliPath, paneID: matched.paneID) {
                try? openAction(["-b", bundleIdentifier])
                return true
            }
        }

        // Match by working directory.
        if let targetCWD = target.workingDirectory {
            let normalizedTarget = URL(fileURLWithPath: targetCWD).standardizedFileURL.path
            if let matched = panes.first(where: {
                let paneCWD = Self.weztermFamilyNormalizeCWD($0.cwd)
                return URL(fileURLWithPath: paneCWD).standardizedFileURL.path == normalizedTarget
            }) {
                if weztermFamilyActivatePane(cliPath: cliPath, paneID: matched.paneID) {
                    try? openAction(["-b", bundleIdentifier])
                    return true
                }
            }
        }

        // Match by title. The producer (agent hooks) sets paneTitle to a
        // stable, fully-formed string (e.g. "Claude 1a2b3c4d"), so prefer
        // normalized EXACT equality to avoid cross-binding distinct
        // workspaces whose titles are prefixes of one another
        // ("open-island" vs "open-island-2"). Tie-break deterministically
        // by lowest paneID so repeated jumps land on the same pane.
        // `.contains` is kept only as an explicit fuzzy fallback for the
        // case where the terminal decorates the title (icons, cwd suffix).
        if !target.paneTitle.isEmpty {
            let wanted = Self.normalizeTitleForMatch(target.paneTitle)
            let exact = panes
                .filter { Self.normalizeTitleForMatch($0.title) == wanted }
                .min(by: { $0.paneID < $1.paneID })
            if let matched = exact {
                if weztermFamilyActivatePane(cliPath: cliPath, paneID: matched.paneID) {
                    try? openAction(["-b", bundleIdentifier])
                    return true
                }
            }
            // Fuzzy fallback: substring containment, deterministic by paneID.
            let fuzzy = panes
                .filter { $0.title.contains(target.paneTitle) }
                .min(by: { $0.paneID < $1.paneID })
            if let matched = fuzzy {
                if weztermFamilyActivatePane(cliPath: cliPath, paneID: matched.paneID) {
                    try? openAction(["-b", bundleIdentifier])
                    return true
                }
            }
        }

        return false
    }

    struct WeztermFamilyPane: Decodable {
        let windowID: Int
        let tabID: Int
        let paneID: Int
        let title: String
        let cwd: String
        let ttyName: String?
        let isActive: Bool

        enum CodingKeys: String, CodingKey {
            case windowID = "window_id"
            case tabID = "tab_id"
            case paneID = "pane_id"
            case title
            case cwd
            case ttyName = "tty_name"
            case isActive = "is_active"
        }
    }

    private func weztermFamilyListPanes(cliPath: String) -> [WeztermFamilyPane]? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: cliPath)
        task.arguments = ["cli", "list", "--format", "json"]

        let outputPipe = Pipe()
        task.standardOutput = outputPipe
        task.standardError = FileHandle.nullDevice

        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            return nil
        }

        guard task.terminationStatus == 0 else { return nil }

        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        return try? JSONDecoder().decode([WeztermFamilyPane].self, from: data)
    }

    private func weztermFamilyActivatePane(cliPath: String, paneID: Int) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: cliPath)
        task.arguments = ["cli", "activate-pane", "--pane-id", "\(paneID)"]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice

        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func jumpToWarpPane(
        _ target: JumpTarget,
        bundleIdentifier: String = "dev.warp.Warp-Stable"
    ) throws -> String {
        // Activate whichever Warp channel was resolved (Stable / Preview).
        // 1. Always activate Warp first — this is the baseline behavior.
        //    `warpKeystroker.sendCmdShiftRightBracket()` also activates via
        //    AppleScript, but running `open -b` here ensures Warp is foreground
        //    even in the early-return branch below where no AppleScript ever
        //    fires.
        let warpBundleID = Self.warpBundleIdentifiers.contains(bundleIdentifier)
            ? bundleIdentifier
            : "dev.warp.Warp-Stable"
        try openAction(["-b", warpBundleID])

        // 2. If we don't have a mapped pane UUID, we're done. This happens
        //    when WarpSQLiteReader couldn't resolve the agent's cwd to a
        //    pane — usually because the user launched the agent through a
        //    compound command (e.g. `cd /tmp/foo && claude`) that bypassed
        //    Warp's shell-integration prompt render, so terminal_panes.cwd
        //    was never updated for that pane. See the "known limitation"
        //    note in WarpSQLiteReader.lookupPaneUUID for the full story.
        guard let targetPaneUUID = target.warpPaneUUID else {
            return "Activated Warp. No precise pane mapping available."
        }

        // 3. Wait for Warp to actually become the foreground app. `open -b`
        //    exits immediately but the WindowServer activation is async and
        //    can take 50-300ms depending on machine load. We poll
        //    `frontmostApplication` until Warp is really frontmost or we
        //    hit the cap.
        let frontmostStart = Date()
        while !warpFrontmostChecker() {
            if Date().timeIntervalSince(frontmostStart) >= Self.warpFrontmostMaxWait {
                break
            }
            Thread.sleep(forTimeInterval: Self.warpFrontmostPollInterval)
        }

        // 4. Fast path: if Warp is already showing the target pane we're
        //    done — no tab-advance needed.
        if warpFocusedPaneReader() == targetPaneUUID {
            return "Focused the matching Warp tab."
        }

        // 5. Cycle via repeated "Switch to Next Tab" clicks with a cap. We
        //    only need at most tabCount-1 cycles to reach any tab from any
        //    starting point, but +2 is safety margin for counting quirks
        //    and the rare case where active_tab_index is briefly stale
        //    between a click and the next SQLite read. The `KeystrokeInjector`
        //    protocol name is historical; the production implementation
        //    clicks the `Tab ▸ Switch to Next Tab` menu item via AX —
        //    see `DefaultKeystrokeInjector` for the rationale.
        let tabCount = max(1, warpTabCountReader())
        let maxAttempts = tabCount + 2

        for _ in 0..<maxAttempts {
            warpKeystroker.sendCmdShiftRightBracket()
            Thread.sleep(forTimeInterval: Self.warpTabCycleSettleDelay)
            if warpFocusedPaneReader() == targetPaneUUID {
                return "Focused the matching Warp tab."
            }
        }

        return "Activated Warp but could not confirm precision focus."
    }

    private func resolveTerminalApp(preferredName: String) -> TerminalAppDescriptor? {
        let normalized = normalizeTerminalAppName(preferredName)

        // "Unknown" is the hook-side sentinel meaning "we could not classify this
        // terminal". Returning nil here lets jump() fall through to the Finder
        // cwd fallback instead of silently activating the first installed
        // known terminal — the historical behavior that caused Warp sessions to
        // open Terminal.app (or worse, iTerm) windows.
        if normalized == "unknown" {
            return nil
        }

        if let exact = Self.knownApps.first(where: { descriptor in
            descriptor.displayName.lowercased() == normalized || descriptor.aliases.contains(normalized)
        }) {
            return exact
        }

        return Self.knownApps.first(where: isInstalled(descriptor:))
    }

    private func normalizeTerminalAppName(_ preferredName: String) -> String {
        preferredName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private func isInstalled(descriptor: TerminalAppDescriptor) -> Bool {
        descriptor.allBundleIdentifiers.contains { applicationResolver($0) != nil }
    }

    private func preferredBundleIdentifierForAlias(
        for descriptor: TerminalAppDescriptor,
        normalizedPreferredName: String
    ) -> String? {
        if let aliasSpecific = descriptor.preferredBundleIdentifiersByAlias[normalizedPreferredName] {
            return aliasSpecific
        }
        if descriptor.displayName.lowercased() == normalizedPreferredName {
            return descriptor.bundleIdentifier
        }
        return nil
    }

    private func resolveBundleIdentifier(
        for descriptor: TerminalAppDescriptor,
        preferredBundleIdentifier: String?
    ) -> String {
        if let preferredBundleIdentifier, appRunningChecker(preferredBundleIdentifier) {
            return preferredBundleIdentifier
        }
        if let preferredBundleIdentifier, applicationResolver(preferredBundleIdentifier) != nil {
            return preferredBundleIdentifier
        }
        if let running = descriptor.allBundleIdentifiers.first(where: appRunningChecker) {
            return running
        }
        if let installed = descriptor.allBundleIdentifiers.first(where: { applicationResolver($0) != nil }) {
            return installed
        }
        return preferredBundleIdentifier ?? descriptor.bundleIdentifier
    }

    private func runAppleScript(_ script: String) throws -> String {
        try appleScriptRunner(script)
    }

    private static func defaultOpenAction(arguments: [String]) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = arguments

        try task.run()
        task.waitUntilExit()

        guard task.terminationStatus == 0 else {
            throw TerminalJumpError.openFailed(arguments)
        }
    }

    private static func defaultAppleScriptRunner(script: String) throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", script]

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        task.standardOutput = outputPipe
        task.standardError = errorPipe

        try task.run()
        task.waitUntilExit()

        let output = String(data: outputPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard task.terminationStatus == 0 else {
            let stderr = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw TerminalJumpError.appleScriptFailed(stderr.isEmpty ? script : stderr)
        }

        return output
    }

    private static func defaultProcessRunner(executable: String, arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [executable] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Normalizes a title for EXACT match comparison: trims surrounding
    /// whitespace/newlines and collapses internal runs of whitespace to a
    /// single space. This makes equality robust to cosmetic spacing the
    /// terminal may add without weakening it into substring matching.
    static func normalizeTitleForMatch(_ value: String) -> String {
        value
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Escapes a string for safe embedding inside an AppleScript double-
    /// quoted literal AND strips characters that would corrupt downstream
    /// snapshot parsing.
    ///
    /// Two distinct hazards are handled:
    ///   1. AppleScript literal injection — a `"` or `\` in the value can
    ///      terminate the literal or escape the next char, breaking the
    ///      compiled script (and historically enabling script injection).
    ///   2. Snapshot delimiter / control corruption — snapshot output from
    ///      sibling probes is framed with the ASCII field separator
    ///      (`\u{1F}`) and record separator (`\u{1E}`), and parsed by
    ///      splitting on them (see `TerminalJumpTargetResolver`,
    ///      `ForegroundTerminalSessionProbe`). A pane title that contains a
    ///      raw newline or one of those separators would silently split a
    ///      record into the wrong number of fields. We strip all C0
    ///      control characters (incl. `\n`, `\t`, `\u{1F}`, `\u{1E}`) and
    ///      DEL so a hostile/odd title can't corrupt either layer.
    private func escapeAppleScript(_ value: String?) -> String {
        guard let value else {
            return ""
        }

        // Drop C0 control chars (U+0000…U+001F, includes the field/record
        // separators and newline/tab) and DEL (U+007F). Replace each with a
        // single space so word boundaries survive for fuzzy matching.
        let sanitized = String(value.unicodeScalars.map { scalar -> Character in
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return " "
            }
            return Character(scalar)
        })

        return sanitized
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

enum TerminalJumpError: Error, LocalizedError {
    case unsupportedTerminal(String)
    case openFailed([String])
    case appleScriptFailed(String)

    var errorDescription: String? {
        switch self {
        case let .unsupportedTerminal(terminal):
            "Could not resolve a supported terminal app for \(terminal)."
        case let .openFailed(arguments):
            "Failed to launch terminal with arguments: \(arguments.joined(separator: " "))"
        case let .appleScriptFailed(message):
            "Terminal automation failed: \(message)"
        }
    }
}

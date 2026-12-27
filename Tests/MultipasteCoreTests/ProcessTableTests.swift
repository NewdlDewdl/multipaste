// SPDX-FileCopyrightText: Copyright (c) 2026 Rohin Agrawal
// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0

import Foundation
@testable import MultipasteCore

enum ProcessTableTests {

    static func registerAll() {
        TestRegistry.register("ProcessTable/realAppMatched", realAppMatched)
        TestRegistry.register("ProcessTable/homeApplicationsVariantMatched", homeApplicationsVariantMatched)
        TestRegistry.register("ProcessTable/shellWithPathInArgsExcluded", shellWithPathInArgsExcluded)
        TestRegistry.register("ProcessTable/grepWithPathInArgsExcluded", grepWithPathInArgsExcluded)
        TestRegistry.register("ProcessTable/tailWithPathInArgsExcluded", tailWithPathInArgsExcluded)
        TestRegistry.register("ProcessTable/ownPidExcluded", ownPidExcluded)
        TestRegistry.register("ProcessTable/multipleRealSiblingsMatched", multipleRealSiblingsMatched)
        TestRegistry.register("ProcessTable/argv0WithTrailingArgsStillMatches", argv0WithTrailingArgsStillMatches)
        TestRegistry.register("ProcessTable/headerRowSkipped", headerRowSkipped)
        TestRegistry.register("ProcessTable/leadingWhitespacePidParsed", leadingWhitespacePidParsed)
        TestRegistry.register("ProcessTable/blankAndMalformedLinesSkipped", blankAndMalformedLinesSkipped)
        TestRegistry.register("ProcessTable/emptyOutputYieldsEmpty", emptyOutputYieldsEmpty)
        TestRegistry.register("ProcessTable/unrelatedAppNotMatched", unrelatedAppNotMatched)
        TestRegistry.register("ProcessTable/realWorldBugScenarioRegressionGuard", realWorldBugScenarioRegressionGuard)
        // v2.4.3: dev-build (SwiftPM `.build/…`) siblings must count too.
        TestRegistry.register("ProcessTable/devBuildDebugMatched", devBuildDebugMatched)
        TestRegistry.register("ProcessTable/devBuildReleaseMatched", devBuildReleaseMatched)
        TestRegistry.register("ProcessTable/installedPlusDevBuildBothMatched", installedPlusDevBuildBothMatched)
        TestRegistry.register("ProcessTable/devBuildWithTrailingArgsMatched", devBuildWithTrailingArgsMatched)
        TestRegistry.register("ProcessTable/shellReferencingDevBuildPathExcluded", shellReferencingDevBuildPathExcluded)
        TestRegistry.register("ProcessTable/tailOnDevBuildPathExcluded", tailOnDevBuildPathExcluded)
        TestRegistry.register("ProcessTable/nonMultipasteBinaryInBuildDirExcluded", nonMultipasteBinaryInBuildDirExcluded)
        TestRegistry.register("ProcessTable/devBuildAndInstalledDedupExactRealScenario", devBuildAndInstalledDedupExactRealScenario)
    }

    private static let bin = "/Applications/Multipaste.app/Contents/MacOS/Multipaste"
    /// A SwiftPM dev build as launched by `swift run` — the exact argv0 of
    /// the stray process that caused the 2026-07-21 dueling-picker paste bug.
    private static let devBin = "/Users/newdldewdl/code/multipaste/.build/arm64-apple-macosx/debug/Multipaste"

    static func realAppMatched() throws {
        let ps = "703 \(bin)"
        try expectEqual(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999), [703])
    }

    static func homeApplicationsVariantMatched() throws {
        // ~/Applications install — argv0 still ends with the suffix.
        let ps = "421 /Users/rohin/Applications/Multipaste.app/Contents/MacOS/Multipaste"
        try expectEqual(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999), [421])
    }

    static func shellWithPathInArgsExcluded() throws {
        // THE BUG: a shell that merely references the binary path in its
        // arguments must NOT be matched (its argv0 is /bin/zsh).
        let ps = "26250 /bin/zsh -c pgrep -fl Multipaste.app/Contents/MacOS/Multipaste"
        try expect(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999).isEmpty,
                   "a shell whose ARGS mention the binary path must not be treated as a Multipaste instance")
    }

    static func grepWithPathInArgsExcluded() throws {
        let ps = "40012 /usr/bin/grep -F Multipaste.app/Contents/MacOS/Multipaste"
        try expect(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999).isEmpty,
                   "grep for the path must not be matched")
    }

    static func tailWithPathInArgsExcluded() throws {
        let ps = "51234 tail -f /Applications/Multipaste.app/Contents/MacOS/Multipaste"
        try expect(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999).isEmpty,
                   "tail -f on the binary must not be matched")
    }

    static func ownPidExcluded() throws {
        let ps = "555 \(bin)"
        try expect(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 555).isEmpty,
                   "our own process must never be a 'sibling' to kill")
    }

    static func multipleRealSiblingsMatched() throws {
        let ps = """
        100 \(bin)
        200 /Users/rohin/Applications/Multipaste.app/Contents/MacOS/Multipaste
        300 /bin/zsh -c echo Multipaste.app/Contents/MacOS/Multipaste
        """
        try expectEqual(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999), [100, 200])
    }

    static func argv0WithTrailingArgsStillMatches() throws {
        let ps = "808 \(bin) --debug --verbose"
        try expectEqual(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999), [808])
    }

    static func headerRowSkipped() throws {
        // `ps -Ao pid,command` prints a "  PID COMMAND" header.
        let ps = """
          PID COMMAND
          703 \(bin)
        """
        try expectEqual(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999), [703],
                        "header row must be skipped (PID isn't an integer), real app still matched")
    }

    static func leadingWhitespacePidParsed() throws {
        // ps right-aligns pids; leading spaces must be tolerated.
        let ps = "  703 \(bin)"
        try expectEqual(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999), [703])
    }

    static func blankAndMalformedLinesSkipped() throws {
        let ps = """

        not-a-pid-line
        \(bin)
        909 \(bin)

        """
        // Line 3 has no pid prefix (just the path, no space-after-pid form
        // where the first token is a non-int) → skipped. Only 909 matches.
        try expectEqual(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999), [909])
    }

    static func emptyOutputYieldsEmpty() throws {
        try expect(ProcessTable.multipasteSiblingPIDs(psOutput: "", ownPID: 999).isEmpty)
        try expect(ProcessTable.multipasteSiblingPIDs(psOutput: "\n\n  \n", ownPID: 999).isEmpty)
    }

    static func unrelatedAppNotMatched() throws {
        let ps = "900 /Applications/SomethingElse.app/Contents/MacOS/SomethingElse"
        try expect(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999).isEmpty)
    }

    /// The exact scenario that motivated the fix: the real app plus two
    /// bystander processes that reference the binary path in their args.
    /// Only the real app's PID may be returned.
    static func realWorldBugScenarioRegressionGuard() throws {
        let ps = """
          703 \(bin)
        26250 /bin/zsh -c pgrep -fl Multipaste.app/Contents/MacOS/Multipaste
        40012 /usr/bin/grep -F Multipaste.app/Contents/MacOS/Multipaste
        """
        try expectEqual(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999), [703],
                        "only the genuine Multipaste process is a sibling; the shell and grep are bystanders")
    }

    // MARK: - Dev-build siblings (v2.4.3)
    //
    // A `swift run` / `.build/<triple>/{debug,release}/Multipaste` build is a
    // REAL Multipaste instance: it registers the same global hotkey and writes
    // the same history.json. Before v2.4.3 the matcher ignored it, which let a
    // stale dev build and the installed app run at once — two pickers open on
    // every hotkey press and the synthesized ⌘V lands in a focus state
    // corrupted by two panels tearing down at once, so pastes silently fail
    // while the clipboard write (right-click Paste) still works. Newer-wins
    // single-instance must see across the path boundary. The bystander guards
    // below prove we do this by matching argv0, NOT the whole command line —
    // the same discipline that fixed the v2.1.2 substring bug.

    static func devBuildDebugMatched() throws {
        let ps = "1655 \(devBin)"
        try expectEqual(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999), [1655],
                        "a `swift run` debug build is a real sibling")
    }

    static func devBuildReleaseMatched() throws {
        let ps = "1656 /Users/rohin/code/multipaste/.build/arm64-apple-macosx/release/Multipaste"
        try expectEqual(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999), [1656],
                        "a release-config dev build is a real sibling too")
    }

    static func installedPlusDevBuildBothMatched() throws {
        // The dual-run condition itself: both must be reported so newer-wins
        // enforce() can terminate the older one.
        let ps = """
        87178 \(bin)
        1655 \(devBin)
        """
        try expectEqual(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999), [87178, 1655],
                        "installed app AND a coexisting dev build are both real instances")
    }

    static func devBuildWithTrailingArgsMatched() throws {
        let ps = "45 \(devBin) --debug --verbose"
        try expectEqual(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999), [45],
                        "trailing args don't change argv0")
    }

    static func shellReferencingDevBuildPathExcluded() throws {
        // Bystander guard for the DEV path: a shell whose ARGS mention the
        // .build binary has argv0 /bin/zsh and must not be matched.
        let ps = "42 /bin/zsh -c pgrep -fl \(devBin)"
        try expect(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999).isEmpty,
                   "a shell whose args mention the dev-build path must not be matched")
    }

    static func tailOnDevBuildPathExcluded() throws {
        let ps = "43 tail -f \(devBin)"
        try expect(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999).isEmpty,
                   "tail -f on the dev binary must not be matched (argv0 is tail)")
    }

    static func nonMultipasteBinaryInBuildDirExcluded() throws {
        // Living under a .build dir is not sufficient; argv0 must actually be
        // the Multipaste executable.
        let ps = "44 /Users/rohin/proj/.build/arm64-apple-macosx/debug/SomethingElse"
        try expect(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999).isEmpty,
                   "a non-Multipaste binary under .build must not be matched")
    }

    static func devBuildAndInstalledDedupExactRealScenario() throws {
        // Byte-for-byte the `ps -Ao pid,command` shape of the machine state
        // that produced the bug report, plus a bystander editor with the
        // path open. Only the two real instances (installed + dev) count.
        let ps = """
        87178 /Applications/Multipaste.app/Contents/MacOS/Multipaste
         1655 /Users/newdldewdl/code/multipaste/.build/arm64-apple-macosx/debug/Multipaste
         2100 /Applications/Cursor.app/Contents/MacOS/Cursor /Users/newdldewdl/code/multipaste/.build/arm64-apple-macosx/debug/Multipaste
        """
        try expectEqual(ProcessTable.multipasteSiblingPIDs(psOutput: ps, ownPID: 999), [87178, 1655],
                        "installed + dev are siblings; an editor that merely opened the path is a bystander")
    }
}

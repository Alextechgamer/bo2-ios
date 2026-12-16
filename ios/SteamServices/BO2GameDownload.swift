// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright 2026 BO2 iOS contributors
// Madeira Converter Exception: see ../SteamAuth/LICENSE-EXCEPTION.md
#if canImport(UIKit)
import Foundation
import UIKit

/// Downloads the signed-in account's own copy of the game from Steam's content
/// servers into the app's game folder. Steam issues the depot keys only to an
/// account that owns the game; nothing is fetched from anywhere else and the
/// files are stored as Steam delivers them.
@MainActor
@objc(BO2GameDownload)
final class BO2GameDownload: NSObject {
    /// The games whose mode this app was built with. An app built from fewer
    /// executables does not fetch the files of the modes it cannot run.
    private static let apps: [(id: UInt32, name: String)] = {
        let all: [(id: UInt32, name: String, mode: String)] =
            [(202970, "Campaign", "sps"), (202990, "Multiplayer", "mps"), (212910, "Zombies", "zms")]
        let built = all.filter { app in
            guard let root = Bundle.main.resourceURL else { return false }
            return FileManager.default.fileExists(
                atPath: root.appendingPathComponent("Modes/\(app.mode)/pe_sections.bin").path)
        }
        return (built.isEmpty ? all : built).map { (id: $0.id, name: $0.name) }
    }()
    private static var task: Task<Void, Never>?

    @objc(isRunning) static var isRunning: Bool { task != nil }

    @objc(startWithStatus:)
    static func start(status: @escaping (String, Bool) -> Void) {
        guard task == nil else { return }
        guard SteamSignIn.isSignedIn else {
            status("Sign in to Steam first, then tap Game Files again.", true)
            return
        }
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task { @MainActor in
            let message: String
            do {
                try await run { status($0, false) }
                message = "Game files and owned DLC installed. Choose a mode to play."
            } catch is CancellationError {
                message = "Download paused. Tap Game Files to continue."
            } catch {
                message = Task.isCancelled ? "Download paused. Tap Game Files to continue."
                    : SteamSignIn.message(error) + " Tap Game Files to try again."
            }
            UIApplication.shared.isIdleTimerDisabled = false
            task = nil
            status(message, true)
        }
    }

    @objc static func cancel() { task?.cancel() }

    private static func run(_ status: @escaping (String) -> Void) async throws {
        let files = FileManager.default
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
        let installed = support.appendingPathComponent("BO2GameFiles", isDirectory: true)
        let partial = support.appendingPathComponent("BO2GameFiles.partial", isDirectory: true)
        let repair = support.appendingPathComponent("BO2GameFiles.repair", isDirectory: true)
        let retired = support.appendingPathComponent("BO2GameFiles.retired", isDirectory: true)
        let journals = support.appendingPathComponent("BO2GameFiles.download", isDirectory: true)
        try recoverInterruptedPublish(installed: installed, retired: retired)
        // The game folder is never written while it is installed. A first
        // download fills BO2GameFiles.partial; a check of an existing install
        // repairs a copy of it in BO2GameFiles.repair. Either one becomes the
        // game folder only once every part is there and verified, so a
        // cancelled, failed or out-of-space run leaves the installed files as
        // they were.
        let existing = files.fileExists(atPath: installed.path)
        let target = existing ? repair : partial
        if existing {
            status("Preparing a copy of the game files to check…")
            try await stageRepairCopy(of: installed, at: repair)
        } else {
            try? files.removeItem(at: repair)
        }
        try files.createDirectory(at: target, withIntermediateDirectories: true)

        status("Connecting to Steam…")
        let session = BO2SteamServices.shared.session
        try await session.ensureConnected()
        let fetcher = SteamLibraryFetcher(session: session)
        let downloader = DepotDownloader(session: session)
        // DLC the account owns is installed with the game; the runtime then authorises a pack by ownership.
        status("Checking owned games and DLC with Steam…")
        let owned = (try? await fetcher.fetchOwnedAppIDs()) ?? []
        var done = 0
        var refused: Error?
        for (index, app) in apps.enumerated() {
            try Task.checkCancellation()
            let label = "\(app.name) (\(index + 1) of \(apps.count))"
            status("Reading \(label) from Steam…")
            guard let info = try await fetcher.fetchInstallInfo(appID: app.id, ownedDLC: owned) else { continue }
            do {
                try await downloader.install(info, into: target, journals: journals,
                    ownedDLC: owned,
                    ownedDepots: { try? await fetcher.ownedDepotIDs() },
                    progress: { progress in
                        switch progress.phase {
                        case .preparing: status("Checking \(label)…")
                        case .finishing: status("Finishing \(label)…")
                        case .downloading:
                            status(String(format: "Downloading %@ · %.0f%% of %.1f GB · %.1f MB/s", label,
                                          progress.fraction * 100, Double(progress.totalBytes) / 1e9,
                                          progress.bytesPerSecond / 1e6))
                        }
                    })
                done += 1
            } catch SteamError.depotKeyNotFound(let depot) {
                // A mode this account does not own is left out.
                refused = SteamError.depotKeyNotFound(depot)
            } catch SteamError.depotNotFound(let id) {
                refused = SteamError.depotNotFound(id)
            }
        }
        guard done > 0 else { throw refused ?? SteamError.depotNotFound(apps[0].id) }
        try Task.checkCancellation()
        if existing {
            status("Installing the checked game files…")
            try await publish(repair, over: installed, retired: retired)
        } else {
            try files.moveItem(at: partial, to: installed)
        }
        try? files.removeItem(at: journals)
    }

    /// Makes the copy of the installed folder that a check repairs. On APFS
    /// FileManager clones the files, so the copy takes no space until a
    /// repaired chunk replaces blocks it shares with the installed files. A
    /// paused check resumes on the copy it already made.
    private static func stageRepairCopy(of installed: URL, at repair: URL) async throws {
        let files = FileManager.default
        if files.fileExists(atPath: repair.path) { return }
        // The copy only takes the repair folder's name once it is whole.
        let copying = repair.deletingLastPathComponent()
            .appendingPathComponent(repair.lastPathComponent + ".copying", isDirectory: true)
        try? files.removeItem(at: copying)
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.copyItem(at: installed, to: copying)
        }.value
        try files.moveItem(at: copying, to: repair)
    }

    /// Puts the repaired copy in place of the installed folder. Where the
    /// volume can swap two folders in one step the launcher sees either the
    /// old or the repaired folder, never a mix; otherwise the old folder is
    /// moved aside first and put back if the repaired one cannot take its
    /// place.
    private static func publish(_ repaired: URL, over installed: URL, retired: URL) async throws {
        let files = FileManager.default
        try? files.removeItem(at: retired)
        var previous = retired
        if renamex_np(repaired.path, installed.path, UInt32(RENAME_SWAP)) == 0 {
            // `repaired` now names the previous install. As BO2GameFiles.retired
            // an interrupted removal is finished by the next run.
            if (try? files.moveItem(at: repaired, to: retired)) == nil { previous = repaired }
        } else {
            try files.moveItem(at: installed, to: retired)
            do {
                try files.moveItem(at: repaired, to: installed)
            } catch {
                try? files.moveItem(at: retired, to: installed)
                throw error
            }
        }
        // The previous install can be large: remove it off the main actor.
        let old = previous
        _ = await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: old) }.value
    }

    /// A run stopped between moving the old folder aside and removing it
    /// leaves it as BO2GameFiles.retired: it is put back when nothing took its
    /// place, and removed otherwise.
    private static func recoverInterruptedPublish(installed: URL, retired: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: retired.path) else { return }
        if files.fileExists(atPath: installed.path) {
            try? files.removeItem(at: retired)
        } else {
            try files.moveItem(at: retired, to: installed)
        }
    }
}
#endif

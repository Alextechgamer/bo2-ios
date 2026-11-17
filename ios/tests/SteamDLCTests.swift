import Foundation

// Host-only authentication boundary; no account or network is used.
enum SteamDevice { static let name = "DLC fixture" }
enum SteamSignIn {
    static var revision: UInt64 = 0
    static let didChange = Notification.Name("BO2SteamSignInDidChange")
    static var isSignedIn: Bool { false }
    static func credentialsForDock() -> (accountName: String, refreshToken: String)? { nil }
    static func flag(_ name: String, default fallback: Bool) -> Bool { false }
    static func message(_ error: Error) -> String { error.localizedDescription }
}

@MainActor final class DLCSession: SteamCMSession {
    var cellID: UInt32 = 1
    var steamID: UInt64 = 101
    var identityDidChange: (@MainActor (UInt64) -> Void)?
    var owned: [UInt32] = [202990, 219091]
    func acquireRuntimeLease() throws -> UUID { UUID() }
    func releaseRuntimeLease(_ lease: UUID) {}
    func ensureConnected() async throws {}
    func disconnectGracefully() async {}
    func sendClientMessage(eMsg: EMsg, body: Data) async throws {}
    func awaitLicenseList(timeout: TimeInterval) async throws -> [UInt32] { [10] }
    func callServiceMethod(method: SteamServiceMethod, body: Data, timeout: TimeInterval) async throws -> Data { throw SteamError.invalidMessage }
    func reply(_ type: EMsg, _ data: Data) -> SteamMessageCodec.IncomingMessage {
        .init(eMsg: type, rawEMsg: type.rawValue, isProtobuf: true, header: .init(), body: data)
    }
    func sendAndWait(eMsg: EMsg, body: Data, responseEMsg: EMsg, timeout: TimeInterval) async throws -> SteamMessageCodec.IncomingMessage {
        if eMsg == .clientPICSAccessTokenRequest { return reply(responseEMsg, Data()) }
        if eMsg == .clientGetDepotDecryptionKey {
            var response = ProtobufEncoder(); response.writeUInt32(fieldNumber: 1, value: 15)
            return reply(responseEMsg, response.data)
        }
        throw SteamError.invalidMessage
    }
    func sendAndWaitPICS(eMsg: EMsg, body: Data, timeout: TimeInterval) async throws -> [SteamMessageCodec.IncomingMessage] {
        var request = ProtobufDecoder(body), appID: UInt32?
        while let tag = try request.readTag() {
            if tag.fieldNumber == 2 {
                var app = ProtobufDecoder(try request.readBytes())
                while let field = try app.readTag() {
                    if field.fieldNumber == 1 { appID = UInt32(try app.readVarint()) }
                    else { try app.skip(wireType: field.wireType) }
                }
            } else { try request.skip(wireType: tag.wireType) }
        }
        var item = ProtobufEncoder(), response = ProtobufEncoder()
        if let id = appID {
            let text: String
            switch id {
            case 202990:
                text = "\"appinfo\" { \"common\" { \"name\" \"Multiplayer\" } \"depots\" { \"700\" { \"dlcappid\" \"219091\" \"depotfromapp\" \"202970\" } \"701\" { \"dlcappid\" \"999\" \"depotfromapp\" \"999\" } } }"
            case 202970:
                text = "\"appinfo\" { \"common\" { \"name\" \"Shared content\" } \"depots\" { \"700\" { \"manifests\" { \"public\" \"1234\" } } } }"
            default: preconditionFailure("Unowned DLC metadata must not be fetched")
            }
            item.writeUInt32(fieldNumber: 1, value: id)
            item.writeBytes(fieldNumber: 5, value: Data(text.utf8))
            response.writeBytes(fieldNumber: 1, value: item.data)
        } else {
            var vdf = Data([0]); vdf.append(contentsOf: "appids\0".utf8)
            for (index, id) in owned.enumerated() {
                vdf.append(2); vdf.append(contentsOf: "\(index)\0".utf8)
                var value = id.littleEndian; withUnsafeBytes(of: &value) { vdf.append(contentsOf: $0) }
            }
            vdf.append(8)
            item.writeUInt32(fieldNumber: 1, value: 10); item.writeBytes(fieldNumber: 5, value: vdf)
            response.writeBytes(fieldNumber: 3, value: item.data)
        }
        return [reply(.clientPICSProductInfoResponse, response.data)]
    }
}

@main struct SteamDLCChecks {
    @MainActor static func main() async throws {
        let cm = DLCSession(), fetcher = SteamLibraryFetcher(session: DLCSession())
        let owned = try await fetcher.fetchOwnedAppIDs()
        precondition(owned == [202990, 219091], "DLC must survive ownership lookup")
        var app = SteamAppInfo(appID: 202990)
        app.depots = [
            .init(depotID: 1, manifests: ["public": 10]),
            .init(depotID: 2, dlcAppID: 219091, manifests: ["public": 20]),
            .init(depotID: 3, dlcAppID: 999, manifests: ["public": 30]),
            .init(depotID: 4, dlcAppID: 219091, manifests: ["public": 40], language: "german"),
            .init(depotID: 5, oslist: "macos", dlcAppID: 219091, manifests: ["public": 50]),
            .init(depotID: 6, dlcAppID: 219091, manifests: ["public": 60], isSharedInstall: true)]
        precondition(app.installDepots().map(\.depotID) == [1])
        precondition(app.installDepots(ownedDLC: owned).map(\.depotID) == [1, 2])
        // Nuketown's shape from Steam's cached BO2 Multiplayer product info.
        let nuketown = SteamAppInfo.parse(appID: 202990, from: ["appinfo": [
            "common": ["name": "Multiplayer"], "depots": ["219091": [
                "dlcappid": UInt32(219091), "manifests": ["public": [
                    "gid": "3185257489268655163", "size": "336598208", "download": "247761792"]]]]]])!
        precondition(nuketown.installDepots().isEmpty)
        precondition(nuketown.installDepots(ownedDLC: owned).map(\.depotID) == [219091])
        let resolved = try await fetcher.fetchInstallInfo(appID: 202990, ownedDLC: owned)!
        precondition(resolved.installDepots(ownedDLC: owned).map(\.depotID) == [700])
        precondition(resolved.depots.first(where: { $0.depotID == 700 })?.publicManifestID == 1234)
        let otherFetcher = SteamLibraryFetcher(session: cm)
        _ = try await otherFetcher.fetchOwnedAppIDs()
        cm.steamID = 202; cm.owned = [202990]
        let other = try await otherFetcher.fetchOwnedAppIDs()
        precondition(!other.contains(219091), "A previous account must not supply DLC ownership")
        // Refusal of an explicitly owned DLC must not be silently skipped.
        let downloader = DepotDownloader(session: cm)
        downloader.contentHosts = { _ in ["https://unused.invalid"] }
        app.depots = [.init(depotID: 2, dlcAppID: 219091, manifests: ["public": 20])]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        // Windows installers bundled inside base depots must not block iOS
        // game/DLC repair, even if their existing path cannot be written.
        let install = root.appendingPathComponent("install")
        let journals = root.appendingPathComponent("journals")
        try FileManager.default.createDirectory(at: install, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: journals, withIntermediateDirectories: true)
        let sentinel = Data("existing non-game item".utf8)
        let redist = install.appendingPathComponent("redist")
        try FileManager.default.createDirectory(at: redist, withIntermediateDirectories: true)
        try sentinel.write(to: redist.appendingPathComponent("keep.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: redist.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: redist.path) }
        let manifest = DepotManifest(depotID: 219091, manifestGID: 1, creationTime: 0,
            totalUncompressedSize: 4, totalCompressedSize: 0, files: [
                .init(filename: "redist\\DirectX", size: 0, flags: 0x40, chunks: []),
                .init(filename: "REDIST\\DirectX\\DXSETUP.exe", size: 9, flags: 0, chunks: []),
                .init(filename: "_CommonRedist\\vcredist\\setup.exe", size: 9, flags: 0, chunks: []),
                .init(filename: "zone\\all\\mp_nuketown_2020.ff", size: 4, flags: 0, chunks: [
                    .init(sha: Data(repeating: 0, count: 20), crc: 0, offset: 0,
                          compressedSize: 3, uncompressedSize: 4)])])
        let plan = DepotDownloader.DepotPlan(depotID: 219091, manifestGID: 1, key: Data(),
            manifest: manifest, hosts: [], auth: [:], declaredSize: 4, health: ContentHostHealth())
        let prepared = try DepotDownloader.prepare(plans: [plan], installURL: install, journalDir: journals)
        precondition(prepared.fileCount == 1 && prepared.totalUncompressed == 4)
        precondition(prepared.paths[0].prefix(3).allSatisfy { $0.isEmpty })
        precondition(prepared.totalBytes == 3 && prepared.pending[0].map(\.key) == [UInt64(3) << 32],
            "Skipped entries must preserve manifest indices for chunk downloads and resume journals")
        let retained = try Data(contentsOf: redist.appendingPathComponent("keep.txt"))
        precondition(retained == sentinel)
        precondition(FileManager.default.fileExists(atPath: install.appendingPathComponent("zone/all/mp_nuketown_2020.ff").path))
        do {
            try await downloader.install(app, into: root, journals: root.appendingPathComponent("journal"),
                ownedDLC: [219091], ownedDepots: { [1] }, progress: { _ in })
            preconditionFailure("Refused owned DLC must fail visibly")
        } catch SteamError.depotKeyNotFound(let id) { precondition(id == 2) }
        print("Owned DLC selection, shared metadata, account changes and refusal: PASS")
    }
}

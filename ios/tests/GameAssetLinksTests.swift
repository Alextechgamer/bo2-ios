import Foundation

@main struct GameAssetLinksTests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let imported = root.appendingPathComponent("imported")
        let installed = root.appendingPathComponent("installed")
        let players = root.appendingPathComponent("account/players")
        for dir in [imported, installed, players] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        for file in [imported.appendingPathComponent("zone"), imported.appendingPathComponent("extra"), installed.appendingPathComponent("zone"), players.appendingPathComponent("save")] {
            try Data("fixture".utf8).write(to: file)
        }
        let game = try BO2GameAssetLinks.prepare(assets: imported, players: players)
        try Data("keep".utf8).write(to: game.appendingPathComponent("generated"))
        _ = try BO2GameAssetLinks.prepare(assets: installed, players: players)
        precondition(!fm.fileExists(atPath: game.appendingPathComponent("extra").path))
        precondition(fm.fileExists(atPath: imported.appendingPathComponent("extra").path))
        let zoneTarget = try fm.destinationOfSymbolicLink(atPath: game.appendingPathComponent("zone").path)
        precondition(URL(fileURLWithPath: zoneTarget).resolvingSymlinksInPath() == installed.appendingPathComponent("zone").resolvingSymlinksInPath())
        precondition(fm.fileExists(atPath: game.appendingPathComponent("players/save").path))
        precondition(fm.fileExists(atPath: game.appendingPathComponent("generated").path))
        _ = try BO2GameAssetLinks.prepare(assets: imported, players: players)
        precondition(fm.fileExists(atPath: game.appendingPathComponent("extra").path))
        print("Game asset source switching: PASS")
    }
}

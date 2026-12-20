import Foundation

// Staging only: never removes source assets or ordinary files in game storage.
enum BO2GameAssetLinks {
    static func prepare(assets: URL, players: URL) throws -> URL {
        let files = FileManager.default
        let game = players.deletingLastPathComponent().appendingPathComponent("game", isDirectory: true)
        if let type = try? files.attributesOfItem(atPath: game.path)[.type] as? FileAttributeType {
            guard type == .typeDirectory else { throw NSError(domain: "BO2GameFiles", code: 1, userInfo: [NSLocalizedDescriptionKey: "Game storage must be an ordinary directory."]) }
        } else { try files.createDirectory(at: game, withIntermediateDirectories: true) }
        var links = try files.contentsOfDirectory(at: assets, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.lowercased() != "players" }
            .map { ($0.lastPathComponent, $0) }
        links.append(("players", players))
        let selectedNames = Set(links.map { $0.0 })
        for entry in try files.contentsOfDirectory(at: game, includingPropertiesForKeys: nil) {
            if !selectedNames.contains(entry.lastPathComponent),
               (try? files.destinationOfSymbolicLink(atPath: entry.path)) != nil {
                try files.removeItem(at: entry)
            }
        }
        for (name, target) in links {
            let destination = game.appendingPathComponent(name)
            let previous = try? files.destinationOfSymbolicLink(atPath: destination.path)
            if previous == target.path { continue }
            if previous != nil { try files.removeItem(at: destination) }
            try files.createSymbolicLink(at: destination, withDestinationURL: target)
        }
        return game
    }
}

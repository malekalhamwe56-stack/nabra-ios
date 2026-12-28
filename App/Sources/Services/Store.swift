import Foundation
import NabraCore

/// Everything the app remembers. One encrypted file on this iPhone, left out of backups, never uploaded.
struct Saved: Codable {
    var memory = Memory()
    var skills: [TaughtSkill] = []
    var tasks: [ScheduledTask] = []

    private static let url: URL = {
        let folder = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "nabra.json")
    }()

    static func load() -> Saved {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: Self.url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var url = Self.url, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

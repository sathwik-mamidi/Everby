import Foundation

enum AppLog {
    static func write(_ message: String) {
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".everby", isDirectory: true)
        let fileURL = directory.appendingPathComponent("app.log")

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let line = "\(Date()): \(message)\n"
            if FileManager.default.fileExists(atPath: fileURL.path),
               let handle = try? FileHandle(forWritingTo: fileURL) {
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(line.utf8))
                try handle.close()
            } else {
                try line.write(to: fileURL, atomically: true, encoding: .utf8)
            }
        } catch {
            NSLog("Everby log failed: \(error.localizedDescription)")
        }
    }
}

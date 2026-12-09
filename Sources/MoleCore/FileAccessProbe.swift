import Foundation
import Darwin

public enum FileAccessProbe: String, Sendable {
    case unchecked, accessible, denied, unavailable

    /// Opens existing protected locations without reading their contents. FDA
    /// has no supported status API, so this is deliberately reported as a
    /// protected-location access check rather than a definitive TCC grant.
    public static func check(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> FileAccessProbe {
        let locations = [("Library/Application Support/com.apple.TCC/TCC.db", false),
                         ("Library/Mail", true), ("Library/Messages", true), ("Library/Safari", true)]
        var accessible = false
        for (path, directory) in locations {
            let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (directory ? O_DIRECTORY : 0)
            let descriptor = open(home.appendingPathComponent(path).path, flags)
            if descriptor >= 0 { close(descriptor); accessible = true; continue }
            if errno == EPERM || errno == EACCES { return .denied }
        }
        return accessible ? .accessible : .unavailable
    }
}

import Foundation
import MolePrivilege

Task {
    do {
        let token = ProcessInfo.processInfo.environment["MOLE_MAINTENANCE_TOKEN"] ?? ""
        let response = try await MaintenanceHelperClient().execute(Array(CommandLine.arguments.dropFirst()), token: token)
        try FileHandle.standardOutput.write(contentsOf: response.output)
        try FileHandle.standardError.write(contentsOf: response.diagnostics)
        exit(response.status)
    } catch {
        try? FileHandle.standardError.write(contentsOf: Data((error.localizedDescription + "\n").utf8))
        exit(77)
    }
}
dispatchMain()

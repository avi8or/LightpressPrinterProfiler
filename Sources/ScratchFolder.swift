import Foundation

/// Deletes its files once nothing refers to it
final class ScratchFolder {
    // Quitting skips deinit, so everything this launch creates shares one folder that quitting can remove
    static let launch=FileManager.default.temporaryDirectory.appendingPathComponent("LightpressPrinterProfiler-"+UUID().uuidString)
    static func location(_ prefix:String)->URL {
        // macOS can clear old temporary folders while the app is still open
        try? FileManager.default.createDirectory(at:launch,withIntermediateDirectories:true)
        return launch.appendingPathComponent(prefix+UUID().uuidString)
    }
    static func discardLaunch(){try? FileManager.default.removeItem(at:launch)}

    let url=ScratchFolder.location("Inspection-")
    init()throws {try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)}
    deinit{try? FileManager.default.removeItem(at:url)}
}

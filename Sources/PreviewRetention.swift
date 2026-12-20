import Foundation

/// The image stack can expire before Undo releases its references and generator inputs
final class ChartPreviewImages {
    private let urls:[URL]
    let bytes:Int

    init(_ layout:PreparedPatchLayout) {
        urls=layout.files.filter{$0.pathExtension=="tif"}
        bytes=urls.reduce(0){$0+((try? $1.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0)}
    }
    deinit {
        for url in urls {try? FileManager.default.removeItem(at:url)}
    }
}

final class SourceUndoHistory {
    private var revisions=[NSObject]()
    private let limit=8

    func add(to undo:UndoManager)->NSObject {
        let entry=NSObject()
        revisions.append(entry)
        if revisions.count>limit {undo.removeAllActions(withTarget:revisions.removeFirst())}
        return entry
    }
    func reset(_ undo:UndoManager?) {
        for entry in revisions {undo?.removeAllActions(withTarget:entry)}
        revisions.removeAll()
    }
}

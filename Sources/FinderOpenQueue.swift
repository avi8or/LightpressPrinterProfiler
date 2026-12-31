import Foundation

final class FinderOpenQueue {
    private var waiting=[(urls:[URL],project:UUID?)]()
    private var draining=false
    var isEmpty:Bool {waiting.isEmpty}
    var incomingProject:URL? {
        waiting.lazy.flatMap(\.urls).first{ProjectFolderExport.isNative($0) || ProjectFolderExport.isExport($0)}
    }

    func append(_ urls:[URL],project:UUID?) {
        if !urls.isEmpty {waiting.append((urls,project))}
    }
    // Only profiles opened in the same Finder event can form a comparison pair
    func drain(blocked:@escaping ()->Bool,open:@escaping ([URL],UUID?)->Void) {
        guard !draining,!isEmpty else{return}
        draining=true
        func next() {
            guard !self.isEmpty else{self.draining=false;return}
            if blocked() {
                DispatchQueue.main.asyncAfter(deadline:.now()+0.1){next()}
                return
            }
            let event=self.waiting.removeFirst()
            open(event.urls,event.project)
            DispatchQueue.main.async{next()}
        }
        next()
    }
}

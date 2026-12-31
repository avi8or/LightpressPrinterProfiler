import Foundation
import Darwin

/// Saving fixes the byte count while the running process keeps appending
final class ConsoleTranscript {
    private let lock=NSLock()
    private var memory=Data(),file:FileHandle?,size=0,failure:Error?
    private static let block=128*1024
    var count:Int {lock.withLock{size}}
    var incomplete:Bool {lock.withLock{failure != nil}}

    private static func create(_ path:URL)throws->FileHandle {
        let fd=Darwin.open(path.path,O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC,0o600)
        guard fd>=0 else{throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)}
        return FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    }
    func append(_ text:String) {
        lock.withLock {
            size+=text.utf8.count
            guard failure==nil else{return}
            do {
                if size<=Self.block {memory.append(contentsOf:text.utf8);return}
                if file==nil {
                    let url=FileManager.default.temporaryDirectory.appendingPathComponent("Lightpress-log-"+UUID().uuidString)
                    let handle=try Self.create(url)
                    // Unlink the transcript to keep local paths private while its descriptor stays open
                    try FileManager.default.removeItem(at:url)
                    try handle.write(contentsOf:memory)
                    file=handle;memory=Data()
                }
                try file?.write(contentsOf:Data(text.utf8))
            }catch{failure=error}
        }
    }
    func write(to url:URL)throws {
        let (source,limit,buffer)=try lock.withLock {
            if let failure {throw WorkError("The full log could not be retained. "+failureDetail(failure))}
            return (file,size,memory)
        }
        guard let source else{try buffer.write(to:url,options:.atomic);return}
        let temporary=url.deletingLastPathComponent().appendingPathComponent(".Lightpress-log-"+UUID().uuidString)
        let destination=try Self.create(temporary)
        defer{try? FileManager.default.removeItem(at:temporary)}
        var offset=0
        while offset<limit {
            var block=Data(count:min(Self.block,limit-offset))
            let read=block.withUnsafeMutableBytes { bytes in
                pread(source.fileDescriptor,bytes.baseAddress,bytes.count,off_t(offset))
            }
            if read<0 && errno==EINTR {continue}
            guard read>0 else{throw POSIXError(.EIO)}
            try destination.write(contentsOf:block.prefix(read))
            offset+=read
        }
        try destination.close()
        guard rename(temporary.path,url.path)==0 else{throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)}
    }
}

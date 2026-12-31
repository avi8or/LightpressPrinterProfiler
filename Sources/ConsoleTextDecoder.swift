import Foundation

struct ConsoleLineBreaks {
    private var endedWithCR=false

    mutating func normalize(_ text:String)->String {
        guard !text.isEmpty else{return ""}
        // CRLF can span reads, and a combining mark can hide a line break from nonliteral matching
        let joined=endedWithCR && text.utf8.first==10 ? String(text.dropFirst()):text
        endedWithCR=text.utf8.last==13
        return joined.replacingOccurrences(of:"\r\n",with:"\n",options:.literal)
            .replacingOccurrences(of:"\r",with:"\n",options:.literal)
    }
}

struct ConsoleTextDecoder {
    private var pending=Data()

    mutating func append(_ data:Data,final:Bool=false)->String {
        var bytes=pending
        bytes.append(data)
        pending.removeAll(keepingCapacity:true)
        // Keep a possible UTF-8 prefix across reads so malformed input decodes as it would in the full log
        if !final,let start=bytes.suffix(3).lastIndex(where:{($0 & 0xC0) != 0x80}) {
            let size:Int
            switch bytes[start] {
            case 0xC2...0xDF:size=2
            case 0xE0...0xEF:size=3
            case 0xF0...0xF4:size=4
            default:size=1
            }
            if bytes.endIndex-start<size {
                pending=Data(bytes[start...])
                bytes.removeSubrange(start...)
            }
        }
        return String(decoding:bytes,as:UTF8.self)
    }
}

import Foundation

/// Workers may complete between updates to the main window
final class TaskJournal {
    enum Kind {case action,layoutPreview,background}
    enum State {case active,finished,failed,canceled}
    struct View {
        let phase:String,line:String,tail:String,state:State,revision:Int,bytes:Int,incomplete:Bool,finishedAt:UInt64
        let displayEnd:Int
        var active:Bool {state == .active}
        func edit(after previousEnd:Int?,storedLength:Int)->TailEdit {
            let string=tail as NSString
            let retained=previousEnd.map{max(0,string.length-(displayEnd-$0))} ?? 0
            return TailEdit(removed:storedLength-retained,appended:string.substring(from:retained))
        }
    }
    struct TailEdit {
        let removed:Int,appended:String
        func apply(to text:NSMutableAttributedString,selection:[NSRange],attributes:[NSAttributedString.Key:Any])->[NSRange] {
            guard removed>0 || !appended.isEmpty else{return selection}
            text.beginEditing()
            if removed>0 {text.deleteCharacters(in:NSRange(location:0,length:removed))}
            if !appended.isEmpty {text.append(NSAttributedString(string:appended,attributes:attributes))}
            text.endEditing()
            guard removed>0 else{return selection}
            let surviving=selection.compactMap { range -> NSRange? in
                guard NSMaxRange(range)>removed else{return nil}
                let start=max(range.location,removed)
                return NSRange(location:start-removed,length:NSMaxRange(range)-start)
            }
            return surviving.isEmpty ? [NSRange(location:0,length:0)]:surviving
        }
    }
    let name:String
    let start=Date()
    fileprivate let startedAt=DispatchTime.now().uptimeNanoseconds
    let kind:Kind
    let cancellation:Progress?
    private let lock=NSLock()
    private var status=State.active,finishedAt:UInt64=0
    private var stage:String
    private let full=ConsoleTranscript()
    private var last="",pending="",tail=""
    private var version=0,displayEnd=0
    private var breaks=ConsoleLineBreaks()
    static let displayLimit=32768
    private func updateTail(_ text:String) {
        // Identical tails can occupy different UTF-16 ranges in TextKit
        displayEnd+=text.utf16.count
        tail+=text
        if tail.utf8.count>Self.displayLimit {
            tail=String(decoding:tail.utf8.suffix(Self.displayLimit).drop(while:{($0&0xc0)==0x80}),as:UTF8.self)
        }
    }

    init(_ name:String,kind:Kind = .action,cancellation:Progress?=nil) {
        self.name=name;stage=name
        self.kind=kind;self.cancellation=cancellation
    }
    func append(_ text:String) {
        guard !text.isEmpty else{return}
        lock.withLock {
            guard status == .active else{return}
            full.append(text)
            let display=breaks.normalize(text)
            updateTail(display)
            let lines=(pending+display).components(separatedBy:"\n")
            pending=String((lines.last ?? "").suffix(512))
            if let message=lines.last(where:{!$0.trimmingCharacters(in:.whitespaces).isEmpty}) {
                last=String(message.trimmingCharacters(in:.whitespaces).suffix(512))
            }
            version+=1
        }
    }
    func phase(_ note:String) {
        lock.withLock {
            guard status == .active,stage != note else{return}
            stage=note;pending="";last="";version+=1;breaks=ConsoleLineBreaks()
            let label="\n"+note+"\n"
            full.append(label);updateTail(label)
        }
    }
    func finish(_ note:String,failed:Bool=false,canceled:Bool=false) {
        lock.withLock {
            guard status == .active else{return}
            status=canceled ? .canceled:(failed ? .failed:.finished)
            stage=note;pending="";last="";version+=1
            let end="\n"+note+"\n"
            full.append(end);updateTail(end)
            finishedAt=DispatchTime.now().uptimeNanoseconds
        }
    }
    func view()->View {
        lock.withLock{View(phase:stage,line:last,tail:tail,state:status,revision:version,bytes:full.count,incomplete:full.incomplete,finishedAt:finishedAt,displayEnd:displayEnd)}
    }
    func saveLog(to url:URL)throws {try full.write(to:url)}
}

struct TaskHistory {
    private(set) var jobs=[TaskJournal]()
    func selected(_ pinned:TaskJournal?)->TaskJournal? {
        if let pinned,pinned.kind != .layoutPreview || jobs.contains(where:{$0===pinned}) {return pinned}
        return current
    }
    func choices(including pinned:TaskJournal?)->[TaskJournal] {
        guard let pinned,pinned.kind != .layoutPreview,!jobs.contains(where:{$0===pinned}) else{return jobs}
        return jobs+[pinned]
    }
    var current:TaskJournal? {
        for kind in [TaskJournal.Kind.action,.layoutPreview,.background] {
            if let active=jobs.first(where:{$0.kind==kind && $0.view().active}) {return active}
        }
        let result=jobs.filter{$0.kind == .action || $0.view().state == .failed}
            .max{$0.view().finishedAt<$1.view().finishedAt}
        // A preview that overlaps an export can finish last and hide the export result
        if let preview=jobs.first(where:{$0.kind == .layoutPreview && $0.view().state == .finished}) {
            guard let result else{return preview}
            let last=result.view()
            if last.state == .finished,preview.startedAt>last.finishedAt {return preview}
        }
        return result ?? jobs.first
    }
    mutating func add(_ job:TaskJournal) {
        if job.kind == .layoutPreview {
            for old in jobs where old.kind == .layoutPreview {old.finish("Preview replaced",canceled:true)}
            jobs.removeAll{$0.kind == .layoutPreview}
        }
        jobs.insert(job,at:0)
        trim()
    }
    mutating func trim() {
        // A long export may finish after every automatic check that started during it
        let completed=jobs.compactMap { job -> (TaskJournal,TaskJournal.View)? in
            let view=job.view()
            return view.active || job.kind == .layoutPreview ? nil:(job,view)
        }.sorted{$0.1.finishedAt>$1.1.finishedAt}
        guard let recent=completed.first(where:{$0.0.kind == .action}) ?? completed.first else{return}
        var count=1,bytes=recent.1.bytes
        for (job,view) in completed where job !== recent.0 {
            if count<12 && bytes+view.bytes<=8*1024*1024 {
                bytes+=view.bytes;count+=1
            }else{jobs.removeAll{$0===job}}
        }
    }
}

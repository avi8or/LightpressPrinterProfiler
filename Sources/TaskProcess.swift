import Foundation

enum TaskProcess {
    private final class Stream {
        let pipe=Pipe()
        // Keep printtarg geometry and recent diagnostics in memory while the callback receives the entire stream
        private let edge=256*1024
        private var head=Data(),tail=Data(),trimmed=false
        var summary:String {
            if !trimmed {return String(decoding:head+tail,as:UTF8.self)}
            let start=head.lastIndex{ $0==10 || $0==13 }.map{head[...$0]} ?? Data()
            let end=tail.firstIndex{ $0==10 || $0==13 }.map{tail[$0...]} ?? Data()
            return String(decoding:start,as:UTF8.self)+"\n…\n"+String(decoding:end,as:UTF8.self)
        }
        private func retain(_ bytes:Data) {
            let n=min(edge-head.count,bytes.count)
            head.append(bytes.prefix(n))
            tail.append(bytes.dropFirst(n))
            if tail.count>2*edge {
                tail=Data(tail.suffix(edge));trimmed=true
            }
        }
        func read(_ receive:((String)->Void)?) {
            var decoder=ConsoleTextDecoder()
            while true {
                let data=pipe.fileHandleForReading.availableData
                retain(data)
                if let receive {
                    let text=decoder.append(data,final:data.isEmpty)
                    if !text.isEmpty {receive(text)}
                }
                if data.isEmpty {return}
            }
        }
    }

    // Parsing xicclu rows requires stdout free of diagnostic text from stderr
    static func capture(_ task:Process,progress:Progress?,output:((String)->Void)?,
                        diagnostics:((String)->Void)?=nil)throws->(output:String,diagnostics:String) {
        guard progress?.isCancelled != true else{throw CancellationError()}
        let stream=Stream(),errors=diagnostics==nil ? nil:Stream()
        task.standardOutput=stream.pipe
        task.standardError=(errors ?? stream).pipe
        try ArgyllFailure.start(task)
        // Assigning cancellationHandler would replace a sibling process’s handler
        let observation=progress?.observe(\.isCancelled,options:[.initial,.new]){[weak task] state,_ in
            guard state.isCancelled,let task,task.isRunning,task.processIdentifier>0 else{return}
            let id=task.processIdentifier
            kill(id,SIGTERM)
            DispatchQueue.global().asyncAfter(deadline:.now()+2){[weak task] in
                guard let task,task.isRunning,task.processIdentifier==id else{return}
                kill(id,SIGKILL)
            }
        }
        defer{observation?.invalidate()}
        let readers=DispatchGroup()
        if let errors {
            DispatchQueue.global(qos:.userInitiated).async(group:readers){errors.read(diagnostics)}
        }
        stream.read(output)
        readers.wait()
        task.waitUntilExit()
        if progress?.isCancelled==true {throw CancellationError()}
        return (stream.summary,errors?.summary ?? "")
    }
}

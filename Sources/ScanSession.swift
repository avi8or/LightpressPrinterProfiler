import Foundation
import Darwin

enum RowMark:Equatable {case unread,read,kept,failed}

struct ScanProgress {
    enum Waiting:Equatable {
        case working
        case calibration(whiteReference:Bool),calibrated
        case scan
        case read
        case key
        case unread(location:String)
        case unknown(String)
        case finished
    }
    enum Tone:Equatable {case accent,success,warning,danger}
    struct Display:Equatable {
        var tone=Tone.accent,letter="",title="",hint="",key="",useAnyway=false
    }

    let rows:[String],patches:[String:Int],starts:[String:String]
    var policy:ScanRetryPolicy
    private var priorCounts:[String:Int]
    private var locationRows=[String:String](),observed=Set<String>()
    private var patchLocation:String?,repeated=false,supportsReverse=false
    private var calibrationInstruction:String?,instrumentButton=false
    private(set) var marks:[String:RowMark]
    private(set) var current:String?
    private(set) var waiting=Waiting.working
    private(set) var problem:ScanProblem?
    private(set) var badPatch=[String:Int]()
    private(set) var allRead=false
    /// Tracks readings available to save even when the chart has no mapped rows
    private(set) var holdsReadings=false
    private var offersUseAnyway=false,attempt:(Int,Int)?,exhausted=0,note:String?
    private var retries=ScanRetries(),keeping=false,finishing=false,atMenu=false
    private var queued:UInt8?
    private var skipping:(from:String,sent:Bool)?
    private var travel:(to:String,key:UInt8,left:Int)?

    init(rows:[String],patches:[String:Int],starts:[String:String]=[:],priorCounts:[String:Int]=[:],policy:ScanRetryPolicy) {
        self.rows=rows;self.patches=patches;self.starts=starts;self.policy=policy
        self.priorCounts=priorCounts
        marks=Dictionary(uniqueKeysWithValues:rows.map{row in
            let read=priorCounts[row] ?? 0
            return (row,read>0 && read==patches[row] ? RowMark.read:.unread)
        })
    }

    mutating func configure(chart:ScanChart,prior:WorkTable?,supportsReverse:Bool) {
        self.supportsReverse=supportsReverse
        for row in chart.rows {
            for location in row.locations.compactMap({$0}) {locationRows[location]=row.name}
        }
        if let prior,let column=prior.fields.firstIndex(of:"SAMPLE_LOC") {observed=Set(prior.rows.map{$0[column]})}
    }
    private func done(_ row:String)->Bool {marks[row] == .read || marks[row] == .kept}
    var unreadRows:Int {rows.filter{!done($0)}.count}
    var patchesRead:Int {completion?.count ?? rows.reduce(0){$0+((done($1) ? patches[$1]:priorCounts[$1]) ?? 0)}}
    var patchTotal:Int {rows.reduce(0){$0+(patches[$1] ?? 0)}}
    // Without a row map, only chartread can signal completion
    var unfinished:Bool {rows.isEmpty ? !allRead:unreadRows>0}
    var unreadTitle:String {rows.isEmpty ? "Finish with rows unread?":"Finish with "+rowCount(unreadRows)+" unread?"}
    var answersKey:Bool {if case .calibration=waiting {return !instrumentButton};return waiting == .key}
    var atStripMenu:Bool {atMenu && patchLocation==nil}
    var atPatchMenu:Bool {atMenu && patchLocation != nil}
    var canFinish:Bool {!finishing && (atPatchMenu || takesCommands)}
    var canSave:Bool {canFinish && holdsReadings}
    var saveTitle:String {unfinished ? "Save Partial…":"Finish"}
    var takesCommands:Bool {!finishing && patchLocation==nil && current != nil && travel==nil && [.scan,.key,.read].contains(waiting)}
    enum Pause {
        case save,stop,wait,manual
        var command:String {
            switch self {
            case .save:return "Save and Continue"
            case .stop:return "Stop Empty Scan and Continue"
            case .wait:return "Wait and Continue"
            case .manual:return "Return to Console"
            }
        }
    }
    var pause:Pause {
        if case .unknown=waiting {return .manual}
        if canFinish {return holdsReadings ? .save:.stop}
        if case .calibration=waiting,!holdsReadings,current==nil {return .stop}
        return .wait
    }
    var firstUnread:String? {if case .unread(let location)=waiting,!location.isEmpty{return location};return nil}
    var focus:String? {travel?.to ?? current}
    var fraction:Double {patchTotal>0 ? Double(patchesRead)/Double(patchTotal):0}

    mutating func apply(_ event:ScanEvent)->[UInt8] {
        if event != .awaiting {atMenu=false}
        switch event {
        case .calibrate(let whiteReference,let detail,let button):
            calibrationInstruction=detail;instrumentButton=button
            waiting = .calibration(whiteReference:whiteReference);problem=nil
        case .calibrated:
            waiting = .calibrated
        case .ready(let row,let all,let again):
            patchLocation=nil;repeated=again
            // Use Anyway can advance directly to the next prompt without Strip read OK
            if keeping,let was=current,was != row || all {
                holdsReadings=true;problem=nil;attempt=nil;note=nil;retries.stripRead()
                if marks[was] != nil {marks[was] = .kept;badPatch[was]=nil}
            }
            keeping=false
            if row != current {problem=nil;attempt=nil}
            if travel?.to==row {travel=nil}
            if let skip=skipping,skip.sent {
                // Next unread can return the same row. Never overwrite a Finish queued in the meantime.
                skipping=nil
                if skip.from==row,rows.count>1,queued==nil,travel==nil {queued=102}
            }
            // In strip mode chartread tests only the first patch of each row for completion
            current=row;allRead=rows.isEmpty ? all:unreadRows==0;waiting = .scan
        case .patch(let location,let all,let again):
            patchLocation=location;repeated=again;current=locationRows[location]
            allRead=rows.isEmpty ? all:unreadRows==0
            waiting = .scan;problem=nil;attempt=nil
        case .patchRead:
            holdsReadings=true;waiting = .read;problem=nil;attempt=nil;retries.stripRead()
            if let place=patchLocation,let row=locationRows[place],observed.insert(place).inserted {
                priorCounts[row,default:0]+=1
                if priorCounts[row]==patches[row] {marks[row] = .read}
            }
        case .awaiting:
            atMenu=true
            if let key=queued {queued=nil;return sendMenu(key)}
            if let moving=travel {
                // Bound navigation to one circuit if chartread uses a different row order
                guard moving.left>0 else{travel=nil;return []}
                travel?.left-=1;return sendMenu(moving.key)
            }
        case .read(let reversed):
            if let row=current {marks[row]=keeping ? .kept:.read;badPatch[row]=nil}
            holdsReadings=true;keeping=false;problem=nil;attempt=nil;retries.stripRead();waiting = .read
            note=reversed ? "Row \(current ?? "") read in reverse.":nil
        case .problem(let found,let useAnyway):
            // Use Anyway leaves a second warning for manual review unless a command is queued
            let kept=keeping
            problem=found;offersUseAnyway=useAnyway;keeping=false;note=nil
            let row=current ?? ""
            if !done(row),marks[row] != nil {
                switch found {
                case .misread,.wrongStrip,.unexpected:marks[row] = .failed;badPatch[row]=found.patch
                default:break
                }
            }
            if queued != nil || travel != nil {attempt=nil;waiting = .working;return [32]}
            if !kept,let automatic=retries.automatic(found,strip:row,policy:policy) {attempt=automatic;waiting = .working;return [32]}
            attempt=nil;exhausted=policy.attempts(for:found);waiting = .key
        case .confirmUnread(let location):
            if finishing {waiting = .working;return [121]}
            waiting = .unread(location:location)
        case .unknownPrompt(let words):
            waiting = .unknown(words)
        }
        return []
    }

    private mutating func sendMenu(_ key:UInt8)->[UInt8] {
        if key==110,skipping != nil {skipping?.sent=true}
        atMenu=false;return [key]
    }
    private mutating func menu(_ key:UInt8)->[UInt8] {
        if atMenu {return sendMenu(key)}
        queued=key
        // Dismiss the retry question before sending a menu command
        if waiting == .key {waiting = .working;return [32]}
        return []
    }

    /// A space at the strip menu would trigger a measurement
    mutating func anyKey()->[UInt8] {
        if atPatchMenu {waiting = .working;return sendMenu(32)}
        guard answersKey else{return []}
        waiting = .working;return [32]
    }
    mutating func useAnyway()->[UInt8] {
        guard waiting == .key,offersUseAnyway else{return []}
        keeping=true;waiting = .working;return [13]
    }
    mutating func skipRow()->[UInt8] {
        guard takesCommands,let row=current else{return []}
        let retained=done(row) || (priorCounts[row] ?? 0)>0
        if !done(row) {marks[row] = .failed}
        problem=nil;attempt=nil;skipping=(row,false)
        note=retained ? "Row \(row) skipped. Existing readings kept.":"Row \(row) skipped. Unread rows come back."
        return menu(110)
    }
    /// Raw values are chartread’s single-byte navigation keys
    enum Move:UInt8 {case previous=98,next=102,nextUnread=110}
    private func destination(_ move:Move)->String? {
        guard takesCommands,rows.count>1,let at=current.flatMap(rows.firstIndex(of:)) else{return nil}
        switch move {
        case .previous:return rows[(at+rows.count-1)%rows.count]
        case .next:return rows[(at+1)%rows.count]
        case .nextUnread:
            for offset in 1..<rows.count {
                let row=rows[(at+offset)%rows.count]
                if !done(row) {return row}
            }
            return nil
        }
    }
    func canMove(_ move:Move)->Bool {destination(move) != nil}
    mutating func move(_ move:Move)->[UInt8] {
        guard let row=destination(move) else{return []}
        if move == .nextUnread,rows.contains(where:{!done($0) && (priorCounts[$0] ?? 0)>0}) {return go(to:row)}
        problem=nil;attempt=nil;note=nil
        return menu(move.rawValue)
    }
    mutating func go(to row:String)->[UInt8] {
        guard takesCommands,row != current,let from=current.flatMap(rows.firstIndex(of:)),let to=rows.firstIndex(of:row) else{return []}
        let forward=(to-from+rows.count)%rows.count
        problem=nil;attempt=nil;note=nil
        travel=(row,forward*2<=rows.count ? 102:98,rows.count)
        if atMenu {travel?.left-=1;return sendMenu(travel!.key)}
        if waiting == .key {waiting = .working;return [32]}
        return []
    }
    /// Authorizes saving even when chartread reports unread patches
    mutating func finish()->[UInt8] {
        guard canFinish else{return []}
        finishing=true;return menu(100)
    }
    mutating func answerUnread(_ save:Bool)->[UInt8] {
        guard case .unread=waiting else{return []}
        waiting = .working;return [save ? 121:110]
    }
    private(set) var completion:(title:String,hint:String,success:Bool,count:Int)?
    mutating func ended(_ result:Result<AcquisitionAttempt,Error>?=nil){
        if let result {
            switch result {
            case .success(let attempt):
                let n=attempt.observations,total=attempt.expected
                switch attempt.outcome {
                case .complete,.partial:completion=("Saved \(n) of \(total) "+(total==1 ? "patch":"patches"),attempt.outcome == .partial && attempt.exitStatus==0 ? "Choose “Continue Reading” in Measure & review to read the remaining patches.":attempt.message,attempt.outcome == .complete,n)
                case .unchanged:completion=("No new readings",attempt.message,false,n)
                default:completion=("0 patches saved",attempt.message,false,0)
                }
            case .failure(let error):completion=("Could not save the reading",failureDetail(error),false,0)
            }
        }
        waiting = .finished;atMenu=false;queued=nil;travel=nil}
    mutating func resumed(){holdsReadings=true}

    var display:Display {
        let row=current ?? ""
        var shown=Display(letter:row)
        switch waiting {
        case .finished:
            shown.tone = completion?.success==true ? .success:.accent
            shown.title=completion?.title ?? "Scan ended";shown.hint=completion?.hint ?? ""
        case .calibration(let whiteReference):
            shown.letter="";shown.title="Calibrate the instrument"
            shown.hint=calibrationInstruction.map{$0+"."} ?? (whiteReference ? "Place it on its white reference.":"Follow the calibration instructions in the console.")
            if !instrumentButton {shown.key=whiteReference ? "Press Space when it is in place.":"Press Space when it is ready."}
        case .calibrated:
            shown.letter="";shown.tone = .success;shown.title="Calibrated"
        case .unknown:
            shown.tone = .warning;shown.title="The instrument needs a response"
            shown.hint="Read the prompt and respond in the console."
        case .unread:
            shown.title=unreadTitle;shown.hint=firstUnread.map{"First unread patch: "+$0} ?? ""
        case .read:
            shown.tone = .success;shown.title=patchLocation.map{"Patch "+$0+" read"} ?? (marks[row] == .kept ? "Row \(row) kept":"Row \(row) read");shown.hint=note ?? ""
        case .working,.scan,.key:
            if let travel {
                shown.letter=travel.to;shown.title="Moving to row \(travel.to)…"
            }else if let problem {
                let guidance=ScanGuidance(problem,strip:row,canKeep:waiting == .key && offersUseAnyway)
                if case .wrongStrip=problem {shown.tone = .warning} else if case .unexpected=problem {shown.tone = .warning} else {shown.tone = .danger}
                shown.title=guidance.title;shown.hint=guidance.advice
                if waiting == .key {
                    let used=["","One automatic retry failed. ","Two automatic retries failed. ","Three automatic retries failed. "]
                    shown.key=used[min(3,max(0,exhausted))]+"Press Space to try again.";shown.useAnyway=offersUseAnyway
                }else if let attempt {shown.key="Retrying automatically, attempt \(attempt.0) of \(attempt.1). Scan row \(row) again."}
                else if waiting == .scan {shown.key="Scan row \(row) again."}
            }else if let place=patchLocation {
                shown.letter=place
                shown.title=allRead ? "All patches read":repeated ? "Patch \(place) was already read":"Read patch \(place)"
                shown.hint=allRead ? "Choose “Finish” to save the reading.":"Place the instrument on this patch. Press Space to read it."
                if repeated {shown.key="Another reading replaces the previous one."}
            }else if current==nil {
                shown.title="Starting the instrument…"
            }else if allRead {
                shown.tone = .success;shown.title="All rows scanned"
                shown.hint="Choose “Finish” to save the reading, or scan a row again to replace its reading.";shown.key=note ?? ""
            }else if done(row) {
                shown.tone = .success;shown.title="Row \(row) was already scanned"
                shown.hint="Scan it again to replace its reading, or move to another row.";shown.key=note ?? ""
            }else if marks[row] == .failed,holdsReadings,(priorCounts[row] ?? 0)==0 {
                shown.tone = .warning;shown.title="Row \(row) is still unread"
                shown.hint="Skipped rows come back. Scan this row or choose “Save Partial…” to leave it unread."
            }else{
                shown.title="Scan row \(row)"
                if let count=patches[row] {
                    shown.hint=count==1 ? "1 patch":"\(count) patches"
                    if let start=starts[row] {shown.hint+=supportsReverse ? ", in either direction":", starting at "+start}
                    if repeated || (priorCounts[row] ?? 0)>0 {shown.hint+=". Read the entire row to replace the earlier readings."}
                }
                let next=rows.firstIndex(of:row).flatMap{at in (rows[(at+1)...]+rows[..<at]).first{!done($0)}}
                shown.key=note ?? next.map{"Next: row \($0)"} ?? ""
            }
        }
        return shown
    }
    func rowCount(_ count:Int)->String {count==1 ? "1 row":"\(count) rows"}
}

final class ScanSession {
    let acquisition:ChartAcquisition,task=Process()
    private let cancellation=Progress(totalUnitCount:1)
    private var stoppingEmptyScan=false
    private(set) var progress:ScanProgress
    var onOutput:((String)->Void)?
    var onChange:(()->Void)?
    private var master:FileHandle?,reader=ChartreadReader()
    /// Remains true after process exit until the main queue receives the final result
    var isRunning:Bool {master != nil}

    private(set) var checkingDevice=false
    static func resolve(_ arguments:[String],device:String,help:InstrumentPort.Help)throws->[String] {
        let port=try help.resolvedPort(device)
        var final=arguments
        if let option=final.firstIndex(of:"-c") {final[option+1]=String(port.number)}
        else {final.insert(contentsOf:["-c",String(port.number)],at:1)}
        return final
    }

    init(acquisition:ChartAcquisition,progress:ScanProgress,executable:URL?=nil,device:String?=nil,complete:@escaping(Result<AcquisitionAttempt,Error>)->Void)throws {
        self.acquisition=acquisition;self.progress=progress
        if acquisition.previousSHA != nil {self.progress.resumed()}
        let chart=ScanChart(acquisition.target,pageCount:0)
        let prior=try acquisition.previousSHA==nil ? nil:WorkTable.read(acquisition.raw).first
        self.progress.configure(chart:chart,prior:prior,supportsReverse:acquisition.supportsReverse)
        task.executableURL=try acquisition.simulating?.program("chartread") ?? executable ?? argyllTool("chartread");task.currentDirectoryURL=acquisition.folder;task.arguments=acquisition.arguments
        if let simulating=acquisition.simulating {task.environment=ProcessInfo.processInfo.environment.merging(simulating.environment){_,chosen in chosen}}
        if acquisition.simulating != nil || task.executableURL?.lastPathComponent=="mock-chartread.sh" {
            let lines=chart.rows.flatMap{row in row.locations.compactMap{$0.map{row.name+"\t"+$0+"\n"}}}
            try Data(lines.joined().utf8).write(to:acquisition.folder.appendingPathComponent("session.mock-strips.tsv"),options:.atomic)
        }
        let log=try FileHandle(forWritingTo:acquisition.log);try log.seekToEnd()
        var m:Int32 = -1,s:Int32 = -1
        guard openpty(&m,&s,nil,nil,nil)==0 else {throw WorkError("Couldn’t open the chartread console. "+String(cString:strerror(errno))+". Close other instrument sessions and try again.")}
        let output=FileHandle(fileDescriptor:m,closeOnDealloc:true), terminal=FileHandle(fileDescriptor:s,closeOnDealloc:true)
        master=output;task.standardInput=terminal;task.standardOutput=terminal;task.standardError=terminal
        if let device,acquisition.simulating==nil {
            guard let executable else{throw WorkError("Choose the reader again before scanning.")}
            checkingDevice=true
            // USB ports can change while the setup sheet is open
            DispatchQueue.global(qos:.userInitiated).async {
                let resolved=Result{try Self.resolve(acquisition.arguments,device:device,help:InstrumentPort.Help(executable:executable,text:InstrumentPort.usage(at:executable)))}
                DispatchQueue.main.async {self.launch(resolved,terminal:terminal,output:output,log:log,complete:complete)}
            }
        }else{launch(.success(acquisition.arguments),terminal:terminal,output:output,log:log,complete:complete)}
    }
    private func launch(_ arguments:Result<[String],Error>,terminal:FileHandle,output:FileHandle,log:FileHandle,complete:@escaping(Result<AcquisitionAttempt,Error>)->Void) {
        checkingDevice=false
        do {
            if cancellation.isCancelled {throw WorkError("The scan was cancelled.")}
            let args=try arguments.get()
            if args != acquisition.arguments {
                try log.truncate(atOffset:0)
                try log.write(contentsOf:Data(("chartread "+args.joined(separator:" ")+"\n").utf8))
            }
            task.arguments=args
            try ArgyllFailure.start(task)
        }catch{
            let result=Result{()throws->AcquisitionAttempt in
                try log.write(contentsOf:Data(("Unable to start chartread: "+failureDetail(error)+"\n").utf8));try log.close()
                return try acquisition.finish(status:-1,cancelled:cancellation.isCancelled)
            }
            DispatchQueue.main.async{self.finished(result,complete)};return
        }
        try? terminal.close()
        // Final calibration or save output may remain buffered after process exit
        DispatchQueue.global(qos:.userInitiated).async{[self] in
            var buffer=[UInt8](repeating:0,count:8192),decoder=ConsoleTextDecoder()
            let result=Result{()->AcquisitionAttempt in
                var writeFailure:Error?
                while true{
                    let n=Darwin.read(output.fileDescriptor,&buffer,buffer.count)
                    if n<0 && errno==EINTR{continue}
                    let bytes=Data(buffer.prefix(max(0,n)))
                    if !bytes.isEmpty,writeFailure==nil {
                        do{try log.write(contentsOf:bytes)}catch{writeFailure=error}
                    }
                    let text=decoder.append(bytes,final:n<=0)
                    if !text.isEmpty {DispatchQueue.main.async{self.receive(text)}}
                    if n<=0 {break}
                }
                task.waitUntilExit()
                do{try log.write(contentsOf:Data(("\nchartread exit status \(task.terminationStatus)\n").utf8));try log.close()}
                catch{writeFailure=writeFailure ?? error}
                let attempt=try acquisition.finish(status:task.terminationStatus,cancelled:cancellation.isCancelled,signal:task.terminationReason == .uncaughtSignal)
                // chartread can save a valid TI3 after its log fails
                if let writeFailure {
                    guard attempt.usable else{throw writeFailure}
                    let note="\nThe scan log is incomplete. "+failureDetail(writeFailure)+"\n"
                    DispatchQueue.main.async{self.onOutput?(note)}
                }
                return attempt
            }
            DispatchQueue.main.async{
                self.finished(result,complete)
            }
        }
    }
    private func finished(_ result:Result<AcquisitionAttempt,Error>,_ complete:(Result<AcquisitionAttempt,Error>)->Void){
        master=nil;progress.ended(result)
        if let end=progress.completion {onOutput?("\n"+end.title+" · "+end.hint+"\n")}
        onChange?();complete(result)
    }
    private func receive(_ text:String){
        onOutput?(text)
        for event in reader.feed(text) {write(progress.apply(event))}
        onChange?()
    }
    @discardableResult private func write(_ keys:[UInt8])->Bool {
        guard !keys.isEmpty else{return true}
        guard !cancellation.isCancelled else{return false}
        do {
            guard let master,task.isRunning else{throw WorkError("The connection has closed.")}
            try master.write(contentsOf:Data(keys))
            return true
        }catch{
            onOutput?("\nCouldn’t send the command to chartread. "+failureDetail(error)+" Check the connection before resuming the scan.\n")
            return false
        }
    }
    private func act(_ change:(inout ScanProgress)->[UInt8]){
        var next=progress
        if write(change(&next)) {progress=next}
        onChange?()
    }
    func shortcut(_ code:UInt16)->Bool {
        if code==126 || code==125 {
            let step:ScanProgress.Move=code==126 ? .previous:.next
            guard progress.canMove(step) else{return false}
            move(step);return true
        }
        guard code==49,progress.answersKey || progress.atPatchMenu else{return false}
        anyKey();return true
    }
    func anyKey(){act{$0.anyKey()}}
    func useAnyway(){act{$0.useAnyway()}}
    func skipRow(){act{$0.skipRow()}}
    func finish(){act{$0.finish()}}
    func move(_ move:ScanProgress.Move){act{$0.move(move)}}
    func go(to row:String){act{$0.go(to:row)}}
    func answerUnread(_ save:Bool){act{$0.answerUnread(save)}}
    func setPolicy(_ policy:ScanRetryPolicy){progress.policy=policy}
    func send(_ text:String){write(Array(text.utf8))}
    /// Stopping can lose readings still buffered by chartread
    func stop(forEmptyHandoff:Bool=false){
        stoppingEmptyScan=forEmptyHandoff && task.isRunning && !cancellation.isCancelled &&
            acquisition.previousSHA==nil && progress.pause == .stop && progress.patchesRead==0
        if checkingDevice || task.isRunning {cancellation.cancel();if task.isRunning{task.terminate()}}
    }

    func pausedBeforeReading(_ attempt:AcquisitionAttempt)->Bool {
        // Buffered output can report a patch after the stop request
        stoppingEmptyScan && !isRunning && !progress.holdsReadings && attempt.id==acquisition.id &&
            attempt.outcome == .interrupted && attempt.observations==0 && attempt.rawSHA256==nil &&
            attempt.exitStatus==SIGTERM && task.terminationReason == .uncaughtSignal
    }
}

import Foundation

extension TaskJournal {
    func savedText(in root:URL)throws->String {
        let path=root.appendingPathComponent(UUID().uuidString+".log")
        try saveLog(to:path)
        return try String(contentsOf:path,encoding:.utf8)
    }
}

private func verifyTaskLogSelection()throws {
    let text=NSMutableAttributedString(string:""),job=TaskJournal("Live")
    var end:Int?,selection=[NSRange(location:0,length:0)]
    @discardableResult func show(_ task:TaskJournal,switching:Bool=false)throws->TaskJournal.TailEdit {
        let view=task.view(),edit=view.edit(after:switching ? nil:end,storedLength:text.length)
        selection=edit.apply(to:text,selection:selection,attributes:[:])
        end=view.displayEnd
        guard text.string.utf8.elementsEqual(view.tail.utf8),text.string.utf8.count<=TaskJournal.displayLimit,
              selection.allSatisfy({NSMaxRange($0)<=text.length}) else{throw WorkError("Task Log edits diverged from the bounded display.")}
        return edit
    }
    let zero=NSRange(location:0,length:0)
    try show(job)
    job.append("ready 😃\r");try show(job)
    let emoji=NSRange(location:6,length:2)
    selection=[emoji]
    job.append("\n")
    guard try show(job).appended.isEmpty,selection==[emoji] else{throw WorkError("Split CRLF displaced a selection.")}
    job.append("e");try show(job)
    job.append("\u{301}")
    guard try show(job).appended=="\u{301}",selection==[emoji] else{throw WorkError("A split combining character rewrote the preceding text.")}
    let limit=TaskJournal.displayLimit
    job.append("😃keep🐈"+String(repeating:"x",count:limit-12))
    try show(job)
    guard selection==[zero] else{throw WorkError("An expired selection jumped to new output.")}
    selection=[NSRange(location:0,length:4),emoji]
    job.append("x")
    guard try show(job).removed==2,selection==[NSRange(location:0,length:2),NSRange(location:4,length:2)],
          (text.string as NSString).substring(with:selection[1])=="🐈" else{
        throw WorkError("A partial UTF-8 trim moved or split the surviving selection.")
    }
    job.append(String(repeating:"x",count:limit))
    try show(job);selection=[NSRange(location:90,length:3)]
    job.append("x");job.append("x")
    guard try show(job).removed==2,selection==[NSRange(location:88,length:3)] else{throw WorkError("Identical output lost its position between updates.")}
    job.phase("Saving");job.finish("Failed ✗",failed:true)
    let final=try show(job)
    guard final.appended=="\nSaving\n\nFailed ✗\n",selection==[NSRange(location:88-final.removed,length:3)] else{
        throw WorkError("A phase or terminal message replaced the selection.")
    }
    let other=TaskJournal("Another task")
    other.append(text.string)
    try show(other,switching:true)
    guard selection==[zero] else{throw WorkError("A selection leaked to another task with the same output.")}
}

func verifyTaskJournal(in root:URL)throws {
    try verifyTaskLogSelection()
    func check(_ pass:Bool,_ message:String)throws {if !pass {throw WorkError("Task Log · "+message)}}
    let fm=FileManager.default,tool=URL(fileURLWithPath:"/bin/sh")
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    let script=root.appendingPathComponent("stream.sh")
    let input=#"""
    printf 'ready\r'
    i=0
    while [ ! -e ack ]; do
        i=$((i+1))
        [ "$i" -lt 300 ] || exit 99
        sleep 0.01
    done
    printf '\342\234'
    sleep 0.05
    printf '\223\n'
    printf 'warning\rone\rtwo' >&2
    """#
    try Data(input.utf8).write(to:script)
    let job=TaskJournal("Live check")
    var observed=false
    let log=try runLayoutTool(tool,in:root,arguments:[script.lastPathComponent]){piece in
        job.append(piece)
        if job.view().line=="ready",job.view().active,!observed {observed=fm.createFile(atPath:root.appendingPathComponent("ack").path,contents:Data())}
    }
    try check(observed && log=="ready\r✓\nwarning\rone\rtwo","stdout, stderr or Unicode reached the log too late")
    try check(try job.savedText(in:root).contains(log) && job.view().line=="two","split progress or last line lost")
    job.phase("Saving")
    let revision=job.view().revision
    job.phase("Saving")
    try check(job.view().revision==revision && job.view().phase=="Saving","a phase was duplicated")
    job.append("line\r");job.append("\nnext\n")
    try check(job.view().tail.hasSuffix("line\nnext\n"),"a carriage return across reads made an extra line")
    let large=String(repeating:"✓",count:150000)
    job.append(large)
    let live=try job.savedText(in:root)
    try check(live.hasSuffix(large) && live.utf8.count==job.view().bytes && !job.view().incomplete,"a large live transcript lost output")
    func saveLog(_ source:TaskJournal,to url:URL,duringSave:()->Void={})throws->Result<Void,Error> {
        let owner=NSObject()
        var result:Result<Void,Error>?
        TaskConsole.saveLog(source,to:url,in:owner){result=$0}
        try check(FileOperationActivity.isBusy(in:owner),"saving a task log did not hold the window open")
        duringSave()
        let until=Date().addingTimeInterval(5)
        while result==nil && Date()<until {RunLoop.current.run(until:Date().addingTimeInterval(0.005))}
        guard let result,!FileOperationActivity.isBusy(in:owner) else{throw WorkError("Task log save did not finish or release its exit hold.")}
        return result
    }
    let snapshot=root.appendingPathComponent("While running.log")
    try saveLog(job,to:snapshot){job.append("later")}.get()
    let captured=try String(contentsOf:snapshot,encoding:.utf8)
    try check((captured==live || captured==live+"later") && job.view().active && job.view().tail.hasSuffix("later"),
              "saving a running log mixed outputs or stopped the live transcript")
    job.finish("Complete")
    job.append("late");job.finish("changed",failed:true)
    let view=job.view(),finished=try job.savedText(in:root)
    try check(view.state == .finished && view.phase=="Complete" && view.tail.utf8.count<=TaskJournal.displayLimit &&
              !view.tail.contains("�") && view.bytes==finished.utf8.count && finished==live+"later\nComplete\n","full log and display bounds")
    let inputLog=root.appendingPathComponent("Large input"),savedLog=root.appendingPathComponent("Target output")
    let generated=ConsoleTranscript(),noisy=TaskJournal("Verbose process")
    let original="Test patches per row = 24\n"+String(repeating:large+"\r\n",count:3)+"final message\n"
    try Data(original.utf8).write(to:inputLog)
    let brief=try runLayoutTool(URL(fileURLWithPath:"/bin/cat"),in:root,arguments:[inputLog.lastPathComponent],record:generated,transcript:noisy.append)
    try generated.write(to:savedLog)
    try check(brief.hasPrefix("Test patches per row = 24\n") && brief.hasSuffix("final message\n") && brief.utf8.count<original.utf8.count,"lost geometry or diagnostics in the process summary")
    try check(try String(contentsOf:savedLog,encoding:.utf8)==original && noisy.savedText(in:root).contains(original),"large output was truncated in an exported target or the Task Log")
    let failure=TaskJournal("Failed check")
    let result=Result{try runLayoutTool(tool,in:root,arguments:["-c","printf 'earlier\\nError - failure\\ntrailing warning' >&2; exit 7"],transcript:failure.append)}
    guard case .failure(let error)=result else{throw WorkError("The nonzero child was accepted.")}
    try check(["sh","status 7","Error - failure","Task Log"].allSatisfy(error.localizedDescription.contains),
              "tool failure omitted the executable, status, reason or next step")
    let missing=root.appendingPathComponent("absent/printtarg")
    do{_=try runLayoutTool(missing,in:root,arguments:[]);throw WorkError("A missing executable started.")}
    catch let e as WorkError where e.message.contains(missing.path) && e.message.contains("Set Up ArgyllCMS") {}
    failure.finish(error.localizedDescription,failed:true)
    try check(failure.view().state == .failed && failure.view().tail.contains("earlier\nError - failure\ntrailing warning"),"missing failure context")
    guard case .failure=try saveLog(failure,to:root.appendingPathComponent("Missing folder/Failure.log")),
          failure.view().state == .failed,failure.view().tail.contains("Error - failure") else{
        throw WorkError("The log write error was hidden or replaced the original task failure.")
    }
    try check(try runLayoutTool(tool,in:root,arguments:["-c","exit 0"]).isEmpty,"silent tool")
    let progress=Progress(totalUnitCount:0)
    progress.isCancellable=true
    let cancel=Result{try runLayoutTool(tool,in:root,arguments:["-c","printf 'started\\n'; exec sleep 2"],progress:progress){piece in
        if piece=="started\n" {progress.requestFileCancellation()}
    }}
    guard case .failure(let canceled)=cancel,canceled is CancellationError else{throw WorkError("Canceling the active tool failed.")}
    try check((try? progress.beginPublication())==nil,"canceled work entered publication")
    let publishing=Progress(totalUnitCount:0)
    publishing.isCancellable=true;try publishing.beginPublication();publishing.requestFileCancellation()
    try check(!publishing.isCancelled && !publishing.isCancellable,"a cancellation interrupted publication")
    let workspace=NSObject(),inspector=NSObject()
    let canceledExport=TaskJournal("Export"),unrestored=TaskJournal("Collect")
    let file=root.appendingPathComponent("Proof library/profile.icc")
    for (code,help) in [(CocoaError.Code.fileReadNoSuchFile,"reconnect"),(.fileReadNoPermission,"read access"),
                        (.fileWriteNoPermission,"write access"),(.fileWriteOutOfSpace,"free up"),(.fileWriteFileExists,"another name"),
                        (.fileWriteVolumeReadOnly,"writable")] {
        let problem=CocoaError(code,userInfo:[NSFilePathErrorKey:file.path])
        let message=failureDetail(problem,at:file)
        try check(message.localizedCaseInsensitiveContains(help) && message.components(separatedBy:file.path).count==2,
                  "A file failure lost its path or recovery step. "+message)
    }
    struct Record:Decodable {struct Page:Decodable {let width:Int};let pages:[Page]}
    for (value,reason) in [("{}","missing"),("{\"width\":null}","no value"),("{\"width\":\"wide\"}","invalid")] {
        let bytes=Data(("{\"pages\":["+value+"]}").utf8)
        do{_=try JSONDecoder().decode(Record.self,from:bytes);throw WorkError("The malformed test record loaded.")}
        catch let error as DecodingError {
            let job=TaskJournal("Reading layout")
            job.phase("Opening preset");job.finishFileError(error)
            try check(["Reading layout","Opening preset","pages[0].width",reason].allSatisfy(job.view().tail.contains),
                      "The failed task lost its operation, step or field.")
        }
    }
    let stopped=TaskJournal("Copying")
    stopped.finishFileError(CocoaError(.userCancelled))
    try check(stopped.view().state == .canceled,"macOS cancellation was reported as a failure")
    var failures=[String]()
    canceledExport.finishFileError(FileOperationCancelled()){failures.append($0.localizedDescription)}
    unrestored.finishFileError(WorkError("A temporary stage remains.")){failures.append($0.localizedDescription)}
    try check(canceledExport.view().state == .canceled && unrestored.view().state == .failed &&
              failures==["A temporary stage remains."],"file cancellation raised an alert or a recovery failure was hidden")
    let first=FileOperationActivity.begin(in:workspace),second=FileOperationActivity.begin(in:workspace)
    let separate=FileOperationActivity.begin(in:inspector)
    first();first()
    try check(FileOperationActivity.isBusy(in:workspace) && FileOperationActivity.isBusy(),
              "finishing one file task released a sibling’s exit hold")
    second()
    try check(!FileOperationActivity.isBusy(in:workspace) && FileOperationActivity.isBusy(in:inspector) &&
              FileOperationActivity.isBusy(),"an inspector save did not hold app quit independently")
    separate()
    try check(!FileOperationActivity.isBusy(),"exit stayed blocked after the last file task")
    let package=TaskJournal("Build"),aborted=TaskJournal("Canceled build"),rejected=TaskJournal("Failed build")
    let saving=CandidateBuildRun(journal:package),closing=CandidateBuildRun(journal:aborted),invalid=CandidateBuildRun(journal:rejected)
    saving.onTranscript?("colprof output\n");saving.report("Verifying saved profile")
    closing.cancel();closing.finish(.failure(CancellationError()))
    invalid.finish(.failure(WorkError("Copy failed")))
    try check(package.view().active && package.view().phase=="Verifying saved profile" &&
              package.view().tail.contains("colprof output") && aborted.view().state == .canceled &&
              rejected.view().state == .failed && rejected.view().phase=="Copy failed",
              "a build lost its log or completed before package registration")
    saving.finish(.success(()))
    try check(package.view().state == .finished && package.view().phase=="Printer profile saved",
              "the registered build log did not finish")
    func completedBuild(_ output:String,_ result:Result<Void,Error>)throws->TaskJournal.View {
        let job=TaskJournal("Build"),run=CandidateBuildRun(journal:job),task=Process()
        task.executableURL=tool
        task.arguments=["-c",output]
        try run.capture(task)
        try check(task.terminationStatus==0 && job.view().active,"tool exit skipped profile registration")
        run.report("Saving the library record")
        run.finish(result)
        return job.view()
    }
    let warning="Gamut mapping is non-monotonic - may not be very smooth !"
    let verbose=try completedBuild("printf '***Warn'; sleep 0.05; printf 'ing: \(warning)\\r%40000s\\nDone\\n' '' >&2",.success(()))
    try check(verbose.state == .finished && verbose.phase.contains("saved with warning") &&
              verbose.phase.contains(warning) && verbose.tail.contains(warning),
              "later progress buried the gamut warning after a successful save")
    let diagnostic="calc_ocent failed to return in-gamut focal point!"
    try check(try completedBuild("printf '\(diagnostic)'",.success(())).phase.contains(diagnostic),
              "an unterminated gamut diagnostic disappeared")
    try check(try completedBuild("printf 'Input: Warning: Photo.ti3\\n'",.success(())).phase=="Printer profile saved",
              "a filename was mistaken for a warning")
    let interrupted=try completedBuild("printf 'Warning: test\\n'",.failure(CancellationError()))
    let unsaved=try completedBuild("printf 'Warning: test\\n'",.failure(WorkError("Copy failed")))
    try check(interrupted.state == .canceled && unsaved.state == .failed && unsaved.phase=="Copy failed",
              "a profile warning took precedence over cancellation or failed registration")
    print("Verified profile warnings survive later output and preserve registration, cancellation and failure states.")
    let loose=try OpenWork.open([script]),copy=Progress(totalUnitCount:1)
    let kept=root.appendingPathComponent("Saved.lightpresswork"),stage=root.appendingPathComponent(".copy")
    let keepLog=TaskJournal("Saving files",cancellation:copy)
    try loose.keep(to:kept,staging:stage,progress:copy,job:keepLog,publishing:true)
    copy.requestFileCancellation()
    try check(!copy.isCancellable && !copy.isCancelled && keepLog.view().active &&
              keepLog.view().tail.contains("1 of 1") && keepLog.view().phase=="Saving the library record" &&
              (try OpenWork.package(kept)).record.files.count==1,
              "copy progress, the publication boundary or registration hold was lost")
    let registration=Progress(totalUnitCount:0)
    registration.isCancellable=false
    _=try OpenWork.package(kept,journal:keepLog,progress:registration)
    registration.requestFileCancellation()
    try check(!registration.isCancelled && registration.totalUnitCount==1 && registration.completedUnitCount==1 &&
              keepLog.view().active && keepLog.view().phase=="Checking saved file 1 of 1",
              "noncancelable file registration lost its count or completed the parent task early")
    let nested=Progress(totalUnitCount:1)
    try loose.keep(to:root.appendingPathComponent("Staged.lightpresswork"),staging:stage,progress:nested)
    nested.requestFileCancellation()
    try check(nested.isCancelled,"staging a package disabled cancel for its parent transfer")
    let diagnostics=TaskJournal("Lookup"),lookup=Process(),ack=root.appendingPathComponent("lookup-ack")
    lookup.executableURL=tool;lookup.currentDirectoryURL=root
    lookup.arguments=["-c",#"printf 'loaded' >&2; i=0; while [ ! -e lookup-ack ]; do i=$((i+1)); [ "$i" -lt 300 ] || exit 99; sleep 0.01; done; printf '0 0 0 [RGB]\n'; printf ' done\n' >&2"#]
    let split=try TaskProcess.capture(lookup,progress:nil,output:nil,diagnostics:{text in
        diagnostics.append(text)
        if diagnostics.view().line=="loaded" {fm.createFile(atPath:ack.path,contents:Data())}
    })
    try check(lookup.terminationStatus==0 && split.output=="0 0 0 [RGB]\n" && split.diagnostics=="loaded done\n" &&
              diagnostics.view().tail==split.diagnostics,"lookup data escaped to the console or stderr arrived after exit")
    let shared=Progress(totalUnitCount:2),ready=DispatchSemaphore(value:0),done=DispatchGroup()
    let independent=TaskJournal("Other operation",cancellation:Progress(totalUnitCount:0)),unrelated=DispatchGroup()
    DispatchQueue.global(qos:.userInitiated).async(group:unrelated) {
        do {
            _=try runLayoutTool(tool,in:root,arguments:["-c","printf 'other\\n'; exec sleep 3"],progress:independent.cancellation){text in
                if text=="other\n" {ready.signal()}
            }
            independent.finish("Finished")
        }catch {independent.finish(error.localizedDescription,failed:true)}
    }
    let runs=[TaskJournal("Left"),TaskJournal("Right")]
    for run in runs {
        DispatchQueue.global(qos:.userInitiated).async(group:done) {
            do {
                _=try runLayoutTool(tool,in:root,arguments:["-c","trap '' TERM; printf 'running\\n'; exec sleep 8"],progress:shared){text in
                    if text=="running\n" {ready.signal()}
                }
                run.finish("Exited unexpectedly",failed:true)
            }catch is CancellationError {run.finish("Canceled",canceled:true)}
            catch {run.finish(error.localizedDescription,failed:true)}
        }
    }
    let started=(0..<3).allSatisfy{_ in ready.wait(timeout:.now()+4) == .success}
    shared.requestFileCancellation()
    try check(started && done.wait(timeout:.now()+5) == .success && runs.allSatisfy{$0.view().state == .canceled},
              "group cancellation left an active child that ignored termination")
    try check(unrelated.wait(timeout:.now()+4) == .success && independent.view().state == .finished,
              "group cancellation interrupted an unrelated child")
    var tasks=TaskHistory()
    let output=TaskJournal("Export")
    tasks.add(output)
    for index in 1...18 {
        let old=TaskJournal(String(index))
        tasks.add(old);old.finish("Done")
        tasks.add(TaskJournal("Preview \(index)",kind:.layoutPreview))
    }
    tasks.trim()
    try check(tasks.current===output && tasks.jobs.count==14,"previews displaced an export or history grew unbounded")
    output.finish("Ready")
    try check(tasks.current?.kind == .layoutPreview,"a running preview disappeared")
    tasks.current?.finish("Done")
    try check(tasks.current===output,"an overlapping preview hid the export that finished during it")
    let revised=TaskJournal("Checking target layout",kind:.layoutPreview)
    tasks.add(revised);revised.append("printtarg output\n");revised.finish("Target preview ready")
    try check(tasks.current===revised && tasks.selected(nil)===revised && tasks.selected(output)===output,
              "a later layout check lost its output or displaced a pinned action")
    let superseded=TaskJournal("Preview",kind:.layoutPreview)
    tasks.add(superseded);superseded.finish("Preview replaced",canceled:true)
    try check(tasks.current===output,"a canceled preview hid the previous result")
    for failed in [false,true] {
        var protected=TaskHistory()
        let interrupted=TaskJournal("Generating target")
        protected.add(interrupted)
        interrupted.finish(failed ? "printtarg error":"Generation canceled",failed:failed,canceled:!failed)
        let preview=TaskJournal("Preview",kind:.layoutPreview)
        protected.add(preview);preview.finish("Target preview ready")
        try check(protected.current===interrupted && protected.selected(preview)===preview,
                  "an automatic preview hid a failed or canceled task or prevented manual preview selection")
    }
    let fitA=TaskJournal("Profile A",kind:.background),fitB=TaskJournal("Profile B",kind:.background)
    tasks.add(fitA);tasks.add(fitB)
    let layout=TaskJournal("Layout",kind:.layoutPreview)
    tasks.add(layout)
    let current=TaskJournal("New layout",kind:.layoutPreview)
    tasks.add(current)
    fitA.append("A output");fitB.append("B output")
    try check(layout.view().state == .canceled && !tasks.jobs.contains(where:{$0===layout}) &&
              tasks.current===current && fitA.view().line=="A output" && fitB.view().line=="B output" &&
              tasks.jobs.contains(where:{$0===fitA}) && tasks.jobs.contains(where:{$0===fitB}),
              "another preview replaced a stored profile’s conversion")
    let user=TaskJournal("Generate")
    tasks.add(user);tasks.add(TaskJournal("Profile C",kind:.background))
    try check(tasks.current===user,"an automatic fit displaced the running user task")
    try check(tasks.selected(fitA)===fitA && tasks.selected(nil)===user && tasks.selected(layout)===user,
              "opening a sheet log showed another operation or an expired preview")
    fitA.finish("Profile checked")
    try check(tasks.selected(fitA)===fitA && tasks.current===user,"a completed sheet log lost its selection")
    for count in [1,12] {
        var history=TaskHistory()
        let generation=TaskJournal("Generate targets")
        history.add(generation)
        if count==1 {generation.append(String(repeating:"abc\n",count:2_100_000))}
        for _ in 0..<count {
            let check=TaskJournal("Automatic check",kind:.background)
            history.add(check);check.finish("Checked")
        }
        generation.finish("printtarg failed",failed:true)
        history.trim()
        try check(history.jobs.contains(where:{$0===generation}) && history.current===generation && history.jobs.count<=12,
                  "automatic checks displaced a generation failure at the history limit")
        for _ in 0..<13 {
            let another=TaskJournal("New export")
            history.add(another);another.finish("Saved")
        }
        history.trim()
        let menu=history.choices(including:generation)
        try check(!history.jobs.contains(where:{$0===generation}) && history.selected(generation)===generation &&
                  menu.contains(where:{$0===generation}) && menu.count==history.jobs.count+1 && history.selected(nil)===history.current &&
                  generation.view().tail.hasSuffix("printtarg failed\n"),"a failure alert or pinned log showed a different task")
    }
    print("Verified live output, UTF-8, split diagnostics, carriage returns, independent profile logs, bounded display, retained failed exports, failure and silent runs, grouped cancellation, publication and exit holds.")
}

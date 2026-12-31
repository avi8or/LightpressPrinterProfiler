import AppKit
import ColorSync
import ImageIO
import UniformTypeIdentifiers

private func acquisitionCheck(_ condition:Bool,_ reason:String)throws {
    if !condition{throw WorkError("Acquisition verification failed · "+reason)}
}

/// Combines i1Pro 3 Plus scan excerpts with synthetic warnings for parser tests
func verifyChartreadReader()throws {
    func check(_ ok:Bool,_ detail:String)throws{if !ok{throw WorkError("Scan reader verification: "+detail)}}
    let menu="Press 'f' to move forward, 'b' to move back, 'n' for next unread,\r\n 'd' when done, Esc or 'q' to quit without saving.\r\nTrigger instrument switch or any other key to start:"
    let session="Serial Number:     0001234\r\n\r\nPlace the instrument on its reflective white reference S/N 0001234,\r\n and then hit any key to continue,\r\n or hit Esc or Q to abort: \r\nCalibration complete\r\n\r\nReady to read strip pass AC\r\n"+menu
        + "\r\nStrip read failed due to misread (Reading is too short)\r\nHit Esc to give up, any other key to retry:\r\nReady to read strip pass AC\r\n"+menu
        + "\r\n Strip read OK (Strip read in reverse direction)\r\nReady to read strip pass AD\r\n"+menu
        + "\r\n(Warning) Seem to have read strip pass AF rather than AD!\r\nHit Return to use it anyway, any other key to retry, Esc or 'q' to give up:\r\nReady to read strip pass AD\r\n"+menu
        + "\r\nThere is at least one patch with an very unexpected response! (DeltaE 23.400000)\r\nHit Return to use it anyway, any other key to retry, Esc or 'q' to give up:\r\n"
        + "Ready to read strip pass AD (!! ALL ROWS READ !!)\r\n"+menu
    let expected:[ScanEvent]=[.calibrate(whiteReference:true,instruction:"Place the instrument on its reflective white reference S/N 0001234"),.calibrated,.ready(strip:"AC",allRead:false),.awaiting,.problem(.misread(reason:"Reading is too short"),useAnyway:false),
        .ready(strip:"AC",allRead:false),.awaiting,.read(reversed:true),.ready(strip:"AD",allRead:false),.awaiting,
        .problem(.wrongStrip(read:"AF",wanted:"AD"),useAnyway:true),.ready(strip:"AD",allRead:false),.awaiting,
        .problem(.unexpected(deltaE:23.4),useAnyway:true),.ready(strip:"AD",allRead:true),.awaiting]
    for size in [session.count,1,7] {
        var reader=ChartreadReader(),events=[ScanEvent](),rest=Substring(session)
        while !rest.isEmpty {events += reader.feed(String(rest.prefix(size)));rest=rest.dropFirst(size)}
        try check(events==expected,"in pieces of \(size) read \(events)")
    }
    var reader=ChartreadReader()
    for (raw,value) in [("",nil),(" (DeltaE ??)",nil),(" (DeltaE nan)",nil),(" (DeltaE -1)",nil),(" (DeltaE 0)",0.0),(" (DeltaE 28.7)",28.7)] {
        var parser=ChartreadReader()
        let events=parser.feed("Warning: unexpected response"+raw+"\nHit Return to use it anyway, any other key to retry, Esc or 'q' to give up:\n")
        try check(events == [.problem(.unexpected(deltaE:value),useAnyway:true)],"invalid unexpected-response value \(raw)")
        try check(ScanGuidance(.unexpected(deltaE:value),strip:"AB").title.contains("unavailable") == (value==nil),"zero and an unavailable ΔE need distinct labels")
    }
    try check(reader.feed("Strip read failed because instruments needs calibration\nHit Esc to give up, any other key to retry:")==[.problem(.needsCalibration,useAnyway:false)],"calibration needed")
    try check(reader.feed("\nStrip read failed due to communication problem.\nHit Esc to give up, any other key to retry:")==[.problem(.communication,useAnyway:false)],"communication problem")
    try check(reader.feed("\nSet instrument sensor to calibration position,\n and then hit any key to continue,\n or hit Esc or Q to abort: ")==[.calibrate(whiteReference:false,instruction:"Set instrument sensor to calibration position")],"another instrument's calibration request is still a calibration")
    try check(reader.feed("\nInsert the other sheet and hit any key:")==[.unknownPrompt("Insert the other sheet and hit any key:")],"a question it does not know is reported, not answered")

    let early=ScanGuidance(.misread(reason:"Reading is too short"),strip:"AC"),fast=ScanGuidance(.misread(reason:"Not enough samples per patch - Slow Down!"),strip:"B")
    try check(early.title=="Row AC wasn’t read: the scan ended early" && fast.title=="Row B wasn’t read: scanned too fast" && fast.advice=="Drag more slowly and at an even speed across the whole row.","guidance names the row, the cause and the action")
    // The i1pro and i1pro3 drivers give the position in a separate diagnostic after an unnumbered error
    let normal=ScanProblem.misread(reason:"Reading is inconsistent")
    try check(normal.patch==nil && ScanGuidance(normal,strip:"H").title=="Row H wasn’t read: a patch read unevenly","the ordinary i1 error invents no patch number")
    let uneven=ScanProblem.misread(reason:"Patch recog failed - patch 7 is inconsistent")
    try check(uneven.patch==7 && ScanGuidance(uneven,strip:"H").title=="Row H wasn’t read: patch 7 read unevenly" && ScanProblem.misread(reason:"Not enough patches").patch==nil,"a patch the instrument names is named, and none is invented")
    try check(ScanGuidance(.wrongStrip(read:"AF",wanted:"AD"),strip:"AD").title=="That looked like row AF, not row AD" && ScanGuidance(.unexpected(deltaE:23.4),strip:"AD").title=="Row AD has a patch far from its expected color (ΔE 23)","guidance for the two warnings")
    try check(!(early.title+early.advice+fast.advice).contains("misread"),"guidance does not repeat chartread's wording")

    for (adapter,title) in [("Polarization filter","Fit the M3 polarizer"),("Standard adapter","Fit the standard adapter")] {
        let output="Calibration failed with 'Wrong setup' ("+adapter+" should be fitted and instrument placed on calibration tile)\r\nHit any key to retry, or Esc or Q to abort:"
        var chart=ChartreadReader(),spot=SpotreadReader()
        guard case .problem(let error,false)=chart.feed(output).last,case .problem(let issue)=spot.feed(output).last else{
            throw WorkError("The adapter prompt did not allow a retry.")
        }
        try check(ScanGuidance(error,strip:"A").title==title && issue.guidance.title==title,"calibration must identify the requested adapter")
    }
    let policy=ScanRetryPolicy(misread:2,wrongStrip:0,unexpected:5)
    var retries=ScanRetries()
    let misread=ScanProblem.misread(reason:"Not enough patches")
    let first=retries.automatic(misread,strip:"A",policy:policy),second=retries.automatic(misread,strip:"A",policy:policy),third=retries.automatic(misread,strip:"A",policy:policy)
    try check(first?.attempt==1 && first?.of==2 && second?.attempt==2 && third==nil,"two automatic answers, then the scan waits for a key")
    try check(retries.automatic(misread,strip:"B",policy:policy)?.attempt==1,"the count starts again on another strip")
    retries.stripRead()
    try check(retries.automatic(.wrongStrip(read:"C",wanted:"B"),strip:"B",policy:policy)==nil && policy.attempts(for:.unexpected(deltaE:9))==3
              && policy.attempts(for:.needsCalibration)==0 && policy.attempts(for:.other(""))==0 && policy.attempts(for:.communication)==1,"only curable problems are answered automatically, at most three times")
    let perKind=ScanRetryPolicy(misread:1,wrongStrip:1)
    var kinds=ScanRetries()
    let misreadFirst=kinds.automatic(misread,strip:"A",policy:perKind),wrongAfter=kinds.automatic(.wrongStrip(read:"B",wanted:"A"),strip:"A",policy:perKind)
    try check(misreadFirst?.attempt==1 && misreadFirst?.of==1 && wrongAfter?.attempt==1 && wrongAfter?.of==1,"a misread and then a wrong strip on one row should each be attempt 1 of 1, got \(String(describing:misreadFirst)) and \(String(describing:wrongAfter))")
    try check(kinds.automatic(misread,strip:"A",policy:perKind)==nil && kinds.automatic(.wrongStrip(read:"B",wanted:"A"),strip:"A",policy:perKind)==nil,"a second misread or wrong strip on the same row should wait for a key (nil)")
    var dropped=ScanRetries()
    for _ in 0..<3 {_=dropped.automatic(misread,strip:"A",policy:policy)}
    let connection=dropped.automatic(.communication,strip:"A",policy:policy)
    try check(connection?.attempt==1 && connection?.of==1,"after three misreads a dropped connection should still be retried as attempt 1 of 1, got \(String(describing:connection))")
    print("Verified the scan reader on a recorded i1Pro 3 Plus sequence split three ways, plain guidance for each problem, and automatic retries that stop.")
}

func verifyScanProgress()throws {
    func check(_ ok:Bool,_ detail:String)throws{if !ok{throw WorkError("Scan progress verification: "+detail)}}
    let project=UUID(),target=WorkFile(id:UUID(),path:"A.ti2",digest:"chart"),file=WorkFile(id:UUID(),path:"A.ti3",digest:"rows")
    let discovery=ScanInputs(project:project,target:target,selection:file)
    var changed=file;changed.digest="different"
    let copy=WorkFile(id:UUID(),path:"A.ti3",digest:"rows"),other=WorkFile(id:UUID(),path:"B.ti2",digest:"chart")
    try check(discovery != nil && discovery==ScanInputs(project:project,target:target,selection:file) &&
              discovery != ScanInputs(project:project,target:other,selection:file) &&
              discovery != ScanInputs(project:project,target:target,selection:copy) &&
              discovery != ScanInputs(project:project,target:target,selection:changed) &&
              discovery != ScanInputs(project:project,target:target,selection:nil),"reader discovery accepted a different chart occurrence or reading")
    let short=ScanProblem.misread(reason:"Reading is too short")
    var blocked=ScanProgress(rows:["A","B"],patches:["A":2,"B":2],priorCounts:["A":1,"B":2],policy:ScanRetryPolicy())
    blocked.resumed();_=blocked.apply(.ready(strip:"A",allRead:false));_=blocked.apply(.awaiting)
    _=blocked.apply(.problem(.misread(reason:"patch 2 is inconsistent"),useAnyway:false))
    let retry=blocked.display
    try check(!blocked.canMove(.nextUnread) && blocked.move(.nextUnread).isEmpty && blocked.display==retry && !retry.useAnyway &&
              blocked.waiting == .key && blocked.anyKey()==[32],"no destination cleared retry guidance or queued a move")
    _=blocked.apply(.ready(strip:"B",allRead:false));_=blocked.apply(.awaiting)
    try check(blocked.canMove(.nextUnread) && blocked.move(.nextUnread)==[102] && blocked.focus=="A","resumed scan skipped a partial row")
    var single=ScanProgress(rows:["A"],patches:["A":1],policy:ScanRetryPolicy())
    _=single.apply(.ready(strip:"A",allRead:false));_=single.apply(.awaiting)
    try check(!single.canMove(.previous) && !single.canMove(.next) && !single.canMove(.nextUnread) && !single.canSave && single.pause == .stop,"one empty strip accepts a move or save")
    _=single.apply(.read(reversed:false));_=single.apply(.ready(strip:"A",allRead:true));_=single.apply(.awaiting)
    try check(single.canSave && single.saveTitle=="Finish" && single.pause == .save,"completed reading lost Finish")
    var scan=ScanProgress(rows:["A","B","C","D"],patches:["A":2,"B":2,"C":2,"D":2],policy:ScanRetryPolicy(misread:1))
    try check(scan.display.title=="Starting the instrument…" && !scan.takesCommands,"nothing is asked before chartread speaks")
    _=scan.apply(.calibrate(whiteReference:false))
    try check(scan.display.hint=="Follow the calibration instructions in the console.","an instrument that calibrates another way is not told to use a white reference")
    try check(scan.display.key=="Press Space when it is ready.","another kind of calibration names Space, expected “Press Space when it is ready.”, got “\(scan.display.key)”")
    _=scan.apply(.calibrate(whiteReference:true))
    try check(scan.display.key=="Press Space when it is in place.","a white-reference calibration names Space, expected “Press Space when it is in place.”, got “\(scan.display.key)”")
    try check(scan.display.title=="Calibrate the instrument" && scan.display.hint=="Place it on its white reference." && scan.anyKey()==[32] && scan.anyKey()==[],"one key continues a calibration, once")
    _=scan.apply(.calibrated);_=scan.apply(.ready(strip:"A",allRead:false));_=scan.apply(.awaiting)
    var shown=scan.display
    try check(shown.letter=="A" && shown.title=="Scan row A" && shown.hint=="2 patches" && shown.key=="Next: row B" && shown.tone == .accent,"the row wanted and the one after it")
    var ordered=ScanProgress(rows:["A","B"],patches:["A":2,"B":2],starts:["A":"A1"],policy:ScanRetryPolicy())
    _=ordered.apply(.ready(strip:"A",allRead:false));_=ordered.apply(.awaiting)
    try check(ordered.display.hint=="2 patches, starting at A1","a row of a chart in input order names where it starts, expected “2 patches, starting at A1”, got “\(ordered.display.hint)”")
    var stray=ScanProgress(rows:["A"],patches:["A":2],policy:ScanRetryPolicy())
    _=stray.apply(.ready(strip:"Q",allRead:false));_=stray.apply(.awaiting)
    try check(stray.display.title=="Scan row Q" && stray.display.hint=="","a row the chart does not list has no patch hint, expected an empty hint, got “\(stray.display.hint)”")
    try check(scan.anyKey()==[] && scan.useAnyway()==[],"no key is sent at the strip menu, where it would start a reading")
    _=scan.apply(.read(reversed:false))
    try check(scan.marks["A"] == .read && scan.display.title=="Row A read" && scan.patchesRead==2 && scan.unreadRows==3,"a read row is counted")
    _=scan.apply(.ready(strip:"B",allRead:false));_=scan.apply(.awaiting)
    try check(scan.apply(.problem(short,useAnyway:false))==[32] && scan.marks["B"] == .failed,"a misread is answered within the allowance and the row marked")
    _=scan.apply(.ready(strip:"B",allRead:false));_=scan.apply(.awaiting);shown=scan.display
    try check(shown.title=="Row B wasn’t read: the scan ended early" && shown.key=="Retrying automatically, attempt 1 of 1. Scan row B again." && shown.tone == .danger && !shown.useAnyway,"the problem stays in view while the row is tried again")
    try check(scan.apply(.problem(short,useAnyway:false))==[] && scan.display.key=="One automatic retry failed. Press Space to try again." && scan.anyKey()==[32],"once the allowance is used the scan waits for a key")
    _=scan.apply(.ready(strip:"B",allRead:false));_=scan.apply(.awaiting);_=scan.apply(.read(reversed:true))
    _=scan.apply(.ready(strip:"C",allRead:false));_=scan.apply(.awaiting)
    try check(scan.apply(.problem(.wrongStrip(read:"D",wanted:"C"),useAnyway:true))==[],"a doubtful reading is never kept or retried unasked")
    shown=scan.display
    try check(shown.title=="That looked like row D, not row C" && shown.useAnyway && shown.hint.contains("These values will be assigned to row C.") && shown.tone == .warning && scan.useAnyway()==[13],"Keeping the flagged values must name the destination and send Return.")
    for problem in [ScanProblem.wrongStrip(read:"AB",wanted:"AA"),.unexpected(deltaE:nil)] {
        var retry=ScanProgress(rows:["AA","AB"],patches:["AA":2,"AB":2],policy:ScanRetryPolicy())
        _=retry.apply(.ready(strip:"AA",allRead:false));_=retry.apply(.awaiting)
        _=retry.apply(.problem(problem,useAnyway:false))
        try check(!retry.display.useAnyway && !retry.display.hint.contains("assigned") && !retry.display.hint.contains("Keep") && retry.useAnyway().isEmpty && retry.anyKey()==[32],"A retry-only prompt must not offer to keep a reading.")
    }
    var mixed=ScanProgress(rows:["A","B"],patches:["A":2,"B":2],policy:ScanRetryPolicy(misread:1,wrongStrip:1))
    _=mixed.apply(.ready(strip:"A",allRead:false));_=mixed.apply(.awaiting)
    try check(mixed.apply(.problem(short,useAnyway:false))==[32],"a misread within its allowance should send [32]")
    _=mixed.apply(.ready(strip:"A",allRead:false));_=mixed.apply(.awaiting)
    try check(mixed.apply(.problem(.wrongStrip(read:"B",wanted:"A"),useAnyway:true))==[32],"a wrong strip after a retried misread on the same row should send [32] from its own allowance")
    _=mixed.apply(.ready(strip:"A",allRead:false));_=mixed.apply(.awaiting)
    try check(!mixed.display.useAnyway && !mixed.display.hint.contains("assigned"),"Retrying automatically must not offer to keep values.")
    try check(mixed.apply(.problem(.wrongStrip(read:"B",wanted:"A"),useAnyway:true))==[] && mixed.display.key.hasPrefix("One automatic retry failed."),"a second wrong strip should wait with a key line beginning 'One automatic retry failed.', got “\(mixed.display.key)”")
    var doubted=ScanProgress(rows:["A","B"],patches:["A":2,"B":2],policy:ScanRetryPolicy(unexpected:3))
    _=doubted.apply(.ready(strip:"A",allRead:false));_=doubted.apply(.awaiting);_=doubted.apply(.problem(.wrongStrip(read:"B",wanted:"A"),useAnyway:true));_=doubted.useAnyway()
    try check(doubted.apply(.problem(.unexpected(deltaE:30),useAnyway:true))==[] && doubted.display.useAnyway && doubted.display.hint.contains("assigned to row A"),"a reading the person kept is not thrown away by a retry of chartread's next doubt")
    _=scan.apply(.ready(strip:"D",allRead:false))
    try check(scan.marks["C"] == .kept && scan.skipRow()==[],"a kept row is marked kept; a command waits for the strip menu")
    try check(scan.apply(.awaiting)==[110] && scan.marks["D"] == .failed,"Skip Row marks the row and asks for the next unread one")
    var saving=scan
    try check(saving.finish()==[] && saving.apply(.ready(strip:"D",allRead:false))==[] && saving.apply(.awaiting)==[100] &&
              saving.apply(.confirmUnread(location:"D1"))==[121],"Finish immediately after skipping the last unread row must survive chartread returning to it")
    _=scan.apply(.ready(strip:"D",allRead:false))
    try check(scan.apply(.awaiting)==[102],"when chartread stays on the skipped row it is moved forward")
    _=scan.apply(.ready(strip:"A",allRead:false));_=scan.apply(.awaiting)
    var revisiting=scan
    try check(revisiting.skipRow()==[110] && revisiting.marks["A"] == .read && revisiting.patchesRead==6 &&
              revisiting.display.key.contains("kept"),"skipping an accepted row should explicitly preserve its readings")
    try check(scan.display.key.contains("Row D skipped") && scan.finish()==[100] && scan.apply(.confirmUnread(location:"D1"))==[121],"Finish saves what was read, unread rows and all")
    scan.ended()
    try check(scan.waiting == .finished && !scan.takesCommands && scan.anyKey()==[],"nothing is sent once chartread has gone")

    var waiting=ScanProgress(rows:["A","B"],patches:["A":2,"B":2],priorCounts:["A":1,"B":2],policy:ScanRetryPolicy())
    try check(waiting.marks["B"] == .read && waiting.marks["A"] == .unread && waiting.patchesRead==3,"count each retained spot and mark only complete strips as read")
    _=waiting.apply(.ready(strip:"A",allRead:false));_=waiting.apply(.awaiting)
    let uneven=ScanProblem.misread(reason:"Patch recog failed - patch 2 is inconsistent")
    try check(waiting.apply(.problem(uneven,useAnyway:false))==[] && waiting.badPatch["A"]==2,"with no allowance the scan asks, and the patch named is kept for the chart")
    try check(waiting.finish()==[32] && waiting.apply(.ready(strip:"A",allRead:false))==[] && waiting.apply(.awaiting)==[100],"Finish during a problem returns to the menu first")
    try check(waiting.apply(.read(reversed:false))==[] && waiting.badPatch["A"]==nil && waiting.patchesRead==4,"reading the row clears its marked patch and counts a retained spot only once")
    var moving=ScanProgress(rows:["A","B","C","D","E"],patches:["A":2,"B":2,"C":2,"D":2,"E":2],priorCounts:["B":2],policy:ScanRetryPolicy())
    _=moving.apply(.ready(strip:"A",allRead:false));_=moving.apply(.awaiting)
    try check(moving.move(.next)==[102] && moving.move(.next)==[],"a move is sent at the menu; a second press waits its turn")
    _=moving.apply(.ready(strip:"B",allRead:false))
    try check(moving.apply(.awaiting)==[102],"the waiting press moves on once chartread is back at its menu")
    _=moving.apply(.ready(strip:"C",allRead:false));_=moving.apply(.awaiting)
    try check(moving.move(.previous)==[98],"Previous is chartread's own key")
    _=moving.apply(.ready(strip:"B",allRead:false));_=moving.apply(.awaiting)
    try check(moving.display.title=="Row B was already scanned" && moving.display.tone == .success && moving.move(.nextUnread)==[110] && moving.fraction==0.2,"a read row says so, and Next Unread leaves it by chartread's own key")
    _=moving.apply(.ready(strip:"C",allRead:false));_=moving.apply(.awaiting)
    try check(moving.go(to:"A")==[98] && moving.focus=="A" && moving.display.title=="Moving to row A…" && !moving.takesCommands && moving.go(to:"E")==[],"a picked row is gone to the shorter way, and nothing else is taken on the way")
    _=moving.apply(.ready(strip:"B",allRead:false))
    try check(moving.apply(.awaiting)==[98],"one row at a time, each from the menu")
    _=moving.apply(.ready(strip:"A",allRead:false))
    try check(moving.apply(.awaiting)==[] && moving.takesCommands && moving.display.title=="Scan row A","the move ends on the row picked")
    try check(moving.apply(.problem(short,useAnyway:false))==[] && moving.go(to:"E")==[32] && moving.apply(.ready(strip:"A",allRead:false))==[] && moving.apply(.awaiting)==[98],"a row picked during a problem leaves the problem first, then goes back round to it")
    try check(ScanCoverage(read:0,total:1).detail.hasPrefix("0 of 1 patch read."),"Single-patch coverage uses the singular.")
    try check(ScanCoverage(read:0,total:3440).percentageText=="0%" && ScanCoverage(read:20,total:3440).percentageText=="<1%" &&
              ScanCoverage(read:29,total:100).percentageText=="29%","Distinguish the first patches from an empty chart and preserve exact whole percentages.")
    let covered=ScanCoverage(read:220,total:3564),nearly=ScanCoverage(read:3563,total:3564),stopped=ScanCoverage(read:80,total:80)
    try check(covered.title=="Partial reading · 6%" && covered.detail.hasPrefix("\(220.formatted()) of \(3564.formatted()) patches read.") && nearly.percent==99 && stopped.title=="Reading not finished","an unfinished scan says how far it got and never rounds up to finished")

    var asked=ScanProgress(rows:["A","B"],patches:["A":2,"B":2],policy:ScanRetryPolicy())
    _=asked.apply(.ready(strip:"A",allRead:false));_=asked.apply(.confirmUnread(location:"A1"))
    var saved=asked
    try check(saved.answerUnread(true)==[121],"choosing to save answers yes")
    try check(asked.waiting == .unread(location:"A1") && asked.answerUnread(false)==[110],"a finish this page did not ask for is put to the person")
    _=asked.apply(.unknownPrompt("Insert the other sheet and hit any key:"))
    try check(asked.display.tone == .warning && asked.anyKey()==[],"a question the page does not know is never answered for the person")
    _=asked.apply(.ready(strip:"B",allRead:true))
    try check(asked.display.title != "All rows scanned" && asked.unfinished,"a terminal completion cannot override missing mapped patches")

    // Without mapped rows, handoff must rely on the reader’s events to protect unsaved readings
    var unmapped=ScanProgress(rows:[],patches:[:],policy:ScanRetryPolicy())
    _=unmapped.apply(.ready(strip:"6",allRead:false));_=unmapped.apply(.awaiting)
    try check(!unmapped.holdsReadings,"an unmapped scan holds no readings before chartread reads a row, expected holdsReadings false")
    _=unmapped.apply(.read(reversed:false))
    try check(unmapped.holdsReadings,"a row read on an unmapped chart is held, expected holdsReadings true")
    try check(unmapped.patchesRead==0,"an unmapped chart counts no patches, expected 0, got \(unmapped.patchesRead)")
    try check(unmapped.unfinished,"an unmapped scan is unfinished until chartread says every row is read, expected unfinished true")
    try check(unmapped.unreadTitle=="Finish with rows unread?","an unmapped scan asks without a row count, expected “Finish with rows unread?”, got “\(unmapped.unreadTitle)”")
    _=unmapped.apply(.ready(strip:"7",allRead:false));_=unmapped.apply(.awaiting)
    try check(unmapped.finish()==[100],"Finish on an unmapped chart has chartread save, expected [100]")
    var keptUnmapped=ScanProgress(rows:[],patches:[:],policy:ScanRetryPolicy())
    _=keptUnmapped.apply(.ready(strip:"6",allRead:false));_=keptUnmapped.apply(.awaiting)
    _=keptUnmapped.apply(.problem(.wrongStrip(read:"7",wanted:"6"),useAnyway:true))
    try check(keptUnmapped.useAnyway()==[13] && !keptUnmapped.holdsReadings,"Keep Reading sends Return and holds nothing until chartread moves on, expected [13] and holdsReadings false")
    _=keptUnmapped.apply(.ready(strip:"7",allRead:false))
    try check(keptUnmapped.holdsReadings,"a reading kept on an unmapped chart is held once chartread moves on, expected holdsReadings true")
    var resuming=ScanProgress(rows:[],patches:[:],policy:ScanRetryPolicy())
    resuming.resumed()
    try check(resuming.holdsReadings,"a resumed scan holds the readings it resumed, expected holdsReadings true")
    _=resuming.apply(.ready(strip:"6",allRead:true))
    try check(!resuming.unfinished,"chartread's ALL ROWS READ finishes an unmapped scan, expected unfinished false")
    print("Verified what the scan page shows and sends for calibration, reads, retries, kept and skipped rows, finishing and unknown questions.")
}

func verifyScanChart(in folder:URL)throws {
    func check(_ ok:Bool,_ detail:String)throws{if !ok{throw WorkError("Scan chart verification: "+detail)}}
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    func table(_ kind:String,_ locations:[String],extra:[String]=[])throws->WorkTable {
        let url=folder.appendingPathComponent(UUID().uuidString+".cgats")
        let lines=[kind]+extra+["NUMBER_OF_FIELDS 5","BEGIN_DATA_FORMAT","SAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B","END_DATA_FORMAT","NUMBER_OF_SETS \(locations.count)","BEGIN_DATA"]
            + locations.enumerated().map{"\($0.offset+1) \"\($0.element)\" \($0.offset*10) 50 100"}+["END_DATA",""]
        try Data(lines.joined(separator:"\n").utf8).write(to:url)
        return try WorkTable.read(url).first!
    }
    let chart=ScanChart(try table("CTI2",["Z1","Z2","AA1","AA2","A2","A1","B1"],extra:["STEPS_IN_PASS \"2\"","PASSES_IN_STRIPS2 \"2,2\"","STRIP_INDEX_PATTERN \"A-Z, A-Z;A-B,Z-AA\""]),pageCount:2)
    let preview=ScanChartView(chart)
    preview.layout(width:640,padding:24)
    guard let aa=chart.rows.last,let strip=preview.frames["AA"],let start=preview.patchFrame(aa,1),let end=preview.patchFrame(aa,2) else{throw WorkError("Missing AA strip.")}
    let label=preview.labelFrame(for:strip)
    try check(label.minX>start.maxX && start.minX>=end.maxX && preview.bounds.contains(label) &&
              preview.row(at:NSPoint(x:label.midX,y:start.midY))=="AA","the printed AA label must sit beside AA1 and select its row")
    try check(chart.rows.map(\.name)==["A","B","Z","AA"] && chart.rows.map(\.page)==[0,0,1,1] && chart.steps==2 && chart.passes==[2,2],"rows in the order the instrument reads them, on their pages")
    try check(chart.starts==["A":"A1","B":"B1","Z":"Z1","AA":"AA1"],"a chart without RANDOM_START names each row's first location, expected A1, B1, Z1, AA1, got \(chart.starts)")
    let randomized=ScanChart(try table("CTI2",["A1","A2","B1"],extra:["RANDOM_START \"0\""]),pageCount:1)
    try check(randomized.starts==["A":"A1","B":"B1"],"a randomized chart retains starting positions for one-way readers")
    try check(chart.rows[0].locations==["A1","A2"] && chart.rows[1].patches==1 && chart.rows[1].recipes[1]==nil && chart.rows[0].recipes[0] != nil,"patches by position, with a short row left short")
    try check(chart.readCounts(in:try table("CTI3",["A1","A2","B1","Z1"]))==["A":2,"B":1,"Z":1,"AA":0],"resume counts retained locations in their own strips")
    let unsplit=ScanChart(try table("CTI2",["A1","B1","C1"]),pageCount:2)
    try check(unsplit.passes==[3] && unsplit.rows.map(\.page)==[0,0,0] && !unsplit.canOverlayPages,"unknown page breaks keep the recipe rows together")
    let beyondZ=ScanChart(try table("CTI2",["1AA","1A"]),pageCount:0)
    try check(beyondZ.rows.first?.locations.last=="1AA" && beyondZ.steps==27,"lettered patches after Z stay in the same numbered strip")
    let numbered=try table("CTI2",["10A","2B","2A","1A","6N"])
    let numberedRows=ScanChart(numbered,pageCount:1).rows.map(\.name)
    try check(numberedRows==["1","2","6","10"],"numbered rows in reading order, expected 1, 2, 6, 10, got \(numberedRows)")
    let coverage=ChartCoverage(numbered).positions.map{$0.map{[$0.0,$0.1]}}
    try check(coverage==[[9,0],[1,1],[1,0],[0,0],[5,13]],"the printed grid keeps the intervening pass positions in a sparse chart: \(coverage)")
    let reversed=try table("CTI2",["2A02","A01","X01"],extra:["INDEX_ORDER \"PATCH_THEN_STRIP\"","PATCH_INDEX_PATTERN \"A-Z, 2-9;A-X,2A-9Z\"",
        "STRIP_INDEX_PATTERN \"@-9,0-9;01-99\"","STEPS_IN_PASS \"25\"","PASSES_IN_STRIPS2 \"1,1\""])
    let scan=ScanChart(reversed,pageCount:2)
    try check(scan.rows.map(\.name)==["01","02"] && scan.rows.map(\.page)==[0,1] && scan.rows[1].locations[24]=="2A02"
              && scan.readCounts(in:try table("CTI3",["2A02","A01"]))==["01":1,"02":1],"scan navigation and resume must follow the recorded patch-first pattern, got \(scan.rows.map(\.name))")
    let stripView=ScanChartView(scan);stripView.layout(width:640,padding:24)
    if let row=scan.rows.first,let first=stripView.patchFrame(row,1),let last=stripView.patchFrame(row,24) {
        try check(first.midX>last.midX,"the first patch must remain at the right end of the rotated scan row while its TIFF is loading")
        try check(stripView.patchFrame(row,2)==nil,"a missing patch cannot be marked as the problem patch")
    }else{throw WorkError("Missing marked patch on the scan row.")}
    let printed=PrintedPatchLayout(reversed)
    try check(printed.pages==[0..<1,1..<2] && printed.hasKnownPages && printed.passLabels==["01","02"] && printed.stepLabels.last=="2A"
              && printed.positions.map{$0.map{[$0.0,$0.1]}}==[[1,24],[0,0],[0,23]],"printed page boundaries, zero padding, custom sequence and patch-first locations")
    let duplicate=PrintedPatchLayout(try table("CTI2",["A1","A1","A2"]),pageCount:3)
    try check(!duplicate.hasKnownPages && duplicate.pages==[0..<1] && duplicate.positions.prefix(2).allSatisfy{$0==nil} && duplicate.positions[2]?.1==1,
              "ambiguous locations stay unassigned and unknown page breaks stay unknown")
    let cutStrips=try table("CTI2",["A1","B1","C1"],extra:["TARGET_INSTRUMENT \"X-Rite DTP41\"","PASSES_IN_STRIPS2 \"2,1\""])
    let cutMap=PrintedPatchLayout(cutStrips,pageCount:1)
    try check(!cutMap.hasKnownPages && cutMap.pages==[0..<3],"two DTP strips printed together do not become two sheets")
    let padded=PrintedPatchLayout(try table("CTI2",["A01","A02"],extra:["PATCH_INDEX_PATTERN \"0-9,@-9;1-99\""]))
    try check(padded.stepLabels==["01","02"],"stored step labels retain their leading zero even when the pattern omits it")

    let target=WorkTable(kind:"CTI2",fields:["SAMPLE_ID","SAMPLE_LOC"]+rgbFields+xyzFields,
        rows:[["1","B1","0","100","0","20","20","20"],["2","C1","0","0","100","20","20","20"],["3","A1","100","0","0","20","20","20"]])
    let map=ChartCoverage(target)
    let shuffled=try table("CTI2",["C2","A1","B1","A2","C1"],extra:["STEPS_IN_PASS \"2\"","PASSES_IN_STRIPS2 \"2,1\""])
    let sheetMap=ChartCoverage(shuffled),sheetView=sheetMap.withZoomControls("Patch locations")
    guard let sheet=descendants(sheetView,NSPopUpButton.self).first else{throw WorkError("No page selector for the two-sheet chart.")}
    sheetMap.frame=NSRect(x:0,y:0,width:120,height:60)
    try check(sheetMap.firstSelectableSlot==1,"the first sheet starts at printed location A1 even when its TI2 row is second")
    sheetMap.selected=0
    try check(sheet.indexOfSelectedItem==1,"selecting C2 in the table reveals its second printed sheet")
    var picked:Int?
    sheetMap.onPatch={picked=$0}
    sheetMap.pick(at:NSPoint(x:30,y:45))
    try check(picked==0,"C2 is the lower patch in the first printed pass on sheet two")
    picked=nil;sheetMap.pick(at:NSPoint(x:90,y:45))
    try check(picked==nil,"unused width on the short last sheet does not select another patch")
    sheet.selectItem(at:0);_=sheet.sendAction(sheet.action,to:sheet.target)
    try check(picked==1,"choosing sheet one selects A1 in the original table")
    let partialMap=ChartCoverage(shuffled,covered:[1])
    partialMap.frame=sheetMap.frame;partialMap.onPatch={picked=$0};partialMap.spotRead={_ in}
    let unreadPoint=NSPoint(x:30,y:45),readPoint=NSPoint(x:30,y:15)
    picked=nil;partialMap.pick(at:unreadPoint)
    try check(picked==nil && partialMap.cursor(at:unreadPoint) != .pointingHand,"unread A2 still offers a patch action")
    partialMap.pick(at:readPoint)
    try check(picked==1 && partialMap.cursor(at:readPoint) == .pointingHand,"read A1 lost its patch action")
    guard let pixels=CGContext(data:nil,width:90,height:30,bitsPerComponent:8,bytesPerRow:360,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),
          let buffer=pixels.data?.assumingMemoryBound(to:UInt8.self) else{throw WorkError("No chart map drawing context.")}
    func drawMap(_ chart:ChartCoverage){
        chart.frame=NSRect(x:0,y:0,width:90,height:30)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(cgContext:pixels,flipped:false)
        chart.draw(chart.bounds)
        NSGraphicsContext.restoreGraphicsState()
    }
    drawMap(map)
    for (slot,x) in [15,45,75].enumerated() {
        let rgb=(0..<3).map{buffer[15*360+x*4+$0]}
        try check(rgb[slot]>250 && rgb.enumerated().allSatisfy{$0.offset==slot || $0.element<5},"the target map draws the recorded device RGB at each printed location")
    }
    map.onPatch={ [weak map] in map?.selected=$0 }
    map.zoomBy(2,around:.zero);map.pan(dx:-45,dy:0)
    let beforePick=map.offset
    map.pick(at:NSPoint(x:5,y:15))
    try check(map.selected==2 && map.offset==beforePick && map.zoom==2,"selecting the visible edge of A1 moved the zoomed patch chart")
    map.pan(dx:10,dy:0)
    try check(map.offset.x==beforePick.x+10,"the chart no longer pans after selecting a patch")
    for (order,labels) in [("STRIP_THEN_PATCH",["3A","1B"]),("PATCH_THEN_STRIP",["A3","B1"])] {
        let target=WorkTable(kind:"CTI2",metadata:["INDEX_ORDER":order,"STRIP_INDEX_PATTERN":"0-9;1-9","PATCH_INDEX_PATTERN":"A-Z","PASSES_IN_STRIPS2":"3","STEPS_IN_PASS":"2"],
                             fields:["SAMPLE_ID","SAMPLE_LOC"]+rgbFields,rows:[["1",labels[0],"100","0","0"],["2",labels[1],"0","0","100"]])
        let chart=ChartCoverage(target)
        chart.onPatch={ [weak chart] row in chart?.selected=row }
        drawMap(chart)
        for (slot,x,y,axes) in [(0,75,7,"Strip 3 · Position A"),(1,15,22,"Strip 1 · Position B")] {
            chart.pick(at:NSPoint(x:x,y:y))
            let caption=chart.accessibilityValue() as? String ?? ""
            let rgb=(0..<3).map{buffer[(29-y)*360+x*4+$0]}
            try check(chart.selected==slot && caption.contains("Location "+labels[slot]+" "+axes) && rgb==(slot==0 ? [255,0,0]:[0,0,255]),
                      "\(order) should draw and select \(labels[slot]) at \(axes), got \(caption), RGB \(rgb)")
        }
    }

    // The labels and caption mimic printtarg ink outside the patch grid
    let width=600,height=400,grid=CGRect(x:40,y:60,width:520,height:300)
    guard let context=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else{throw WorkError("No drawing context.")}
    context.setFillColor(CGColor(gray:1,alpha:1));context.fill(CGRect(x:0,y:0,width:width,height:height))
    for column in 0..<13 {
        for step in 0..<6 {
            context.setFillColor(CGColor(srgbRed:CGFloat(column)/14,green:CGFloat(step)/7,blue:0.4,alpha:1))
            context.fill(CGRect(x:40+column*40,y:height-60-(step+1)*50,width:40,height:50))
        }
        context.setFillColor(CGColor(gray:0,alpha:1));context.fill(CGRect(x:56+column*40,y:height-44,width:6,height:10))
    }
    context.fill(CGRect(x:575,y:80,width:4,height:200))
    guard let page=context.makeImage(),let found=ScanChartImage.grid(in:page) else{throw WorkError("Scan chart verification: no grid found in a page.")}
    try check(abs(found.minX-grid.minX)<=2 && abs(found.minY-grid.minY)<=2 && abs(found.width-grid.width)<=3 && abs(found.height-grid.height)<=3,"the patch grid without its labels or caption, found \(found)")
    let file=folder.appendingPathComponent("page.tif")
    guard let destination=CGImageDestinationCreateWithURL(file as CFURL,UTType.tiff.identifier as CFString,1,nil) else{throw WorkError("Cannot write the page fixture.")}
    CGImageDestinationAddImage(destination,page,nil);guard CGImageDestinationFinalize(destination) else{throw WorkError("Cannot finish the page fixture.")}
    var measuredGrid:CGRect?
    let recipes=(0..<13).map{pass in (0..<6).map{step -> NSColor? in NSColor(srgbRed:CGFloat(pass)/14,green:CGFloat(step)/7,blue:0.4,alpha:1)}}
    guard let turned=ScanChartImage.rows(of:file,recipes:recipes,capacity:13,fullPageGrid:&measuredGrid),let bitmap=Optional(NSBitmapImageRep(cgImage:turned)) else{throw WorkError("Scan chart verification: the page was not turned.")}
    let first=bitmap.colorAt(x:turned.width-10,y:10),last=bitmap.colorAt(x:10,y:turned.height-10)
    try check(abs(turned.width-300)<=3 && abs(turned.height-520)<=3 && (first?.redComponent ?? 1)<0.1 && (first?.greenComponent ?? 1)<0.1 && (last?.redComponent ?? 0)>0.8 && (last?.greenComponent ?? 0)>0.6,"the grid turned a quarter to the right")
    let shortStrips=[PatchStrip(id:0,name:"14",slots:(0..<6).map(Optional.some)),PatchStrip(id:1,name:"15",slots:[6,nil,nil,nil,nil,nil])]
    let shortSheet=PatchSheet(id:1,rows:shortStrips,stepLabels:["A","B","C","D","E","F"],hasKnownPage:true,passCapacity:13)
    let colors=Dictionary(uniqueKeysWithValues:(0...6).map{slot in
        (slot,NSColor(srgbRed:CGFloat(slot/6)/14,green:CGFloat(slot%6)/7,blue:0.4,alpha:1))
    })
    var mismatched=shortSheet
    mismatched.loadPage(file,colors:colors,fullPageGrid:nil)
    let partialRecipes=shortStrips.map{strip in strip.slots.map{$0.flatMap{colors[$0]}}}
    try check(ScanChartImage.rows(of:file,recipes:partialRecipes,capacity:13,fullPageGrid:&measuredGrid)==nil,"a TIFF from a different page cannot be overlaid on the scan strips")
    try check(mismatched.image==nil && mismatched.patchBounds==nil && mismatched.rows[1].slots[0]==6,"a detected raster grid with mismatched cells falls back to the recorded TI2 locations")
    context.setFillColor(CGColor(gray:1,alpha:1))
    context.fill(CGRect(x:120,y:0,width:width-120,height:height))
    context.fill(CGRect(x:80,y:0,width:40,height:height-110))
    let shortFile=folder.appendingPathComponent("short-sheet.tif")
    guard let shortImage=context.makeImage(),let writer=CGImageDestinationCreateWithURL(shortFile as CFURL,UTType.tiff.identifier as CFString,1,nil) else{throw WorkError("Cannot write the short sheet fixture.")}
    CGImageDestinationAddImage(writer,shortImage,nil);guard CGImageDestinationFinalize(writer) else{throw WorkError("Cannot finish the short sheet fixture.")}
    let fullGrid=CGRect(x:found.minX/CGFloat(width),y:found.minY/CGFloat(height),width:found.width/CGFloat(width),height:found.height/CGFloat(height))
    var partial=shortSheet
    partial.loadPage(shortFile,colors:colors,fullPageGrid:fullGrid)
    try check(partial.image != nil && abs((partial.patchBounds?.width ?? 0)*CGFloat(width)-80)<2,"the single colored cell in the second pass keeps its printed position on the short sheet")
    try check(ScanChartImage.rows(of:shortFile,recipes:partialRecipes,capacity:13,fullPageGrid:&measuredGrid) != nil,"the verified short scan TIFF keeps its full second pass")
    let blank=CGContext(data:nil,width:64,height:64,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
    blank.setFillColor(CGColor(gray:1,alpha:1));blank.fill(CGRect(x:0,y:0,width:64,height:64))
    try check(ScanChartImage.grid(in:blank.makeImage()!)==nil,"a page with no grid gives none, so the rows are drawn from the recipes")
    print("Verified the scan chart's rows, pages and resumed rows, and the patch grid cut from a page image and turned to rows.")
}

func scanFixtureChart(in folder:URL,numberFirst:Bool=false,patchFirst:Bool=false)throws->URL {
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let names=numberFirst ? (1...8).map(String.init):["A","B","C","D","E","F","G","H"],target=folder.appendingPathComponent("chart.ti2")
    let letters=["A","B","C","D","E","F","G","H","I","J"]
    var lines=["CTI2","STEPS_IN_PASS \"10\"","RANDOM_START \"0\"","NUMBER_OF_FIELDS 8","BEGIN_DATA_FORMAT","SAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z","END_DATA_FORMAT","NUMBER_OF_SETS 80","BEGIN_DATA"]
    if patchFirst {lines.insert("INDEX_ORDER \"PATCH_THEN_STRIP\"",at:1)}
    if numberFirst {lines.insert(contentsOf:["STRIP_INDEX_PATTERN \"0-9,@-9,@-9;1-999\"","PATCH_INDEX_PATTERN \"A-Z\""],at:1)}
    for (row,name) in names.enumerated() {for patch in 1...10 {
        let step=numberFirst ? letters[patch-1]:String(patch),loc=patchFirst ? step+name:name+step
        lines.append("\(row*10+patch) \"\(loc)\" \(row*12).0 \(patch*10).0 50.0 \(20+row).5 \(30+patch).5 25.0")
    }}
    try Data((lines+["END_DATA",""]).joined(separator:"\n").utf8).write(to:target)
    return target
}

/// Set `LIGHTPRESS_MOCK_INSTRUMENT` to the fixture ID before running this scan check
func verifyScanPage(in folder:URL,instrument simulated:SimulatedInstrument)throws {
    func check(_ ok:Bool,_ detail:String)throws{if !ok{throw WorkError("Scan page verification with "+simulated.name+": "+detail)}}
    let instrument=try simulated.program("chartread"),mode=simulated.conditions.contains("M1") ? "M1":simulated.conditions[0]
    let fm=FileManager.default,target=try scanFixtureChart(in:folder)

    func run(_ acquisition:ChartAcquisition,steps:(ScanPage,ScanSession,(String,@escaping()->Bool)throws->Void)throws->Void)throws->AcquisitionAttempt {
        let chart=ScanChart(acquisition.target,pageCount:0)
        var read=[String:Int]()
        if fm.fileExists(atPath:acquisition.raw.path),let prior=try WorkTable.read(acquisition.raw).first {read=chart.readCounts(in:prior)}
        let page=ScanPage(chart:chart,pages:[],name:"chart.ti2")
        var result:Result<AcquisitionAttempt,Error>?
        let progress=ScanProgress(rows:chart.rows.map(\.name),patches:Dictionary(uniqueKeysWithValues:chart.rows.map{($0.name,$0.patches)}),starts:chart.starts,priorCounts:read,policy:ScanRetryPolicy(misread:1))
        let session=try ScanSession(acquisition:acquisition,progress:progress,executable:instrument){result=$0}
        page.attach(session)
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:590,height:520),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false;window.contentView=page.view;window.layoutIfNeeded();page.fitChart()
        defer{page.close();session.stop();window.close()}
        func wait(_ what:String,_ done:@escaping()->Bool)throws {
            let limit=Date().addingTimeInterval(15)
            while !done() {
                guard Date()<limit else{throw WorkError("Scan page verification: waited too long for "+what+" · showing “"+page.title.stringValue+"”")}
                RunLoop.current.run(until:Date().addingTimeInterval(0.01))
            }
        }
        try steps(page,session,wait)
        try wait("chartread to exit"){result != nil}
        return try result!.get()
    }
    func atMenu(_ session:ScanSession,_ row:String)->Bool {session.progress.atStripMenu && session.progress.current==row && session.progress.waiting == .scan}

    let first=try ChartAcquisition(target:target,readings:nil,mode:mode,job:nil,previous:nil,folder:folder.appendingPathComponent("first"),device:simulated.name)
    let partial=try run(first){page,session,wait in
        func scan(_ row:String)throws {try wait("row "+row+" to be asked for"){atMenu(session,row)};session.send(" ")}
        try wait("the calibration question"){session.progress.answersKey}
        try check(!page.chartView.canChooseRow,"calibration does not offer a row jump")
        try check(page.title.stringValue=="Calibrate the instrument" && page.letter.stringValue.isEmpty && !page.skip.isEnabled && !page.saveScan.isEnabled && page.stop.isEnabled,"calibration is asked for with only Stop Scan on offer")
        page.view.keyDown(with:NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:0,context:nil,characters:" ",charactersIgnoringModifiers:" ",isARepeat:false,keyCode:49)!)
        try wait("row A"){atMenu(session,"A")}
        let host=page.view
        func inside(_ view:NSView)->Bool {host.bounds.insetBy(dx:-0.5,dy:-0.5).contains(view.convert(view.bounds,to:host))}
        host.layoutSubtreeIfNeeded()
        try check(!session.progress.holdsReadings,"a new scan holds no readings before row A is read, expected holdsReadings false")
        try check(page.letter.stringValue=="A" && page.title.stringValue=="Scan row A" && page.hint.stringValue==(first.supportsReverse ? "10 patches, in either direction":"10 patches, starting at A1") && page.key.stringValue=="Next: row B" && page.useAnyway.isHidden,"the band says which row to scan and what follows")
        try check(page.coverage.stringValue=="0 of \(session.progress.patchTotal) · \(mode)" && inside(page.coverage) && page.chartView.canChooseRow,"the compact band shows patch progress and the actual acquisition mode when the chart accepts row jumps")
        try check([page.letter,page.title,page.hint,page.key,page.scroll].allSatisfy(inside) && page.scroll.frame.height>=140 && page.letter.frame.height>=90,"the band and chart fit the room the page has in the workspace's smallest window")
        try check(page.skip.isEnabled && page.calibrate.isEnabled && !page.saveScan.isEnabled && page.commands.map(\.title)==["Skip Row","Calibrate…","Stop Scan"],"the scan's commands, in toolbar order")
        guard let save=descendants(host,NSButton.self).first(where:{$0.title=="Save Partial…"}) else{throw WorkError("Missing inline partial save.")}
        try check(!save.isEnabled && page.skip.window===host.window && inside(page.skip) && inside(save),"Skip Row must be visible before there are readings to save")
        try check(page.chartView.frames.count==8 && page.chartView.current=="A" && page.chartView.frames["A"]!.minY<page.chartView.frames["B"]!.minY,"each row has its place on the sheet, first on top")
        try scan("A");try scan("B")
        try wait("row C"){atMenu(session,"C")}
        let rowA=page.chartView.frames["A"]!,clip=page.scroll.contentView
        try wait("the sheet to bring row C to the middle"){abs(clip.bounds.midY-page.chartView.frames["C"]!.midY)<1.5}
        try check(rowA.maxY<clip.bounds.midY && page.chartView.marks["A"] == .read && page.chartView.marks["C"] == .unread,"read rows are marked and pass above the middle")
        let chartValue={page.chartView.accessibilityValue() as? String ?? ""}
        try check(page.chartView.accessibilityLabel()=="Chart" && chartValue()=="2 of 8 rows read. Current row C: not read","VoiceOver hears the chart as 'Chart' with '2 of 8 rows read. Current row C: not read', got '\(chartValue())'")
        session.send(" ")
        try wait("the retry of row C"){atMenu(session,"C") && session.progress.problem != nil}
        try check(page.title.stringValue=="Row C wasn’t read: the scan ended early" && page.key.stringValue=="Retrying automatically, attempt 1 of 1. Scan row C again." && page.chartView.marks["C"] == .failed && page.letter.textColor == .systemRed,"a misread is explained in place and retried")
        let trigger=simulated.id=="dtp51" ? "Trigger instrument switch to start reading.":"Trigger instrument switch or any other key to start:"
        try check(page.console.string.contains(trigger) && page.consoleLine.stringValue==trigger && !page.title.stringValue.contains("misread"),"chartread's own words stay in the console")
        try scan("C");try scan("D")
        try scan("E")
        try wait("the wrong-row question"){session.progress.waiting == .key}
        try check(page.title.stringValue=="That looked like row G, not row E" && !page.useAnyway.isHidden && page.useAnyway.title=="Keep as Row E" && page.letter.textColor == .systemOrange && page.key.stringValue=="Press Space to try again.","a wrong row waits for the person and offers Keep as Row E")
        page.useAnyway.performClick(nil)
        try wait("row F"){atMenu(session,"F")}
        try check(session.progress.marks["E"] == .kept && page.chartView.marks["E"] == .kept,"keeping the flagged values must mark the row as kept")
        try scan("F");try scan("G")
        try wait("the retry of row G"){atMenu(session,"G") && session.progress.problem != nil}
        try check(page.title.stringValue=="Row G wasn’t read: a patch read unevenly" && page.chartView.badPatch["G"]==nil,"an unnumbered warning must not mark a specific patch")
        _=page.skip.sendAction(page.skip.action,to:page.skip.target)
        try wait("row H"){atMenu(session,"H")}
        try check(page.chartView.marks["G"] == .failed && page.key.stringValue.contains("Row G skipped"),"a skipped row stays marked")
        try scan("H")
        try wait("the skipped row to come round again"){atMenu(session,"G")}
        host.layoutSubtreeIfNeeded()
        try check(page.hint.stringValue.contains("Save Partial") && save.isEnabled && !save.isHiddenOrHasHiddenAncestor &&
                  [save,page.skip].allSatisfy{inside($0) && $0.frame.width+1 >= $0.intrinsicContentSize.width},
                  "the skipped row should offer a visible partial save at minimum width")
        try check(chartValue()=="7 of 8 rows read, kept: E. Skipped or failed: G. Current row G: skipped or failed","the chart's value names E as kept and G as skipped or failed, got '\(chartValue())'")
        try check(page.subtitle=="chart.ti2 · 70 of 80 patches read (87%) · "+mode && abs(page.meter.doubleValue-0.875)<0.001,"progress for the window's subtitle and the meter under the band")
        try check(page.stepper.isEnabled && !page.nextUnread.isEnabled && inside(page.stepper) && inside(page.nextUnread) && page.stepper.convert(page.stepper.bounds,to:host).intersection(page.scroll.frame).isEmpty,"the row controls sit in the band, clear of the chart")
        let arrows=page.stepper.convert(page.stepper.bounds,to:host),next=page.nextUnread.convert(page.nextUnread.bounds,to:host)
        try check(arrows.maxX<=next.minX+1 && next.width+1>=page.nextUnread.intrinsicContentSize.width,"Next Unread keeps its full label beside the arrows in the narrow scan window")
        let chartView=page.chartView,rowB=chartView.frames["B"]!
        try check(chartView.row(at:NSPoint(x:rowB.midX,y:rowB.midY))=="B" && chartView.row(at:NSPoint(x:rowB.midX,y:-50))==nil,"a click finds the row under it")
        let point=chartView.convert(NSPoint(x:rowB.midX,y:rowB.midY),to:nil)
        let click=NSEvent.mouseEvent(with:.rightMouseDown,location:point,modifierFlags:[],timestamp:0,windowNumber:host.window!.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
        let menu=chartView.menu(for:click)
        try check(menu?.items.first?.title=="Go to Row B" && chartView.current != "B","opening row B's menu leaves the current row alone")
        menu?.performActionForItem(at:0)
        try wait("row B to be reached"){atMenu(session,"B")}
        try check(page.title.stringValue=="Row B was already scanned" && page.chartView.current=="B","a picked row is reached and shown as read")
        try check(chartValue().hasSuffix(". Current row B: read") && !chartValue().contains("is next"),"the chart's value ends 'Current row B: read' and never says 'is next', got '\(chartValue())'")
        page.view.keyDown(with:NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:0,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:125)!)
        try wait("the down arrow to center row C"){atMenu(session,"C") && abs(clip.bounds.midY-chartView.frames["C"]!.midY)<1.5}
        let rowD=chartView.frames["D"]!,before=clip.bounds
        let pick=chartView.convert(NSPoint(x:rowD.midX,y:rowD.midY),to:nil)
        try check(before.contains(NSPoint(x:rowD.midX,y:rowD.midY)),"row D is visible below the center before selection")
        chartView.mouseDown(with:NSEvent.mouseEvent(with:.leftMouseDown,location:pick,modifierFlags:[],timestamp:0,windowNumber:host.window!.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!)
        try wait("the click to select row D"){atMenu(session,"D")}
        RunLoop.current.run(until:Date().addingTimeInterval(0.2))
        try check(chartView.current=="D" && chartView.row(at:chartView.convert(pick,from:nil))=="D" &&
                  abs(clip.bounds.minY-before.minY)<1.5 && clip.bounds.minX==before.minX,"clicking a visible row must leave it under the pointer")
        try check(page.nextUnread.isEnabled,"A different unread row must be reachable from row D.")
        _=page.nextUnread.sendAction(page.nextUnread.action,to:page.nextUnread.target)
        try wait("Next Unread to return to row G"){atMenu(session,"G")}

        page.instrumentConsole.toggle();host.layoutSubtreeIfNeeded()
        try check(inside(page.console.enclosingScrollView!) && inside(page.entry) && page.scroll.frame.height>=140,"the console opens under the chart without pushing it out")
        let statusBar=page.instrumentConsole.bar
        let footerButtons=descendants(statusBar,NSButton.self)
        guard let device=footerButtons.first(where:{$0.accessibilityLabel()?.hasPrefix("Instrument status, ")==true}),
              let pop=footerButtons.first(where:{$0.accessibilityLabel()=="Pop out console"})
        else{throw WorkError("Console controls have no accessible names.")}
        let deviceFrame=device.convert(device.bounds,to:statusBar)
        try check(statusBar.bounds.maxX-deviceFrame.maxX>=16 && statusBar.bounds.height-deviceFrame.maxY>=8 && pop.image != nil,"the console controls have clearance from both window edges")
        page.instrumentConsole.togglePopOut()
        try check(page.consoleWindow?.isVisible==true && page.console.window===page.consoleWindow && page.consoleWindow?.title=="Scan Console","the console pops out to a window of its own")
        if let content=page.consoleWindow?.contentView {
            content.layoutSubtreeIfNeeded()
            let response=page.entry.convert(page.entry.bounds,to:content)
            try check(response.minX>=16 && response.minY>=8,"the detached response field has space below and beside it")
        }
        page.consoleWindow?.performClose(nil);host.layoutSubtreeIfNeeded()
        try check(page.consoleWindow==nil && page.console.window===host.window && inside(page.console.enclosingScrollView!),"closing that window docks the console again")
        page.instrumentConsole.toggle()
        try check(session.progress.holdsReadings && session.progress.unfinished,"seven rows read with one unread, expected holdsReadings and unfinished both true")
        guard let window=host.window else{throw WorkError("Missing scan window.")}
        window.orderFront(nil)
        save.performClick(nil)
        guard let sheet=window.attachedSheet,let content=sheet.contentView,
              descendants(content,NSButton.self).contains(where:{$0.title=="Save Partial Reading"}) else{throw WorkError("Missing partial save confirmation.")}
        window.endSheet(sheet,returnCode:.alertFirstButtonReturn)
    }
    try check(partial.outcome == .partial && partial.observations==70 && partial.exitStatus==0,"Finish saves the seven rows read as a partial scan, got \(partial.outcome) \(partial.observations)")
    let transcript=try String(contentsOf:first.log,encoding:.utf8)
    try check(transcript.contains("Done ? - At least one unread patch") && transcript.contains("Written session.ti3 file"),"the whole exchange is in the saved transcript")

    let unmarked=folder.appendingPathComponent("resumed unmarked")
    do{
        _=try ChartAcquisition(target:target,readings:first.raw,mode:mode,job:nil,previous:partial,folder:unmarked)
        throw WorkError("a resume of a stand-in's readings with no stand-in was started")
    }catch let error as WorkError where error.message==SimulatedInstrument.mismatch(true){}
    try check(!fm.fileExists(atPath:unmarked.path),"a refused resume, expected no folder at "+unmarked.lastPathComponent)
    let resumed=try ChartAcquisition(target:target,readings:first.raw,mode:mode,job:nil,previous:partial,folder:folder.appendingPathComponent("resumed"),simulating:simulated)
    let complete=try run(resumed){page,session,wait in
        try wait("the calibration question"){session.progress.answersKey}
        try check(session.progress.holdsReadings && session.progress.unfinished,"a resumed scan holds its earlier readings before any row is read, with row G unread, expected holdsReadings and unfinished both true")
        try check(page.chartView.marks.filter{$0.value == .read}.count==7 && page.chartView.marks["G"] == .unread,"a resumed scan opens with its saved rows marked read")
        session.anyKey()
        try wait("row G"){atMenu(session,"G")}
        session.send(" ")
        // The scripted row G failure resets each time the mock starts
        try wait("the retry of row G"){atMenu(session,"G") && session.progress.problem != nil}
        session.send(" ")
        try wait("every row read"){session.progress.allRead && session.progress.atStripMenu}
        try check(page.title.stringValue=="All rows scanned" && page.letter.textColor == .systemGreen && session.progress.unreadRows==0,"the end of the chart is said plainly")
        try check(!session.progress.unfinished,"every row read, expected unfinished false")
        guard let finish=descendants(page.view,NSButton.self).first(where:{$0.title=="Finish" && $0.isEnabled}) else{throw WorkError("Missing inline Finish after resuming.")}
        finish.performClick(nil)
    }
    try check(complete.outcome == .complete && complete.observations==80 && complete.priorReadingsSHA256==partial.rawSHA256,"the resumed scan completes the chart")
    let saved=try WorkTable.read(resumed.raw).first
    try check(saved?.simulated==true && complete.spectralBands==(simulated.spectral ? 36:0),"the saved readings are marked as never measured, with spectra only from a spectral instrument: \(complete.spectralBands) bands")
    var stage=ProjectMeasurements(target:try ProjectMeasurements.Input(WorkFile(id:UUID(),path:"chart.ti2",digest:try OpenWork.stream(target).digest),target,indexOnly:true))
    stage.selection=try ProjectMeasurements.Input(WorkFile(id:UUID(),path:"session.ti3",digest:complete.rawSHA256),resumed.raw)
    try check(stage.simulated && !stage.ready && stage.selection.map(stage.isComplete)==true,"complete readings from a stand-in are not ready to build from")
    do{
        _=try CandidateBuild(resumed.raw,reference:URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/AdobeRGB1998.icc"),matte:true,name:"Simulated",folder:folder.appendingPathComponent("build"))
        throw WorkError("a profile was built")
    }catch let error as WorkError{try check(error.message==SimulatedInstrument.refusal,"a build from a stand-in's readings is refused: "+error.message)}
    for patchFirst in [false,true] {
        let stem=patchFirst ? "patch first":"number first"
        let numbered=try ChartAcquisition(target:try scanFixtureChart(in:folder.appendingPathComponent(stem),numberFirst:true,patchFirst:patchFirst),readings:nil,mode:mode,job:nil,previous:nil,
            folder:folder.appendingPathComponent(stem+" scan"))
        let rowOne=try run(numbered){page,session,wait in
            try wait("the calibration question"){session.progress.answersKey}
            session.anyKey()
            try wait("row 1"){atMenu(session,"1")}
            try check(page.title.stringValue=="Scan row 1" && page.chartView.frames.count==8,"a numbered chart asks for row 1 with its 8 rows drawn, expected “Scan row 1” and 8 frames, got “\(page.title.stringValue)” and \(page.chartView.frames.count)")
            session.send(" ")
            try wait("row 2"){atMenu(session,"2")}
            session.finish()
        }
        try check(rowOne.outcome == .partial && rowOne.observations==10,"Finish after row 1 of a numbered chart saves its 10 readings, got \(rowOne.outcome) \(rowOne.observations)")
        let firstLocation=try WorkTable.read(numbered.raw).first.flatMap{table in table.fields.firstIndex(of:"SAMPLE_LOC").flatMap{table.rows.first?[$0]}}
        try check(firstLocation==(patchFirst ? "A1":"1A"),"the first saved reading keeps the selected strip's literal printed location")
        if patchFirst {
            let spot=folder.appendingPathComponent("one-spot.ti3")
            try PatchPlan.writeSubset(numbered.raw,rows:[0],to:spot)
            let next=try ChartAcquisition(target:numbered.folder.appendingPathComponent("session.ti2"),readings:spot,mode:mode,job:nil,previous:nil,
                folder:folder.appendingPathComponent("partial strip scan"),simulating:simulated)
            let saved=try run(next){_,session,wait in
                try wait("calibrate for partial row"){session.progress.answersKey};session.anyKey()
                try wait("chartread skipped a partially observed row"){atMenu(session,"2")}
                try check(session.progress.patchesRead==1 && session.progress.unreadRows==8,"the retained spot counts while row 1 still needs scanning")
                session.move(.previous);try wait("review partial row"){atMenu(session,"1")}
                session.move(.next);try wait("select row 2"){atMenu(session,"2")}
                session.send(" ");try wait("row 2 finished"){atMenu(session,"3")};session.finish()
            }
            let locations=try WorkTable.read(next.raw).first.flatMap{t in t.fields.firstIndex(of:"SAMPLE_LOC").map{c in Set(t.rows.map{$0[c]})}}
            try check(saved.observations==11 && locations==Set(["A1"]+("ABCDEFGHIJ".map{String($0)+"2"})),"resuming one spot and reading another strip must preserve exactly those 11 locations")
        }
    }
    print("Verified a scan on the page with a stand-in for the "+simulated.name+": calibration by key, automatic retry, keeping a row, an inconsistent row, Skip Row, the docking console, a partial save, its resumed completion and a refused build.")
}

private func verifyRecordedFiles(target:ProjectMeasurements.Input,files:TargetPrintFiles,legacy:PrintJobSnapshot)throws {
    var files=files,saved=[PrintJobSnapshot]()
    files.unlocated=["chart_2.tif"]
    var continuePrimary=false,returned:UUID?
    let view=PrintJobEditor.makeView(target:target,condition:legacy.condition,jobs:[legacy],printFiles:files,prepared:{editor in
        editor.continueEmphasis={continuePrimary=$0}
        editor.returnToReading=("Trial",{returned=$0})
    }){saved.append($0)}
    func checkBox(_ title:String)throws->NSButton {
        guard let box=descendants(view,NSButton.self).first(where:{$0.title==title}) else{throw WorkError("Missing printed file choice for "+title)}
        return box
    }
    let first=try checkBox("chart.tif"),second=try checkBox("chart_2.tif")
    guard let mark=descendants(view,NSTextField.self).first(where:{$0.accessibilityLabel()=="Print name or mark (optional)"}),
          let media=descendants(view,NSTextField.self).first(where:{$0.accessibilityLabel()=="Media setting"}),
          let submit=descendants(view,NSButton.self).first(where:{$0.title=="Record printed job"}),
          let menu=descendants(view,NSPopUpButton.self).first(where:{$0.accessibilityLabel()=="Recorded print job"}) else{throw WorkError("Missing print mark, media setting, history or record action.")}
    for width:CGFloat in [1160,770] {
        view.setFrameSize(NSSize(width:width,height:730));view.layoutSubtreeIfNeeded()
        let ticket=mark.convert(mark.bounds,to:view),setting=media.convert(media.bounds,to:view)
        let aligned=width==770 ? abs(ticket.minX-setting.minX)<1:setting.minX>ticket.maxX+20
        try acquisitionCheck(aligned && setting.width>=300 && setting.maxX<=width-16,
            "Print form at \(width) pt has a misplaced media field \(setting) beside \(ticket).")
    }
    func submitPrint()throws->PrintJobSnapshot {
        let count=saved.count,deadline=Date().addingTimeInterval(5)
        _=submit.sendAction(submit.action,to:submit.target)
        while saved.count==count && Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
        guard saved.count==count+1,let latest=saved.last else{throw WorkError("A print record did not save exactly once.")}
        return latest
    }
    try acquisitionCheck(submit.bezelColor == .controlAccentColor && !continuePrimary,"only Record should be prominent for a new print")
    try acquisitionCheck(files.expectedCount==2 && first.state == .on && second.state == .on,"missing pages stay explicit in the original target selection")
    _=submit.sendAction(submit.action,to:submit.target)
    try acquisitionCheck(saved.isEmpty && descendants(view,NSTextField.self).contains{$0.stringValue.contains("Some print files are missing.")},"selected missing page blocks saving")
    second.performClick(nil);first.performClick(nil)
    try acquisitionCheck(!submit.isEnabled,"empty checkbox selection requires an explicit file choice")
    first.performClick(nil)
    try acquisitionCheck(submit.isEnabled && descendants(view,NSTextField.self).contains{$0.stringValue=="1 of 2 files selected"},"count reflects just the printed subset")
    mark.stringValue="  "
    let original=try submitPrint()
    try acquisitionCheck(original.name=="Print 2" && original.mark.isEmpty && original.expectedFileNames==["chart.tif","chart_2.tif"] && original.pages==Array(files.expected.values),"blank mark falls back to the next print number with all expected names and only the chosen checksum")
    let back=try checkBox("Return to Trial…")
    try acquisitionCheck(submit.bezelColor==nil && continuePrimary && !back.isHidden,"saved print did not promote Continue or show Return")
    _=back.sendAction(back.action,to:back.target)
    try acquisitionCheck(returned==original.id,"Return did not select the newly saved print")
    guard let fixed=descendants(view,NSTextField.self).first(where:{$0.accessibilityLabel()=="Ink Usage"}),
          fixed.isSelectable,!fixed.isEditable,!fixed.isBezeled,fixed.isEnabled,
          fixed.stringValue==original.condition["inkUsage"] else{throw WorkError("Recorded ink usage did not remain readable and selectable.")}
    mark.stringValue="  PS-14 B  "
    (mark as? LiveTextField)?.changed?(mark.stringValue)
    try acquisitionCheck(submit.bezelColor == .controlAccentColor && !continuePrimary && back.isHidden,"an edit retained stale navigation over Save")
    let named=try submitPrint()
    try acquisitionCheck(named.name=="PS-14 B" && named.id==original.id && named.pages==original.pages && named.printed==original.printed && named.conditionID==original.conditionID && menu.titleOfSelectedItem?.hasPrefix("PS-14 B") == true,"editing a mark preserves the physical job, file evidence and settings")
    mark.stringValue=""
    let cleared=try submitPrint()
    let restored=try JSONDecoder().decode(PrintJobSnapshot.self,from:JSONEncoder().encode(cleared))
    try acquisitionCheck(restored==original,"clearing a mark restores the original numbered record across a round trip")
    let reopened=try JSONDecoder().decode(PrintJobSnapshot.self,from:JSONEncoder().encode(legacy))
    try acquisitionCheck(reopened.mark==legacy.name && reopened.expectedFileNames==nil,"legacy labels and unknown original file counts survive")
}

func verifyAcquisitionWorkflow(in root:URL)throws {
    try verifyChartreadReader()
    try verifyScanProgress()
    try verifyScanChart(in:root.appendingPathComponent("Scan chart"))
    let fm=FileManager.default
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    func path(_ name:String)->URL{root.appendingPathComponent(name)}
    let fields="SAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B"
    func chart(_ measured:Bool,_ count:Int,mode:String="M1",filter:String?=nil)->String {
        let coords=["1 A1 0 0 0","2 A2 100 100 100"]
        let values=[" 2 3 1 4 3"," 91 95 78 87 88"]
        let headers=measured ? ["CTI3","DEVICE_CLASS OUTPUT",filter.map{"INSTRUMENT_FILTER \""+$0+"\""} ?? "MEASUREMENT_CONDITION "+mode,"SPECTRAL_BANDS 2","SPECTRAL_START_NM 380","SPECTRAL_END_NM 390"]:["CTI2"]
        let names=fields+(measured ? " XYZ_X XYZ_Y XYZ_Z SPEC_380 SPEC_390":"")
        let format=["NUMBER_OF_FIELDS "+(measured ? "10":"5"),"BEGIN_DATA_FORMAT",names,"END_DATA_FORMAT","NUMBER_OF_SETS "+String(count),"BEGIN_DATA"]
        let lines=(0..<count).map{coords[$0]+(measured ? values[$0]:"")}
        return (headers+format+lines+["END_DATA",""]).joined(separator:"\n")
    }
    let targetURL=path("chart.ti2"),mock=path("instrument")
    try Data(chart(false,2).utf8).write(to:targetURL)
    let target=WorkFile(id:UUID(),path:"chart.ti2",digest:try OpenWork.stream(targetURL).digest)
    func declared(_ text:String)throws->String?{ChartAcquisition.declaredMode(try WorkTable.read(Data(text.utf8)).first!)}
    for (filter,expected) in [("UVCUT","M2"),("POLARIZED","M3")] {
        let mode=try declared(chart(true,2,filter:filter))
        try acquisitionCheck(mode==expected,"INSTRUMENT_FILTER "+filter+", expected "+expected+", got "+(mode ?? "nil"))
    }
    let d65=try declared(chart(true,2,filter:"D65"))
    try acquisitionCheck(d65==nil,"INSTRUMENT_FILTER D65, expected no condition, got "+(d65 ?? "nil"))
    let unlabeled=try declared(chart(true,2).replacingOccurrences(of:"MEASUREMENT_CONDITION M1\n",with:""))
    try acquisitionCheck(unlabeled==nil,"no condition keyword, expected no condition, got "+(unlabeled ?? "nil"))
    let labeled=try declared(chart(true,2))
    try acquisitionCheck(labeled=="M1","MEASUREMENT_CONDITION M1, expected M1, got "+(labeled ?? "nil"))
    let uvURL=path("uvcut.ti3");try Data(chart(true,2,filter:"UVCUT").utf8).write(to:uvURL)
    try acquisitionCheck((try? ChartAcquisition(target:targetURL,readings:uvURL,mode:"M1",job:nil,previous:nil,folder:path("uvcut-as-M1")))==nil,"resuming UVCUT readings as M1, expected a refusal")
    let uvResume=try ChartAcquisition(target:targetURL,readings:uvURL,mode:"M2",job:nil,previous:nil,folder:path("uvcut-as-M2"))
    try acquisitionCheck(uvResume.mode=="M2","resuming UVCUT readings as M2, expected mode M2, got "+uvResume.mode)
    let uvBuiltIn=try ChartAcquisition(target:targetURL,readings:uvURL,mode:"M2",job:nil,previous:nil,folder:path("uvcut-built-in"),device:"usb:/bus0/dev1/ (GretagMacbeth i1 Pro)")
    try acquisitionCheck(uvBuiltIn.arguments==["-v","-r","session"],"resuming UVCUT readings on the i1 Pro that made them, expected no filter request, got \(uvBuiltIn.arguments)")
    let m3URL=path("polarized.ti3");try Data(chart(true,1,filter:"POLARIZED").utf8).write(to:m3URL)
    let m3Resume=try ChartAcquisition(target:targetURL,readings:m3URL,mode:"M3",job:nil,previous:nil,folder:path("polarized-resume"),device:"usb1: (X-Rite i1 Pro 3)")
    try acquisitionCheck(m3Resume.arguments==["-v","-r","-Fp","session"],"resuming a polarized chart lost M3")
    let refusal="Setting requested filter not supported by instrument\n"
    try Data(refusal.utf8).write(to:m3Resume.log)
    let refused=try m3Resume.finish(status:0)
    try acquisitionCheck(refused.outcome == .interrupted && refused.message.contains("unchanged") && refused.rawSHA256==m3Resume.previousSHA,"M3 refusal lost earlier readings")
    let condition=Dictionary(uniqueKeysWithValues:PrintJobSnapshot.fields.map{($0.0,"Recorded "+$0.1)})
    var job=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:target.digest!,name:"Sheet A",condition:condition,pages:[],inspection:"Test")
    job.condition["inkUsage"]=nil;try acquisitionCheck(job.conditionID==nil && job.missing==["Ink Usage"],"unknown lock setting")
    job=try job.fillingMissing(["inkUsage":"Recorded Ink Usage"],pages:[],inspection:"Test")
    try acquisitionCheck(job.conditionID?.count==64,"resolved condition")
    var legacyPaperJob=job
    legacyPaperJob.condition.removeValue(forKey:"paperManufacturer")
    let paperJob=try legacyPaperJob.fillingMissing(["paperManufacturer":"Maker A"],pages:[],inspection:"Test")
    let otherPaper=paperJob.condition.merging(["paperManufacturer":"Maker B"]){_,new in new}
    try acquisitionCheck(legacyPaperJob.missing.isEmpty && legacyPaperJob.conditionID==paperJob.conditionID,"an optional paper manufacturer preserves existing print condition receipts")
    try acquisitionCheck(!PrintJobSnapshot.conflict(legacyPaperJob.condition,paperJob.condition) && PrintJobSnapshot.conflict(paperJob.condition,otherPaper),"known paper manufacturers distinguish otherwise identical print conditions")
    try acquisitionCheck((try? job.fillingMissing(["inkUsage":"changed"],pages:[],inspection:""))==nil,"immutable printed setting")
    let printableURL=path("chart.tif")
    try Data("Disposable print file".utf8).write(to:printableURL)
    let printableDigest=try OpenWork.stream(printableURL).digest
    let sumsURL=path("SHA256SUMS")
    try Data((printableDigest+"  chart.tif\n").utf8).write(to:sumsURL)
    let targetPrintFiles=try ChartAssets.designs(in:root,project:UUID(),index:0).first{$0.file.name==target.name}!.printFiles
    try verifyRecordedFiles(target:ProjectMeasurements.Input(target,targetURL),files:targetPrintFiles,legacy:job)
    func recordPrintJob(_ choice:String?)throws->PrintJobSnapshot {
        var saved=[PrintJobSnapshot](),saves=0
        let view=PrintJobEditor.makeView(target:try ProjectMeasurements.Input(target,targetURL),condition:condition,jobs:[],printFiles:targetPrintFiles){job in
            saves+=1;if let index=saved.firstIndex(where:{$0.id==job.id}) {saved[index]=job}else{saved.append(job)}
        }
        guard let raster=descendants(view,NSPopUpButton.self).first(where:{$0.accessibilityLabel()=="Printed files"}) else{throw WorkError("A new print job has no Printed files pop-up.")}
        try acquisitionCheck(raster.itemTitles==["Target’s pages (1)","Other Files…","Not recorded"],"Printed files choices for a target with one page, expected Target’s pages (1), Other Files… and Not recorded, got \(raster.itemTitles)")
        try acquisitionCheck(raster.titleOfSelectedItem=="Target’s pages (1)","Printed files on a new job, expected Target’s pages (1), got "+(raster.titleOfSelectedItem ?? "nil"))
        if let choice {
            raster.selectItem(withTitle:choice);_=raster.sendAction(raster.action,to:raster.target)
            try acquisitionCheck(descendants(view,NSTextField.self).contains{$0.stringValue=="Print files not recorded."},"after choosing Not recorded, expected the line Print files not recorded.")
        }
        descendants(view,NSTextField.self).first{$0.placeholderString=="Name or print-job ticket"}?.stringValue="Raster sheet"
        guard let record=descendants(view,NSButton.self).first(where:{$0.title=="Record printed job"}) else{throw WorkError("A new print job has no Record printed job button.")}
        _=record.sendAction(record.action,to:record.target)
        func waitForSave(_ count:Int){
            let until=Date().addingTimeInterval(5)
            while saves<count && Date()<until {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
        }
        waitForSave(1)
        try acquisitionCheck(saves==1,"Record printed job, expected one save within 5 s, got \(saves)")
        guard let selector=descendants(view,NSPopUpButton.self).first(where:{$0.accessibilityLabel()=="Recorded print job"}) else{throw WorkError("A print job page has no Recorded print job pop-up.")}
        try acquisitionCheck(selector.numberOfItems==2,"job menu after Record printed job, expected two items, got \(selector.itemTitles)")
        try acquisitionCheck(selector.indexOfSelectedItem==1,"job menu after Record printed job, expected the recorded job (item 2) selected, got item \(selector.indexOfSelectedItem+1)")
        guard let again=descendants(view,NSButton.self).first(where:{$0.title=="Save changes"}) else{throw WorkError("After Record printed job, expected the button to read Save changes.")}
        _=again.sendAction(again.action,to:again.target)
        waitForSave(2)
        try acquisitionCheck(saves==2,"a second click on the recorded job, expected a second save within 5 s, got \(saves) saves")
        try acquisitionCheck(saved.count==1,"two clicks on Record printed job, expected one job, got \(saved.count)")
        return saved[0]
    }
    let rasterless=try recordPrintJob("Not recorded")
    try acquisitionCheck(rasterless.pages.isEmpty,"a job recorded with Printed files Not recorded, expected no pages, got \(rasterless.pages)")
    let targetRaster=try recordPrintJob(nil)
    try acquisitionCheck(targetRaster.pages.count==1,"a job recorded on the default Printed files, expected one page, got \(targetRaster.pages.count)")
    try acquisitionCheck(targetRaster.pages.first?.sha256==printableDigest,"a print record identifies the file sent to the printer")
    try Data("Substitute printable page".utf8).write(to:printableURL)
    let rediscovered=try ChartAssets.designs(in:root,project:UUID(),index:0).first{$0.file.name==target.name}!.printFiles
    try acquisitionCheck((try? PrintJobSnapshot.readPages(rediscovered.pages,targetPages:rediscovered.expected))==nil,"the original manifest rejects a replacement under the same page name")
    let substitute=try PrintJobSnapshot.readPages([printableURL],targetPages:nil)
    try acquisitionCheck(substitute.first?.sha256==OpenWork.stream(printableURL).digest && substitute != targetRaster.pages,"Other Files records the actual substitute")
    var unfilled=job;unfilled.condition["inkUsage"]=nil
    let unfilledView=PrintJobEditor.makeView(target:try ProjectMeasurements.Input(target,targetURL),condition:condition,jobs:[unfilled],printFiles:targetPrintFiles){_ in}
    guard let unfilledSelector=descendants(unfilledView,NSPopUpButton.self).first(where:{$0.accessibilityLabel()=="Recorded print job"}) else{throw WorkError("A print job page has no Recorded print job pop-up.")}
    unfilledSelector.selectItem(at:1);_=unfilledSelector.sendAction(unfilledSelector.action,to:unfilledSelector.target)
    let printFields=descendants(unfilledView,NSTextField.self)
    let unfilledText=printFields.map(\.stringValue)
    try acquisitionCheck(printFields.contains{
        $0.stringValue=="1 print detail is missing. Fill in blank fields to complete the record." &&
        $0.toolTip=="Ink Usage" && $0.accessibilityHelp()=="Ink Usage" && !$0.isHiddenOrHasHiddenAncestor
    },"the saved print must identify the one missing detail, Ink Usage, in help and accessibility")
    try acquisitionCheck(printFields.contains{
        $0 is LiveTextField && $0.accessibilityLabel()=="Ink Usage" && $0.stringValue.isEmpty && $0.isEnabled && $0.isEditable && !$0.isHiddenOrHasHiddenAncestor
    },"missing Ink Usage must be blank and editable")
    try acquisitionCheck(!unfilledText.contains{$0.contains("Release")},"a saved job with no Ink Usage, expected no text containing Release, got \(unfilledText.filter{$0.contains("Release")})")
    try acquisitionCheck(descendants(unfilledView,NSButton.self).contains{$0.accessibilityLabel()=="About Printed at"},"a print job page, expected a button labeled About Printed at beside Printed at")
    let draftWindow=NSWindow(contentRect:NSRect(x:0,y:0,width:650,height:570),styleMask:[.titled],backing:.buffered,defer:false)
    var printEditor:PrintJobEditor?,continuedFromPrint=false,denyWrite=true,written=[PrintJobSnapshot]()
    let draftView=PrintJobEditor.makeView(target:try ProjectMeasurements.Input(target,targetURL),condition:condition,jobs:[unfilled],printFiles:TargetPrintFiles(),prepared:{printEditor=$0}){record in
        if denyWrite {throw WorkError("Print fixture destination unavailable")}
        written.append(record)
    }
    draftWindow.contentView=draftView;draftWindow.orderFront(nil);defer{draftWindow.orderOut(nil)}
    guard let printEditor,let jobMenu=descendants(draftView,NSPopUpButton.self).first(where:{$0.accessibilityLabel()=="Recorded print job"}),
          let draftLabel=descendants(draftView,NSTextField.self).first(where:{$0.placeholderString=="Name or print-job ticket"}) else{throw WorkError("Missing print draft controls.")}
    func waitForPrint(_ test:()->Bool)throws {
        let deadline=Date().addingTimeInterval(5)
        while !test(),Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.015))}
        try acquisitionCheck(test(),"the print editor did not reach the expected state")
    }
    draftLabel.stringValue="Cotton rag · dry sheet"
    jobMenu.selectItem(at:1);_=jobMenu.sendAction(jobMenu.action,to:jobMenu.target)
    guard let cancel=draftWindow.attachedSheet else{throw WorkError("Changing print discarded the draft without asking.")}
    draftWindow.endSheet(cancel,returnCode:.alertThirdButtonReturn)
    try waitForPrint{draftWindow.attachedSheet==nil}
    try acquisitionCheck(jobMenu.indexOfSelectedItem==0 && draftLabel.stringValue=="Cotton rag · dry sheet","Cancel must preserve the print draft and original selection")
    for firstAttempt in [true,false] {
        denyWrite=firstAttempt
        try acquisitionCheck(!printEditor.approveLeaving(in:draftWindow,then:{continuedFromPrint=true}),"leaving a dirty print must wait for a decision")
        guard let prompt=draftWindow.attachedSheet else{throw WorkError("Missing print save prompt.")}
        draftWindow.endSheet(prompt,returnCode:.alertFirstButtonReturn)
        if firstAttempt {
            try waitForPrint{descendants(draftView,NSTextField.self).contains{
                $0.stringValue.contains("Cotton rag · dry sheet") && $0.stringValue.contains("Print fixture destination unavailable")
            }}
            try acquisitionCheck(!continuedFromPrint && written.isEmpty && draftLabel.stringValue=="Cotton rag · dry sheet","a failed save lost the draft or continued navigation")
        }else{
            try waitForPrint{continuedFromPrint}
            try acquisitionCheck(written.map(\.name)==["Cotton rag · dry sheet"],"Retry must save the same print once")
        }
    }
    let executable="""
    #!/bin/sh
    [ -t 0 ] && [ -t 1 ] || exit 71
    case "$*" in
      "-v -F5 session"|"-v -Fn session") [ ! -e session.ti3 ] || exit 72 ;;
      "-v -r -F5 session") [ -s session.ti3 ] || exit 73 ;;
      *) exit 74 ;;
    esac
    echo "Synthetic calibration and strip check"
    if [ -f response.ti3 ]; then /bin/cp response.ti3 session.ti3 || exit 75; fi
    echo "Synthetic instrument finished"
    if [ -f interrupted ]; then echo "chartread: Error - Connection dropped"; exit 7; fi
    exit 0
    """
    try Data(executable.utf8).write(to:mock);try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:mock.path)
    func simulate(_ prepared:ChartAcquisition,output:String?,interrupt:Bool=false)throws->AcquisitionAttempt {
        if let output {try Data(output.utf8).write(to:prepared.folder.appendingPathComponent("response.ti3"))}
        if interrupt{try Data().write(to:prepared.folder.appendingPathComponent("interrupted"))}
        var result:Result<AcquisitionAttempt,Error>?
        let session=try ScanSession(acquisition:prepared,progress:ScanProgress(rows:[],patches:[:],policy:ScanRetryPolicy()),executable:mock){result=$0}
        // Block the main queue to model a close request between process exit and result delivery
        let exitDeadline=Date().addingTimeInterval(3)
        while session.task.isRunning && Date()<exitDeadline {Thread.sleep(forTimeInterval:0.005)}
        try acquisitionCheck(!session.task.isRunning && session.isRunning && result==nil,"the workspace released chartread before its result could be retained")
        let until=Date().addingTimeInterval(15)
        while result==nil && Date()<until {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
        guard let result else{session.stop();throw WorkError("The simulated instrument did not exit.")}
        var feedback=""
        session.onOutput={feedback+=$0}
        session.send(" ")
        try acquisitionCheck(feedback.contains("Couldn’t send") && feedback.contains("chartread"),"a closed scan console dropped a command without reporting it")
        let text=try String(contentsOf:prepared.log,encoding:.utf8)
        try acquisitionCheck(text.contains("Synthetic calibration and strip check") && text.contains("Synthetic instrument finished"),"complete pseudo-terminal transcript")
        return try result.get()
    }
    let usage=" -v              Verbose mode\n -c listno       Set communication port from the following list (default 1)\n    1 = '/dev/cu.Bluetooth-Incoming-Port'\n    2 = 'usb:/bus0/dev1/ (X-Rite i1 Pro 3)'\n -t               Use transmission measurement mode\n"
    let ports=InstrumentPort.listed(in:usage),none=InstrumentPort.listed(in:usage.replacingOccurrences(of:"    1 = '/dev/cu.Bluetooth-Incoming-Port'\n    2 = 'usb:/bus0/dev1/ (X-Rite i1 Pro 3)'\n",with:""))
    try acquisitionCheck(ports==["/dev/cu.Bluetooth-Incoming-Port","usb:/bus0/dev1/ (X-Rite i1 Pro 3)"],"the port list under -c listno, expected its two quoted entries in order, got \(ports)")
    try acquisitionCheck(none.isEmpty,"a -c listno line with no entries under it, expected no ports, got \(none)")
    let ported=try ChartAcquisition(target:targetURL,readings:nil,mode:"M1",job:job,previous:nil,folder:path("ported"),port:2)
    try acquisitionCheck(ported.arguments==["-v","-c","2","-F5","session"],"a chosen port, expected chartread -v -c 2 -F5 session, got \(ported.arguments)")
    let portedLog=try String(contentsOf:ported.log,encoding:.utf8)
    try acquisitionCheck(portedLog.hasPrefix("chartread -v -c 2 -F5 session\n"),"chartread.log's first line, expected chartread -v -c 2 -F5 session, got \(portedLog)")
    let first=try ChartAcquisition(target:targetURL,readings:nil,mode:"M1",job:job,previous:nil,folder:path("first"))
    try acquisitionCheck(first.arguments==["-v","-F5","session"],"no port chosen, expected chartread -v -F5 session as the scripted instrument takes it, got \(first.arguments)")
    let partial=try simulate(first,output:chart(true,1),interrupt:true)
    try acquisitionCheck(partial.outcome == .partial && partial.observations==1 && partial.spectralBands==2 && partial.exitStatus==7,"interrupted first scan with spectra")
    var interruptedDisplay=ScanProgress(rows:[],patches:[:],policy:ScanRetryPolicy())
    interruptedDisplay.ended(.success(partial))
    let advice=interruptedDisplay.completion?.hint ?? ""
    try acquisitionCheck(["Connection dropped","status 7","Continue Reading"].allSatisfy(advice.contains),"the failed scan lost the instrument diagnosis or recovery step")
    let project=ProfileProject(id:UUID(),name:String(repeating:"👩‍🔬",count:64))
    var work=OpenWork(record:WorkRecord(name:"Instrument test",files:[target],project:project.id,printJobs:[job]),urls:[target.id:targetURL])
    let raw=try work.retain(partial,acquisition:first,target:target,prior:nil)
    let package=path(UUID().uuidString+".lightpresswork")
    try work.keep(to:package,staging:path("copy-one"),progress:Progress())
    work=try OpenWork.package(package)
    let previous=work.record.acquisition(for:raw),priorURL=try work.url(raw),priorHash=try OpenWork.stream(priorURL).digest
    try acquisitionCheck(previous?.printJobID==job.id && previous?.rawSHA256==priorHash,"reopened sheet, session and raw identity")
    let preflight=try WorkInspector(work:work,library:root,projects:{[]},didKeep:{_,_,_ in},window:draftWindow)
    preflight.preferredPrint={job.id}
    for reading in [nil,raw] as [WorkFile?] {
        var prepared:ChartAcquisition?
        preflight.prepareScan(target,reading,port:2,device:ports[1]){prepared=$0}
        guard let sheet=draftWindow.attachedSheet,let content=sheet.contentView,
              let mode=descendants(content,NSPopUpButton.self).first(where:{$0.accessibilityLabel()=="Measurement condition"}) else{
            throw WorkError("The chart reading sheet has no measurement condition.")
        }
        let choices=reading==nil ? [ChartAcquisition.native,"M0","M1","M2","M3"]:["M1"]
        try acquisitionCheck(mode.titleOfSelectedItem=="M1" && mode.itemTitles==choices && mode.isEnabled==(reading==nil),"a new scan offers the native and supported conditions; a resumed scan retains its recorded condition")
        for choice in choices {
            if mode.isEnabled {mode.selectItem(withTitle:choice);_=mode.sendAction(mode.action,to:mode.target)}
            sheet.layoutIfNeeded()
            let guidance=choice=="M3" ? "M3 cuts glare and UV. Fit the i1Pro 3 Plus polarizer before calibration and keep it on. Patches must be at least 16 mm wide and 20 mm long with the sensor ruler, or 22 mm long freehand.":SpotSurface.explain(choice)
            let comparison=reading==nil ? "For comparisons, match the reference condition.":"Continue with “M1” to match the rows already measured."
            let visible=descendants(content,NSTextField.self).filter{!$0.isHiddenOrHasHiddenAncestor}
            guard let note=visible.first(where:{$0.stringValue==guidance}),
                  let hint=visible.first(where:{$0.stringValue==comparison && $0.accessibilityLabel()=="Hint"}) else{
                throw WorkError("The scan sheet did not explain the selected condition "+choice)
            }
            if choice != ChartAcquisition.native {
                try acquisitionCheck(mode.selectedItem?.subtitle?.contains(choice=="M3" ? "polarizer required":"no polarizer")==true,"missing polarizer guidance in the menu for "+choice)
            }
            let help=guidance+" "+comparison
            try acquisitionCheck(mode.accessibilityHelp()==help && mode.selectedItem?.toolTip==help &&
                abs(note.alignmentRect(forFrame:note.bounds).width-note.preferredMaxLayoutWidth)<1,
                "the scan menu and accessibility help must include the guidance and comparison for "+choice)
            for field in [note,hint] {
                let draw=field.cell!.drawingRect(forBounds:field.bounds)
                let required=field.attributedStringValue.boundingRect(with:NSSize(width:draw.width,height:1000),options:[.usesLineFragmentOrigin,.usesFontLeading]).height
                try acquisitionCheck(content.bounds.contains(field.convert(field.bounds,to:content)) && draw.width>0 && draw.height>=ceil(required)-1,
                    "the scan sheet clips “\(field.stringValue)” for "+choice)
            }
        }
        draftWindow.endSheet(sheet,returnCode:.alertFirstButtonReturn)
        try waitForPrint{prepared != nil}
        try acquisitionCheck(prepared?.mode==choices.last,"the scan uses the condition explained on the sheet")
        if reading==nil {
            try acquisitionCheck(prepared?.arguments==["-v","-c","2","-Fp","session"],"the generic i1 Pro 3 port lost the selected M3 filter")
        }
    }
    try acquisitionCheck((try? ChartAcquisition(target:targetURL,readings:priorURL,mode:"M0",job:job,previous:previous,folder:path("wrong-mode")))==nil,"wrong measurement condition")
    let altered=path("different.ti2");try Data((chart(false,2)+"\n").utf8).write(to:altered)
    try acquisitionCheck((try? ChartAcquisition(target:altered,readings:priorURL,mode:"M1",job:job,previous:previous,folder:path("wrong-chart")))==nil,"wrong chart identity")
    var standIn:String?
    do{_=try ChartAcquisition(target:targetURL,readings:priorURL,mode:"M1",job:job,previous:previous,folder:path("stand-in"),simulating:SimulatedInstrument.all.first)}catch{standIn=error.localizedDescription}
    try acquisitionCheck(standIn==SimulatedInstrument.mismatch(false) && !fm.fileExists(atPath:path("stand-in").path),"a stand-in resuming measured readings, expected “"+SimulatedInstrument.mismatch(false)+"” and no folder, got “"+(standIn ?? "no error")+"”")
    let retry=try ChartAcquisition(target:targetURL,readings:priorURL,mode:"M1",job:job,previous:previous,folder:path("retry"))
    let unchanged=try simulate(retry,output:nil,interrupt:true)
    try acquisitionCheck(unchanged.outcome == .interrupted && ["Connection dropped","status 7","unchanged"].allSatisfy(unchanged.message.contains),"a failed resume must preserve its error and the previous scan")
    _=try work.retain(unchanged,acquisition:retry,target:target,prior:raw)
    let resume=try ChartAcquisition(target:targetURL,readings:priorURL,mode:"M1",job:job,previous:previous,folder:path("resume"))
    let completed=try simulate(resume,output:chart(true,2))
    try acquisitionCheck(completed.outcome == .complete && completed.observations==2 && completed.priorReadingsSHA256==priorHash,"completed resume including original partial")
    try acquisitionCheck(try OpenWork.stream(priorURL).digest==priorHash,"immutable partial after retry")
    let final=try work.retain(completed,acquisition:resume,target:target,prior:raw)
    let scanned=completed.date.formatted(date:.abbreviated,time:.shortened)
    let titled=WorkRecord.readingsTitle(final,among:[work.record]),wanted="Reading from "+scanned+" · Sheet A, printed "+job.printed.formatted(date:.abbreviated,time:.shortened)
    try acquisitionCheck(titled==wanted,"a scan's readings named by date and print, expected “\(wanted)”, got “\(titled)”")
    var unrecorded=work.record;unrecorded.printJobs=nil
    let unknown=WorkRecord.readingsTitle(final,among:[unrecorded])
    try acquisitionCheck(unknown=="Reading from "+scanned+" · print job unknown","a scan whose print job is not recorded, expected “Reading from \(scanned) · print job unknown”, got “\(unknown)”")
    let plain=WorkRecord.readingsTitle(target,among:[work.record])
    try acquisitionCheck(plain=="chart.ti2","a file no scan made keeps its name, expected “chart.ti2”, got “\(plain)”")
    let wrong=try ChartAcquisition(target:targetURL,readings:nil,mode:"M1",job:job,previous:nil,folder:path("bad-result"))
    let invalid=try simulate(wrong,output:chart(true,1,mode:"M0"))
    let quarantine=try work.retain(invalid,acquisition:wrong,target:target,prior:nil)
    try acquisitionCheck(invalid.outcome == .invalid && quarantine.ext=="bin","retain wrong-mode bytes outside accepted readings")
    let failedFull=try ChartAcquisition(target:targetURL,readings:nil,mode:"M1",job:job,previous:nil,folder:path("failed-full"))
    var failedFile=chart(true,2);failedFile=failedFile.replacingOccurrences(of:"91 95 78",with:"90 95 78")
    let observed=try simulate(failedFull,output:failedFile,interrupt:true)
    let fullButInterrupted=try work.retain(observed,acquisition:failedFull,target:target,prior:nil)
    var stage=ProjectMeasurements(target:try ProjectMeasurements.Input(target,targetURL,indexOnly:true))
    stage.selection=try ProjectMeasurements.Input(fullButInterrupted,work.url(fullButInterrupted))
    stage.unfinishedScans=AcquisitionAttempt.unfinishedHashes(work.record.acquisitionAttempts ?? [])
    try acquisitionCheck(observed.observations==2 && observed.outcome == .partial && !stage.ready,"a failed exit with every row remains resumable and blocks Build")
    do{try work.record.requireCompletedScan(fullButInterrupted,sha256:observed.rawSHA256);throw WorkError("A failed full scan could be built.")}catch let e as WorkError{try acquisitionCheck(e.message.contains("Continue Reading"),"direct build rejects failed full scan")}
    var afterDrying=try ChartAcquisition(target:targetURL,readings:nil,mode:"M0",job:job,previous:nil,folder:path("after-drying"))
    afterDrying.name="After drying"
    let dryAttempt=try simulate(afterDrying,output:chart(true,2,mode:"M0"))
    let dryFile=try work.retain(dryAttempt,acquisition:afterDrying,target:target,prior:nil)
    let loose=try ChartAcquisition(target:targetURL,readings:nil,mode:"M1",job:nil,previous:nil,folder:path("loose-sheet"))
    let looseAttempt=try simulate(loose,output:chart(true,2))
    let looseFile=try work.retain(looseAttempt,acquisition:loose,target:target,prior:nil)
    let newPackage=path(UUID().uuidString+".lightpresswork")
    try work.keep(to:newPackage,staging:path("copy-two"),progress:Progress())
    let retained=try OpenWork.package(newPackage),origin=path("project"),exports=path("exports"),emptyLibrary=path("library")
    for dir in [origin,exports,emptyLibrary]{try fm.createDirectory(at:dir,withIntermediateDirectories:false)}
    let exportTitle=project.title
    let export=ProjectFolderExport(source:origin,name:exportTitle,imports:[(newPackage,retained.record)],targets:[],revisions:[],projectRecord:{_,_ in try JSONEncoder().encode(project)})
    let portable=try export.write(in:exports)
    try acquisitionCheck(exportTitle.hasPrefix(portable.lastPathComponent) && portable.lastPathComponent.utf8.count<=120,"the export keeps a portable prefix of a long Unicode title")
    let locations=WorkspaceLocations(legacy:emptyLibrary,defaults:appPreferences)
    let destination=locations.destination(project,in:emptyLibrary)
    _=try ProjectFolderExport.restore(portable,in:emptyLibrary,projectDirectory:destination)
    let restoredProject=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:destination.appendingPathComponent("project.json")))
    try acquisitionCheck(restoredProject.title==exportTitle,"a named workspace folder restores the full project title")
    let restored=try OpenWork.package(destination.appendingPathComponent("Readings/"+newPackage.lastPathComponent))
    try acquisitionCheck(restored.record.acquisitionAttempts?.count==7 && restored.record.acquisition(for:final)?.printJobID==job.id && restored.record.printJobs?.first?.conditionID==job.conditionID,"project export, restore and accepted scan lineage")
    let secondReading=restored.record.acquisition(for:dryFile),looseReading=restored.record.acquisition(for:looseFile)
    try acquisitionCheck(secondReading?.id != completed.id && secondReading?.printJobID==job.id && secondReading?.name=="After drying" && secondReading?.outcome == .complete,"a second independent, named measurement of one print survived export")
    try acquisitionCheck(looseReading?.id==looseAttempt.id && looseReading?.outcome == .complete && looseReading?.printJobID==nil,"a loose sheet was measured without a print record")
    try verifyImageMapping(root:root)
    print("Verified first scan, interrupted spectral save, durable retry, recovery, chart/mode rejection, completion and portable print-job links using a scripted instrument.")
}

func verifyImageMapping(root:URL)throws {
    let source=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/AdobeRGB1998.icc")
    let folder=root.appendingPathComponent("image-mapping");try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
    let image=folder.appendingPathComponent("test.tif"),ref=folder.appendingPathComponent("tag.icc")
    var pixels=[UInt8]();for r in 0..<16{for g in 0..<16{for b in 0..<16{pixels += [UInt8(r*17),UInt8(g*17),UInt8(b*17),255]}}}
    guard let space=CGColorSpace(iccData:try Data(contentsOf:source) as CFData),let provider=CGDataProvider(data:Data(pixels) as CFData),
          let cg=CGImage(width:64,height:64,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:256,space:space,
                         bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent),
          let destination=CGImageDestinationCreateWithURL(image as CFURL,UTType.tiff.identifier as CFString,1,nil) else{throw WorkError("Cannot create tagged mapping fixture.")}
    CGImageDestinationAddImage(destination,cg,nil);guard CGImageDestinationFinalize(destination) else{throw WorkError("Cannot finish fixture TIFF.")}
    try MappingExperiment.embeddedReference(in:image,to:ref)
    let item=WorkFile(id:UUID(),path:image.lastPathComponent,digest:try OpenWork.stream(image).digest),baseline=WorkFile(id:UUID(),path:"Baseline.icc")
    let experiment=MappingExperiment(name:"Artwork gamut",baseline:baseline,expectedFitDigest:"fixture",image:item,imageURL:image)
    let prepared=try MappingExperiment.prepare(reference:ref,experiment:experiment,folder:folder)
    try acquisitionCheck(prepared.extraFlags==["-g","artwork.gam"] && prepared.receipt["imageSHA256"] as? String==item.digest && prepared.receipt["imageGamutSHA256"] as? String != nil,"tagged source to Jab image gamut")
    print("Verified embedded RGB extraction and ArgyllCMS image-specific gamut generation with matched input viewing conditions.")
}

func verifyMappingBuild(_ baseline:CandidateBuild,in folder:URL)throws {
    struct BuildSettings:Decodable {let arguments:[String],inputSHA256:String,referenceSHA256:String,profileSHA256:String}
    func settings(_ b:CandidateBuild)throws->BuildSettings{try JSONDecoder().decode(BuildSettings.self,from:Data(contentsOf:b.settings))}
    func checkIntentTables(_ url:URL)throws {
        let icc=try WorkICC(url)
        try acquisitionCheck(["A2B0","A2B1","B2A0","B2A1"].allSatisfy{ColorSyncProfileContainsTag(icc.profile,$0 as CFString)},"forward and reverse tables for both intents")
    }
    let original=try settings(baseline),base=WorkFile(id:UUID(),path:baseline.profile.lastPathComponent,digest:original.profileSHA256)
    try checkIntentTables(baseline.profile)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
    for space in MappingExperiment.WorkingSpace.allCases {
        let run=CandidateBuildRun()
        guard let reference=try space.installedReference(run:run) else {
            if space == .sRGB {throw WorkError("Missing the sRGB reference used by this verification.")}
            print("Skipped the ProPhoto build because no compatible installed reference is available. The operator can import a reference.")
            continue
        }
        let experiment=MappingExperiment(name:"Verification "+space.rawValue,baseline:base,expectedFitDigest:original.inputSHA256)
        let variant=try CandidateBuild(baseline.fittedReadings,reference:reference,matte:original.arguments.contains("-Zm"),name:experiment.name,
            folder:folder.appendingPathComponent(space.rawValue),mapping:experiment)
        let result=try settings(variant),expectedReference=try OpenWork.stream(reference).digest
        try acquisitionCheck(result.inputSHA256==original.inputSHA256 && result.referenceSHA256==expectedReference && result.referenceSHA256 != original.referenceSHA256 && result.profileSHA256 != original.profileSHA256,"separate candidate using the selected source and identical fit bytes")
        try verifyVariantTables(baseline.profile,variant.profile)
        print("Verified a high-quality "+space.rawValue+" ICC using the baseline's exact fitted TI3, "+reference.lastPathComponent+", and both rendering intents.")
    }
    try acquisitionCheck(try OpenWork.stream(baseline.profile).digest==original.profileSHA256,"existing candidate preserved")
}

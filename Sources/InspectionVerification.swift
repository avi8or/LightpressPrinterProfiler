import AppKit

/// Checks the work inspector’s pages on a window that is never shown
func verifyInspectionPages(in folder:URL)throws {
    _=NSApplication.shared
    let fm=FileManager.default,window=HeldSheetWindow(contentRect:.zero,styleMask:[],backing:.buffered,defer:true)
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    func check(_ passes:Bool,_ message:String)throws {if !passes{throw WorkError("Inspection pages: "+message)}}
    func file(_ name:String,_ bytes:Data)throws->URL {let url=folder.appendingPathComponent(name);try bytes.write(to:url);return url}
    func inspect(_ urls:[URL])throws->WorkInspector {
        var work=OpenWork(record:WorkRecord(name:"Inspection"))
        for url in urls {_=work.add(url)}
        return try WorkInspector(work:work,library:folder.appendingPathComponent("Library"),projects:{[]},didKeep:{_,_,_ in},window:window)
    }
    func shown(_ keeper:WorkInspector)->[String] {descendants(keeper.body,NSTextField.self).map(\.stringValue)}
    let sRGB=try Data(contentsOf:URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/sRGB Profile.icc"))
    let first=try file("First.icc",sRGB),second=try file("Second.icc",sRGB)
    let notes=try file("Notes.txt",Data("Plain notes".utf8))

    let pages=try inspect([notes,first,second]),files=pages.work.record.files
    pages.choose(files[0])
    pages.render()
    try check(!pages.canGoBack,"redrawing a text page added a place to go back to")
    pages.choose(files[1])
    try check(pages.canGoBack && pages.work.record.a==files[1].id,"opening a profile did not select it as A")
    pages.render()
    pages.goBack(nil)
    try check(pages.work.record.selected==files[0].id && !pages.canGoBack,"redrawing a profile page added a second place to go back to")
    pages.choose(files[1]);pages.choose(files[2]);pages.goBack(nil)
    try check(pages.work.record.selected==files[1].id && pages.work.record.a==files[1].id,"Back returned to a profile page without its profile")

    let reason="The table could not be read."
    let leave:[(String,(WorkInspector)->Void)]=[("another page",{$0.go("Details")}),("Back",{$0.goBack(nil)})]
    for (place,action) in leave {
        window.beginSheet(NSPanel())
        pages.error(WorkError(reason),operation:"Couldn’t import")
        window.endSheet(window.attachedSheet!)
        pages.render()
        try check(shown(pages).contains{$0.contains(reason)},"redrawing the page lost the error reported behind a sheet")
        action(pages)
        try check(!shown(pages).contains{$0.contains(reason)},"an error stayed at the foot of the page after opening "+place)
    }

    let compared=try inspect([notes,first,second]),profiles=compared.iccs
    compared.work.record.a=profiles[0].id;compared.work.record.b=profiles[1].id
    compared.chooseProfile(for:compared.work.record.files[0],index:0)
    guard let sheet=window.attachedSheet,let content=sheet.contentView,let picker=descendants(content,NSPopUpButton.self).first else{throw WorkError("Check profile did not offer the profiles.")}
    picker.selectItem(at:1);window.endSheet(sheet,returnCode:.alertFirstButtonReturn)
    try check(compared.work.record.a==profiles[1].id && compared.work.record.b==nil && compared.work.record.evidence==compared.work.record.files[0].id && compared.work.record.mode=="Check",
              "Check profile kept profile B from the earlier comparison")

    let rows=["1 A1 0 0 0","2 A2 100 100 100"]
    func table(_ kind:String,_ fields:String,_ rows:[String])->Data {
        Data(([kind,"NUMBER_OF_FIELDS \(fields.split(separator:" ").count)","BEGIN_DATA_FORMAT",fields,"END_DATA_FORMAT","NUMBER_OF_SETS \(rows.count)","BEGIN_DATA"]+rows+["END_DATA",""]).joined(separator:"\n").utf8)
    }
    let chart=try file("Chart.ti2",table("CTI2","SAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B",rows))
    let readings=try file("Readings.ti3",table("CTI3\nDEVICE_CLASS OUTPUT","SAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B",rows.map{$0+" 50 0 0"}))
    let indexed=try inspect([chart])
    func wait(_ file:WorkFile)->Bool {
        let end=Date().addingTimeInterval(5)
        while indexed.chartIndex[file.id]==nil,Date()<end {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
        return (try? indexed.chartIndex[file.id]?.get().rows.count) != nil
    }
    indexed.start()
    // The chart is still being read when these readings arrive
    let imported=indexed.include(readings)
    try check(wait(imported) && wait(indexed.targets[0]),"readings imported after the inspection opened were not indexed")
    try check(indexed.include(readings).id==imported.id,"importing the same readings twice added a second file")

    let limit=32000
    let warning="Preview only. Open the file in Finder to read the rest."
    for size in [limit-1,limit,limit+1] {
        let url=try file("Boundary.log",Data(repeating:0x61,count:size))
        let keeper=try inspect([url]);keeper.choose(keeper.work.record.files[0])
        try check(shown(keeper).contains(warning)==(size>limit),"wrong truncation state for \(size) bytes")
        try check(descendants(keeper.body,NSButton.self).filter{$0.title=="Show in Finder"}.count==1,"The preview needs one Show in Finder action.")
    }
    for character in ["é","€","😀"] {
        for split in 1..<character.utf8.count {
            let start=String(repeating:"a",count:limit-split),url=try file("Split.log",Data((start+character+"tail").utf8))
            let text=try inspect([url]);text.choose(text.work.record.files[0])
            try check(shown(text).contains(start) && shown(text).contains(warning),"a preview that ends \(split) bytes into “\(character)” was not shown as truncated text")
        }
    }
    for (name,bytes) in [("a short file with an unfinished character",Data("abc".utf8)+[0xc3]),
                         ("a long binary file",Data(repeating:0x61,count:limit-4)+Data(repeating:0xff,count:8))] {
        let binary=try inspect([try file("Binary.log",bytes)]);binary.choose(binary.work.record.files[0])
        try check(shown(binary).contains{$0.hasPrefix("Lightpress can preview UTF-8 text here.")},name+" was shown as text")
    }
    print("Verified inspection history, sheet errors, profile checks, late imports and text previews.")
}

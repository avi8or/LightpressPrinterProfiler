import Foundation
import ImageIO

func verifyTargetRevisionNames()throws {
    let local=URL(fileURLWithPath:"/tmp/Target"),copy=URL(fileURLWithPath:"/tmp/Managed/Target-2")
    guard TargetDestination.attachmentSummary(local,registered:local)=="Project uses the file in "+local.path,
          TargetDestination.attachmentSummary(local,registered:copy)=="Project copy saved in "+copy.path else{
        throw WorkError("The export confirmation lost the registered target location.")
    }
    for input in [177,178,180].map({String(repeating:"A",count:$0)})+[String(repeating:"é",count:90),String(repeating:"e\u{301}",count:60)] {
        var group=TargetGroup(input,index:0)
        for revision in [2,9,10] {
            group.next=revision
            let name=TargetDestination.revisionName(group),suffix="-r\(revision)"
            try TargetDestination.validateName(name)
            let prefix=String(name.dropLast(suffix.count))
            let size=String(input.first!).utf8.count
            guard group.name==input,name.hasSuffix(suffix),input.hasPrefix(prefix),
                  prefix.count==min(input.count,(180-suffix.utf8.count)/size) else{
                throw WorkError("A target revision split a character or changed its group name.")
            }
        }
    }
}

func verifyTargetSafety(in root:URL)throws {
    try verifyTargetRevisionNames()
    let fm=FileManager.default
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    guard let reference=Bundle.main.url(forResource:"preview-reference",withExtension:"cgats") else{throw WorkError("Missing target fixture.")}
    let tail=try String(contentsOf:reference,encoding:.utf8)
    let printtarg=try argyllTool("printtarg")
    func check(_ value:Bool,_ detail:String)throws{if !value{throw WorkError("Target safety · "+detail)}}
    let owner=UUID()
    func draft(name:String="Satin",paper:String="Satin",revision:UUID?=nil,source:Int=1)->Explorer.TargetWriteContext {
        let review=Explorer.ReviewContext(project:owner,stage:2,revision:source,drafting:true,target:nil,reference:nil,chart:nil,revising:revision)
        return Explorer.TargetWriteContext(review:review,preset:nil,name:name,condition:["paper":paper])
    }
    let start=draft()
    try check(start.canActivate(in:draft(),for:owner) && !start.canActivate(in:draft(),for:UUID()),"wrong target owner")
    try check(!start.canActivate(in:draft(name:"Satin B"),for:owner),"an earlier export cleared the next target name")
    try check(!start.canActivate(in:draft(revision:UUID()),for:owner),"an earlier export replaced a new revision choice")
    try check(!start.canActivate(in:draft(paper:"Matte"),for:owner),"an earlier export activated over a changed print condition")
    try check(!start.canActivate(in:draft(source:2),for:owner),"an earlier export displaced a reopened draft")
    for (name,reason) in [(".Hidden","dot"),("-Option","dash"),(String(repeating:"é",count:91),"180"),("a/b","slash"),("a:b","colon"),("a\nb","line break")] {
        do {try TargetDestination.validateName(name);throw WorkError("An invalid name was accepted.")}
        catch let error as WorkError where error.message.contains(reason) {}
    }
    try TargetDestination.validateName(String(repeating:"é",count:90))
    func generate(_ name:String,_ flags:[String],_ inputs:[[Double]])throws->(String,WorkTable,[URL]) {
        let dir=root.appendingPathComponent(name)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        let rows=inputs.enumerated().map{String($0.offset+1)+" "+PatchSourceRow(rgb:$0.element).cgatsValues}
        let ti1="CTI1\nCOLOR_REP iRGB\nAPPROX_WHITE_POINT \"95.05 100 108.88\"\nNUMBER_OF_FIELDS 7\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z\nEND_DATA_FORMAT\nNUMBER_OF_SETS \(inputs.count)\nBEGIN_DATA\n"+rows.joined(separator:"\n")+"\nEND_DATA\n"+tail
        try Data(ti1.utf8).write(to:dir.appendingPathComponent("Study.ti1"))
        let log=try runLayoutTool(printtarg,in:dir,arguments:["-v","-r","-C","-M6","-p210x297"]+flags+["Study"])
        let table=try WorkTable.read(dir.appendingPathComponent("Study.ti2"))[0]
        try check(table.rows.count==inputs.count,"\(name) changed the sample count")
        return (log,table,ChartAssets.generatedPrintFiles(in:dir))
    }
    try check((try? PatchSheetCapacity.validateResolution(flags:["-ii1","-t2"]))==nil,"2 dpi erased chart patches")
    try check((try? PatchSheetCapacity.validateResolution(flags:["-ii1","-a0.25","-t45"]))==nil,"a subpixel spacer passed validation")
    for instrument in ["-i20","-i41","-i51"] {
        try check((try? PatchSheetCapacity.validateResolution(flags:[instrument,"-a4","-T4"]))==nil,
                  "a device with a fixed or stepped patch minimum accepted a subpixel interior")
    }
    try PatchSheetCapacity.validateResolution(flags:["-ii1","-t45"])
    for (suffix,expected) in [("",1),("_1",1),("_02",2),("_100",100),("_00",0),("_-1",0),("_+3",0)] {
        let file=root.appendingPathComponent("Study"+suffix+".tif")
        try check(PrintedChartPages.number(of:file,for:"Study.ti2")==((expected>0) ? expected:nil),"invalid sheet match "+suffix)
    }
    var testColors=[[Double]]()
    for n in 0..<1140 {
        let rgb=[n%230+10,n*17%227+14,n*23%223+21]
        testColors.append(rgb.map{Double($0)/255})
    }
    for count in [540,541,570,1140] {
        let (log,_,pages)=try generate("DTP20-\(count)",["-i20","-t45"],Array(testColors.prefix(count)))
        let capacity=try PatchSheetCapacity(log:log)
        try check(capacity.nominal==570 && capacity.reserved==30 && capacity.pages(for:count)==pages.count &&
                  capacity.patches(on:1,total:count)==540 && capacity.slots(on:pages.count-1)<count,"DTP20 missed a sheet for \(count) patches")
    }
    let curve=root.appendingPathComponent("Printer.cal")
    try Data("CAL\nDEVICE_CLASS OUTPUT\nCOLOR_REP iRGB\nNUMBER_OF_FIELDS 4\nBEGIN_DATA_FORMAT\nRGB_I RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 3\nBEGIN_DATA\n0 0 0 0\n0.5 0.30 0.45 0.60\n1 1 1 1\nEND_DATA\n".utf8).write(to:curve)
    let pair=[[19,21,172],[18,21,172]].map{$0.map{Double($0)/255}}
    let tie=[0.3,1,0],near=[0.300001,1,0]
    for (name,options,divisor) in [("eight",["-t45"],255),("deep",["-T45"],65535),("one",["-t45","-Q1"],255),
                                   ("q16",["-t45","-Q16"],65535),("dither",["-t127","-D"],65535),
                                   ("applied",["-t45","-K",curve.path],255),("recorded",["-t45","-I",curve.path],255),("applied16",["-T45","-K",curve.path],65535)] {
        let flags=["-ii1","-S"]+options,encoding=try TargetEncoding(flags:flags,calibration:curve)
        let flat=name=="one" ? [0.5,1,0]:tie
        let held=name=="one" ? [0.0,1,0]:[Double(divisor==255 ? 76:19660)/Double(divisor),1,0]
        let rgb=[flat,held,near,[0.5,0.7,0.5]]+pair+Array(testColors.prefix(12))
        let (_,chart,pages)=try generate(name,flags,rgb)
        try check(encoding.key(flat)==encoding.key(held),"\(name) missed a reference tie")
        if name != "one" && name != "applied" {try check(encoding.key(near) != encoding.key(held),"\(name) rounded a distinct near-tie away")}
        if name != "one" {try check((encoding.key(pair[0])==encoding.key(pair[1]))==(name=="applied"),"\(name) calibration and raster precision disagree")}
        let source=PatchSource(name:"saved",kind:.frozen,rows:[PatchSourceRow(rgb:held,role:"validation")])
        try check((try? PatchOutput(generated:[PatchSourceRow(rgb:flat)],sources:[source],validation:0,repeats:0,encoding:encoding))==nil,
                  "\(name) allowed a saved validation match")
        guard let fields=chart.indices(rgbFields) else{throw WorkError("Missing TI2 channels for "+name)}
        for (index,row) in chart.rows.enumerated() {
            guard let logical=chart.values(row,fields) else{throw WorkError("Unreadable TI2 color in "+name)}
            try check(zip(rgb[index],logical).allSatisfy{abs(encoding.reference($0)*100-$1)<0.00051},"TI2 reference differed for \(name) \(index+1)")
        }
        try verifyPrintedCenters(pages[0],dpi:name=="dither" ? 127:45,bits:flags.contains("-T45") ? 16:8,chart:chart,expected:rgb.map(encoding.delivered),dithered:name=="dither")
    }
    for (index,flags) in [[],["-e"],["-Q16"],["-e","-Q16"],["-T45"]].enumerated() {
        let encoding=TargetEncoding(flags:flags)
        let equal=encoding.key(near)==encoding.key([0.300002,1,0])
        try check(equal==(flags.contains("-Q16") || flags.contains("-T45")),"vector output inherited the raster preview precision")
        guard index<4 else{continue}
        let colors=[near,[0.300002,1,0]]+Array(testColors.prefix(10))
        let (_,_,pages)=try generate("Vector-\(index)",["-ii1"]+flags,colors)
        guard let page=pages.first else{throw WorkError("Vector page missing.")}
        let text=String(decoding:try Data(contentsOf:page),as:UTF8.self)
        for color in colors.prefix(2) {
            let values=encoding.delivered(color).map{String(format:"%.6f",$0)}.joined(separator:" ")
            try check(text.contains(values+" setrgbcolor"),"vector color did not match the generated PS/EPS recipe")
        }
    }
    print("Verified DTP20 ID rows, TIFF resolution, reference ties, applied and recorded calibration, and TIFF center codes.")
    try verifyPatchDuplicates(in:root)
}

func verifyPrintedCenters(_ file:URL,dpi:Double,bits:Int,chart:WorkTable,expected:[[Double]],dithered:Bool=false)throws {
    let template=file.deletingPathExtension().appendingPathExtension("cht")
    var points=[String:(Int,Int)]()
    for line in try String(contentsOf:template,encoding:.utf8).split(whereSeparator:\.isNewline) {
        let fields=line.split(whereSeparator:\.isWhitespace)
        guard fields.count>=9,fields.first=="X",let w=Double(fields[5]),let h=Double(fields[6]),let x=Double(fields[7]),let y=Double(fields[8]) else{continue}
        points[String(fields[1])]=(Int((x+w/2)*dpi/25.4),Int((y+h/2)*dpi/25.4))
    }
    guard let source=CGImageSourceCreateWithURL(file as CFURL,nil),let image=CGImageSourceCreateImageAtIndex(source,0,nil),
          let bytes=image.dataProvider?.data as Data?,let id=chart.fields.firstIndex(of:"SAMPLE_ID"),
          let loc=chart.fields.firstIndex(of:"SAMPLE_LOC"),let channels=chart.indices(rgbFields),
          [8,16].contains(image.bitsPerComponent),image.colorSpace?.model == .rgb else{
        throw WorkError("Cannot read TIFF fixture data.")
    }
    guard bits==image.bitsPerComponent,
          let properties=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
          let x=properties[kCGImagePropertyDPIWidth] as? NSNumber,
          let y=properties[kCGImagePropertyDPIHeight] as? NSNumber,
          abs(x.doubleValue-dpi)<0.01,abs(y.doubleValue-dpi)<0.01 else{
        throw WorkError("Unexpected TIFF bit depth or resolution in "+file.lastPathComponent+".")
    }
    let stride=image.bitsPerPixel/8,step=image.bitsPerComponent/8,maxCode=Double((1<<image.bitsPerComponent)-1)
    let little=image.bitmapInfo.contains(.byteOrder16Little)
    let dx=dithered ? 11:1,dy=dithered ? 11:1
    for row in chart.rows {
        guard let n=Int(row[id]),(1...expected.count).contains(n),let (x,y)=points[row[loc]],chart.values(row,channels) != nil,
              x>=dx,y>=dy,x+dx<image.width,y+dy<image.height else{throw WorkError("Missing chart location "+row[loc])}
        let required=expected[n-1].map{Int(($0*maxCode).rounded())}
        var totals=[0,0,0]
        for r in (y-dy)...(y+dy) {for c in (x-dx)...(x+dx) {
            let start=r*image.bytesPerRow+c*stride
            let actual=(0..<3).map{channel->Int in
                let i=start+channel*step
                if step==1 {return Int(bytes[i])}
                return little ? Int(bytes[i])+256*Int(bytes[i+1]):256*Int(bytes[i])+Int(bytes[i+1])
            }
            if dithered {for channel in 0..<3 {totals[channel]+=actual[channel]}}
            else if actual != required {throw WorkError("TIFF \(file.path) at \(row[loc]) expected \(required), found \(actual).")}
        }}
        if dithered {
            let means=totals.map{Double($0)/Double((2*dx+1)*(2*dy+1))}
            guard zip(means,expected[n-1]).allSatisfy({abs($0-$1*maxCode)<0.15}) else{
                throw WorkError("Dithered TIFF patch \(row[loc]) has an unexpected interior mean \(means).")
            }
        }
    }
}

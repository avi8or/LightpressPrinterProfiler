import AppKit
import ColorSync

/// A fixture with a specified ICC gamut result. The LUT's first PCS axis gives black zero and white nonzero.
private func gamutFixture(sRGB:CGColorSpace,allInside:Bool)throws->WorkICC {
    guard let data=sRGB.copyICCData(),let original=ColorSyncProfileCreate(data,nil)?.takeRetainedValue(),
          let target=ColorSyncProfileCreateMutableCopy(original)?.takeRetainedValue() else {throw WorkError("Cannot create the gamut-check fixture.")}
    func set(_ name:String,channels:Int,grid:Int,values:(Int)->[UInt8]) {
        var lut=Data("mft1".utf8)
        lut.append(contentsOf:[0,0,0,0,3,UInt8(channels),UInt8(grid),0])
        for i in 0..<9 {lut.append(contentsOf:i%4==0 ? [0,1,0,0]:[0,0,0,0])}
        let identity=(0...255).map(UInt8.init)
        for _ in 0..<3 {lut.append(contentsOf:identity)}
        for i in 0..<grid*grid*grid {lut.append(contentsOf:values(i))}
        for _ in 0..<channels {lut.append(contentsOf:identity)}
        ColorSyncProfileSetTag(target,name as CFString,lut as CFData)
    }
    set("gamt",channels:1,grid:3){i in [allInside || i/9==0 ? 0:255]}
    // The forward tables cover black. Relative deliberately returns a lighter recipe for it,
    // while the perceptual table sends it to mid-gray. A round-trip error can therefore occur inside.
    for index in 0...2 {
        set("A2B"+String(index),channels:3,grid:2){i in [i>=4 ? 255:0,128,128]}
        set("B2A"+String(index),channels:3,grid:2){i in Array(repeating:index==0 ? 128:(i>=4 ? 255:75),count:3)}
    }
    guard let bytes=ColorSyncProfileCopyData(target,nil)?.takeRetainedValue() else{throw WorkError("Cannot serialize the gamut-check fixture.")}
    var output=bytes as Data
    output.replaceSubrange(12..<16,with:"prtr".utf8);output.replaceSubrange(20..<24,with:"Lab ".utf8)
    output.replaceSubrange(84..<100,with:Data(repeating:0,count:16))
    return try WorkICC(data:output,fallbackName:"Gamut check fixture")
}

func verifyProofHighlights(in folder:URL)throws {
    func check(_ condition:Bool,_ detail:String)throws {
        if !condition {throw WorkError("Proof highlights: "+detail)}
    }
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let space=CGColorSpace(name:CGColorSpace.sRGB)!
    // A partial final byte and a second row catch packing or stride mistakes in a gamut transform.
    let flags:[UInt8]=[1,0,0,0,1,1,0,0,1,0,1,1,0, 0,1,1,0,0,0,1,0,0,1,0,0,1]
    let bytes=flags.flatMap{(v:UInt8)->[UInt8] in let c:UInt8=v==0 ? 0:255;return [c,c,c,255]}
    let url=folder.appendingPathComponent("Gamut check samples.tif")
    guard let fixture=CGImage(width:13,height:2,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:52,space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),provider:CGDataProvider(data:Data(bytes) as CFData)!,decode:nil,shouldInterpolate:false,intent:.defaultIntent),
          let writer=CGImageDestinationCreateWithURL(url as CFURL,"public.tiff" as CFString,1,nil) else{throw WorkError("Cannot create the highlight samples.")}
    CGImageDestinationAddImage(writer,fixture,nil)
    try check(CGImageDestinationFinalize(writer),"write the tagged fixture")
    let pixels=try ProofPixels(url),paper=try gamutFixture(sRGB:space,allInside:false)
    try check(pixels.gamutFlags(for:paper)==flags,"ICC gamut flag polarity, rows, and pixel order")
    try check(pixels.gamutFlags(for:try gamutFixture(sRGB:space,allInside:true))==flags.map{_ in 0},"success with zero flags")
    let plain=try WorkICC(data:space.copyICCData()! as Data,fallbackName:"sRGB")
    try check(pixels.gamutFlags(for:plain)==nil,"a missing gamut check is unavailable")
    let base=try pixels.originalImage(in:.sRGB),original=try pixels.lab(),printed=try pixels.lab(printedBy:plain)
    let shifts=ProofPixels.predictedShifts(original:original,printed:printed)
    try check(shifts.count==flags.count && shifts.allSatisfy{$0<0.05},"original and paper-relative prediction coincide on the identity profile")
    let relative=try pixels.lab(printedBy:paper),perceptual=try pixels.lab(printedBy:paper,perceptual:true)
    let relativeShifts=ProofPixels.predictedShifts(original:original,printed:relative)
    let perceptualShifts=ProofPixels.predictedShifts(original:original,printed:perceptual)
    try check(relativeShifts[0]<1 && perceptualShifts[0]>10 && perceptualShifts[1]>10 && pixels.gamutFlags(for:paper)==flags,"a flagged near-match and an in-gamut perceptual shift stay distinct")
    try check(ProofPixels.difference(original,relative)[1]>3 && (try paper.predict([0,0,0]))[0].distance(Lab(l:0,a:0,b:0))<3,"a reachable color with a large relative-table round trip")
    func encoded(_ l:Double,_ a:Double,_ b:Double)->[Float]{[Float(l/100),Float((a+127.5)/255),Float((b+127.5)/255)]}
    let known=ProofPixels.predictedShifts(original:encoded(50,2.6772,-79.7751),printed:encoded(50,0,-82.7485))
    try check(abs(known[0]-2.0425)<0.0002,"CIEDE2000 reference value")
    let orderedDifferences=(1...20).map(Float.init)
    try check(ProfileBrowser.ProofFigures.percentile95(orderedDifferences)==19,"a 20-pixel crop reports its 19th difference at P95")
    let bands=ProofBands.defaults
    try check([Float(0),0.9999,1,2.4999,2.5,4.9999,5,9.9999,10].map(bands.band(for:))==[nil,nil,0,0,1,1,2,2,3],"unrounded band boundaries")
    try check(ProofBands(starts:[0,2,2,10],colors:bands.colors)==nil && ProofBands(starts:[-1,1,5,10],colors:bands.colors)==nil && ProofBands(starts:[0,1,5,.infinity],colors:bands.colors)==nil,"reject invalid and overlapping bands")
    let preferences=UserDefaults(suiteName:folder.appendingPathComponent("Band preferences").path)!
    let edited=ProofBands(starts:[0,2,5.5,12],colors:Array(bands.colors.reversed()))!
    edited.save(to:preferences)
    let stored=ProofBands.load(from:preferences)
    try check(stored.starts==edited.starts && zip(stored.colors,edited.colors).allSatisfy{lhs,rhs in
        abs(lhs.redComponent-rhs.redComponent)<0.00001 && abs(lhs.greenComponent-rhs.greenComponent)<0.00001 && abs(lhs.blueComponent-rhs.blueComponent)<0.00001
    },"save and restore all starts and tints")

    var simulated=Array(repeating:Float(0.2),count:flags.count)
    simulated[1]=7;simulated[4]=12
    let analysis=ProofHighlightAnalysis(shifts:simulated,outside:flags)
    try check(analysis.outsideShare==Double(flags.reduce(0,+))/Double(flags.count) && analysis.shares(bands:bands,mode:.outsideGamut)==[0,0,0,1/Double(flags.count)] && analysis.shares(bands:bands,mode:.allShifts)==[0,0,1/Double(flags.count),1/Double(flags.count)],"inside shifted and outside nearly unchanged use the full crop denominator")
    func rgb(_ image:CGImage,_ pixel:Int)->[UInt8] {Array((image.dataProvider!.data! as Data)[pixel*4..<pixel*4+3])}
    try check(rgb(base,0)==[255,255,255] && rgb(base,1)==[0,0,0],"tagged-original display conversion preserves the clean test image")
    let masked=try analysis.composite(over:base,bands:bands,mode:.outsideGamut,from:2,only:nil,flat:nil)
    let every=try analysis.composite(over:base,bands:bands,mode:.allShifts,from:0,only:nil,flat:nil)
    let allFlags=try analysis.composite(over:base,bands:bands,mode:.allFlags,from:2,only:nil,flat:.cyan)
    let isolated=try analysis.composite(over:base,bands:bands,mode:.allShifts,from:3,only:2,flat:nil)
    try check(rgb(masked,0)==rgb(base,0) && rgb(masked,1)==rgb(base,1) && rgb(masked,4)==rgb(every,4) && rgb(masked,4) != rgb(base,4),"gamut membership filters shifts while tint remains stable")
    try check(rgb(allFlags,0) != rgb(base,0) && rgb(allFlags,1)==rgb(base,1) && rgb(every,1) != rgb(base,1) && rgb(isolated,1)==rgb(every,1) && rgb(isolated,4)==rgb(base,4),"flat all-flags, inside shifts and isolated bands")
}

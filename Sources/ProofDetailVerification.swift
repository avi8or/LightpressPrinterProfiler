import AppKit
import ColorSync

func verifyNativeLoupePixels(in folder:URL,printer:WorkICC)throws {
    let url=folder.appendingPathComponent("Loupe.tif")
    let pixels:[[UInt16]]=[[120,120,120],[0,0,0],[65535,0,0],[30000,16000,10000],
                           [500,1200,6000],[65535,65535,65535],[2400,8000,1000],[35000,45000,57000]]
    try writeProofFixture(url,orientation:6,pixels:pixels.flatMap{$0})
    let crop=ProofCrop(x:0,y:1,width:2,height:3)
    let input=[5,1,6,2,7,3].flatMap{pixels[$0]}.map{Float($0)/65535}
    let digest=try OpenWork.stream(url).digest
    let controls:[ProofDetailNative.View]=[
        .init(title:"Original",condition:nil),
        .init(title:"A",condition:.init(profile:printer,perceptual:false,bpc:true,paper:true)),
        .init(title:"B",condition:.init(profile:printer,perceptual:true,bpc:false,paper:false)),
        .init(title:"BPC off",condition:.init(profile:printer,perceptual:false,bpc:false,paper:true)),
        .init(title:"Paper off",condition:.init(profile:printer,perceptual:false,bpc:true,paper:false))
    ]
    let native=ProofDetailNative(source:(url,digest,false),crop:crop,views:controls,screen:.sRGB)
    let tiles=try native.render()
    guard let bytes=NSColorSpace.sRGB.cgColorSpace?.copyICCData(),let rgb=ColorSyncProfileCreate(bytes,nil)?.takeRetainedValue(),
          tiles.count==controls.count else{throw WorkError("Native loupe test needs a matching sRGB proof.")}
    let relative=kColorSyncRenderingIntentRelative!,absolute=kColorSyncRenderingIntentAbsolute!,perceptual=kColorSyncRenderingIntentPerceptual!
    var expected=[[UInt8]]()
    for (index,tile) in tiles.enumerated() {
        let intent=index==2 ? perceptual:relative
        let paper=index==1 || index==3 ? absolute:relative
        let bpc=index==1 || index==4
        var steps=[step(rgb,kColorSyncTransformDeviceToPCS,intent,bpc)]
        if index>0 {
            steps.append(step(printer.profile,kColorSyncTransformPCSToDevice,intent,bpc))
            steps.append(step(printer.profile,kColorSyncTransformDeviceToPCS,paper))
        }
        if index==1 || index==3 {
            guard let lab=ColorSyncProfileCreateWithName(kColorSyncGenericLabProfile.takeUnretainedValue())?.takeRetainedValue() else{throw WorkError("Missing the system Lab profile.")}
            steps.append(step(lab,kColorSyncTransformPCSToDevice,absolute))
            steps.append(step(lab,kColorSyncTransformDeviceToPCS,relative))
        }
        steps.append(step(rgb,kColorSyncTransformPCSToDevice,relative))
        var reference=[UInt8](repeating:0,count:18)
        guard let transform=ColorSyncTransformCreate(steps as CFArray,nil)?.takeRetainedValue(),
              ColorSyncTransformConvert(transform,2,3,&reference,kColorSync8BitInteger,0,6,input,kColorSync32BitFloat,0,24,nil),
              tile.image.width==2,tile.image.height==3,tile.title==controls[index].title,let data=tile.image.dataProvider?.data else{
            throw WorkError("Missing reference pixels for "+tile.title)
        }
        let actual=(data as Data).enumerated().compactMap{$0.offset%4==3 ? nil:$0.element}
        guard actual.count==reference.count,zip(actual,reference).allSatisfy({abs(Int($0)-Int($1))<=1}) else{
            throw WorkError("Native loupe pixels differ from the rotated "+tile.title+" reference.")
        }
        expected.append(reference)
    }
    for index in [0,2,3,4] {
        guard zip(expected[1],expected[index]).contains(where:{abs(Int($0)-Int($1))>2}) else{
            throw WorkError("Native loupe reference does not distinguish A from "+controls[index].title)
        }
    }
    try verifyPaperWhite(printer,source:rgb,display:WorkICC(data:bytes as Data,fallbackName:"sRGB"))
}

/// Checks displayed paper against the printer profile’s own prediction, independent of the proof’s transform chain
private func verifyPaperWhite(_ printer:WorkICC,source:ColorSyncProfile,display:WorkICC)throws {
    let white:[Float]=[1,1,1]
    func shown(_ paper:Bool)throws->Lab {
        let proof=try ProofDisplayTransform(source:source,printer:printer,paper:paper,in:.sRGB)
        let image=try proof.image(width:1,height:1,input:white,depth:kColorSync32BitFloat,alpha:0,rowBytes:12)
        guard let data=image.dataProvider?.data else{throw WorkError("Missing the paper white pixel.")}
        return try display.predict((data as Data).prefix(3).map{Float($0)/255})[0]
    }
    let measured=try printer.predict(white,absolute:true)[0],simulated=try shown(true),plain=try shown(false)
    guard workDE00(measured,simulated)<1.5,workDE00(measured,plain)>3 else{
        throw WorkError("Simulate Paper shows \(simulated) for paper measured at \(measured), and \(plain) with paper off.")
    }
}

func verifyProofDetails(sources: [URL], printer: WorkICC) throws {
    func check(_ value: Bool, _ note: String) throws {
        if !value { throw WorkError("Proof details · " + note) }
    }
    let canvas = ProofImageView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    func cursor(_ x: CGFloat, _ y: CGFloat) -> NSCursor { canvas.cursor(at: NSPoint(x: x, y: y)) }
    try check(cursor(100, 100) == .arrow, "Pan at Fit has nothing to move")
    canvas.tool = .area
    canvas.marks = [(.line, .init(x: 0.1, y: 0.5), .init(x: 0.9, y: 0.5), []),
                    (.area, .init(x: 0.75, y: 0.75), .init(x: 0.25, y: 0.25), [])]
    try check(cursor(200, 75) == .rowResize && cursor(300, 150) == .columnResize,
              "area edges resize a single axis on reversed bounds")
    try check(cursor(40, 150) == .crosshair && cursor(210, 150) == .openHand,
              "a line can be moved through an overlapping area and its endpoints can move freely")
    try check(cursor(180, 105) == .crosshair, "a drawing tool can place another sample in an area")
    canvas.tool = .pan
    try check(cursor(180, 105) == .openHand, "Pan grabs an area by its interior")
    canvas.inspecting = true
    try check(cursor(200, 75) == .crosshair, "inspection leaves the drawing in place")
    canvas.overlayImage = NSImage(size: canvas.bounds.size)
    canvas.presentation.layout = .split
    canvas.updateDivider()
    try check(cursor(200, 75) == .columnResize, "the split takes drag priority above drawings")
    let mark = ProofMark(kind: .area, from: .init(x: 99, y: 49), to: .init(x: 0, y: 0), count: 5)
    try check(mark.requested == 25 && mark.points.count == 25 && mark.spacing.hasSuffix(" px"),
              "area quantity and spacing derive from source pixels")
    try check(ProofDrawing.mark(2).removing(.mark(0)) == .mark(1) && ProofDrawing.pin(1).removing(.mark(0)) == .pin(1),
              "deleting a different drawing preserves logical selection")
    let area = ProofCrop(x: 146, y: 142, width: 3700, height: 2930)
    let region = ProofDetailRegion(area: area, width: 1600, height: 1268)
    for place in [CGPoint.zero, CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1)] {
        let crop = region.crop(at: place)
        let rect = region.preview(for: crop)
        try check(crop.contains(area.point(at: place)) &&
                  rect == CGRect(x: 1240 * place.x, y: 1110 * place.y, width: 360, height: 158),
                  "all four corners use the same complete upright rectangle")
    }
    let huge = ProofDetailPin(name: "Bad bounds", crop: ProofCrop(x: Int.max, y: 1, width: Int.max, height: 10))
    try check(!ProofDetailPin.valid([huge], in: area), "reject malformed crops before pixel arithmetic")
    for scale: CGFloat in [1, 2] {
        let device = CGRect(x: 0, y: 0, width: 240 * scale, height: 160 * scale)
        let pixels = CGSize(width: 335, height: 135)
        let rect = ProofDetailPicture.rect(for: pixels, in: device, native: true)
        try check(rect.integral == rect && rect.size == pixels, "one backing pixel per source pixel at \(scale)×")
    }
    let strip = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 40))
    guard let red = CGContext(data: nil, width: 400, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw WorkError("Missing the wide tile.") }
    red.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    red.fill(CGRect(x: 0, y: 0, width: 400, height: 20))
    let wide = ProofDetailPicture(ProofDetailTile(title: "Wide", image: red.makeImage()!), native: true)
    wide.frame = NSRect(x: 100, y: 0, width: 40, height: 40)
    strip.addSubview(wide)
    guard let drawn = strip.bitmapImageRepForCachingDisplay(in: strip.bounds) else { throw WorkError("Missing the loupe drawing.") }
    strip.cacheDisplay(in: strip.bounds, to: drawn)
    func isRed(_ x: Int) -> Bool {
        let color = drawn.colorAt(x: x * drawn.pixelsWide / 240, y: drawn.pixelsHigh / 2)?.usingColorSpace(.sRGB)
        return color.map { $0.alphaComponent > 0.5 && $0.redComponent > 0.8 && $0.greenComponent < 0.3 } ?? false
    }
    try check(isRed(120) && !isRed(70) && !isRed(170), "a wide 1:1 tile stays inside its own pane")

    let views: [ProofDetailNative.View] = [
        .init(title: "Original", condition: nil),
        .init(title: "A", condition: .init(profile: printer, perceptual: false, bpc: true, paper: true)),
        .init(title: "B", condition: .init(profile: printer, perceptual: true, bpc: false, paper: false))
    ]
    for url in sources {
        let original = try OriginalProofImage(url)
        let digest = try OpenWork.stream(url).digest
        let crop = ProofCrop(x: original.width - 2, y: original.height - 1, width: 2, height: 1)
        let native = ProofDetailNative(source: (url, digest, false), crop: crop, views: views, screen: .sRGB)
        let tiles = try native.render()
        try check(tiles.map(\.title) == ["Original", "A", "B"] && tiles.allSatisfy { $0.image.width == 2 && $0.image.height == 1 },
                  "matched high-depth detail conversion for " + url.lastPathComponent)
        let large = ProofDetailNative(source: (url, digest, false), crop: ProofCrop(x: 100, y: 40, width: 2250, height: 988), views: views, screen: .sRGB)
        try check(large.tile == ProofCrop(x: 713, y: 278, width: 1024, height: 512), "a large detail shows its center at 1:1, not \(large.tile)")
        let wrong = ProofDetailNative(source: (url, "wrong", false), crop: crop, views: views, screen: .sRGB)
        let stale = try? wrong.render()
        try check(stale == nil, "reject a changed original")
        let stopped = Progress(totalUnitCount: 1)
        stopped.cancel()
        do {
            _ = try native.render(progress: stopped)
            throw WorkError("A superseded loupe render completed.")
        } catch is CancellationError {}
    }

    let source = try ProofPixels(sources[0])
    let image = try source.originalImage()
    let analysis = ProofHighlightAnalysis(shifts: [1, 3, 5, 6, 9, 5, 4, 3], outside: nil)
    var frame = ProofDetailFrame(title: "A", image: image, analysis: analysis)
    let crop = CGRect(x: 1, y: 1, width: 2, height: 1)
    try check(try frame.detail(in: crop).share == 0.5, "local denominator includes the lower cutoff")
    frame.inclusive = false
    try check(try frame.detail(in: crop).share == 0, "legacy strict cutoff excludes exact equality")
    let stage = ProofStage(count: 2, aspect: 2, zoom: 1, presentation: .init())
    let details = ProofDetails()
    details.frames = { [ProofDetailFrame(title: "Original", image: image), frame] }
    let full = ProofCrop(x: 0, y: 0, width: 4, height: 2)
    details.attach(stage, area: full, width: 4, height: 2)
    details.inspect(at: .zero)
    func cropLabels(_ view: NSView) -> [String] {
        if let picture = view as? NSImageView, let text = picture.accessibilityLabel(),
           text.hasSuffix(" detail without analysis overlay") { return [text] }
        return view.subviews.flatMap(cropLabels)
    }
    try check(Set(cropLabels(details.panel)) == ["Original detail without analysis overlay", "A detail without analysis overlay"],
              "the inspector opens on matching clean views after a canvas gesture")
    try check(details.pins.isEmpty && stage.images.allSatisfy { $0.detailRect == CGRect(x: 0, y: 0, width: 0.25, height: 0.5) },
              "temporary inspection leaves both panes marked without saving a sample")
    details.pin()
    details.rename("Sky")
    let first = details.selection
    stage.images[0].onDetailMove?(1, 0)
    try check(details.selection != first && details.pins.first?.crop == first, "arrow movement leaves the previous pin intact")
    details.pin()
    details.step(-1)
    try check(details.selection == first && details.pins.first?.name == "Sky", "pinned detail navigation uses source coordinates")
    let saved = try JSONDecoder().decode([ProofDetailPin].self, from: JSONEncoder().encode(details.pins))
    details.remove()
    try check(details.pins.count == 1 && ProofDetailPin.valid(saved, in: full), "only the chosen detail is removed")
    details.restore(saved)
    try check(!details.inspecting && details.selection == nil && details.pins == saved, "only pinned details reopen")

    for swapped in [false, true] {
        var presentation = ProofPresentation()
        presentation.swapped = swapped
        presentation.framing = ProofFraming(linked: false, lastB: false,
                                             a: ProofViewport(zoom: 3, centerX: 0.25),
                                             b: ProofViewport(zoom: 3, centerX: 0.75))
        let pair = ProofStage(count: 2, aspect: 2, zoom: 1, presentation: presentation)
        pair.frame = NSRect(x: 0, y: 0, width: 808, height: 200)
        pair.layoutSubtreeIfNeeded()
        let inspection = ProofDetails()
        inspection.attach(pair, area: area, width: 1600, height: 1268)
        var header = 0
        inspection.activeSide = { header }
        inspection.inspectCenter()
        guard let a = inspection.selection else { throw WorkError("Missing inspection for A.") }
        header = 1
        inspection.inspectCenter()
        guard let b = inspection.selection else { throw WorkError("Missing inspection for B.") }
        try check(a.x < area.x + area.width / 2 && b.x > area.x + area.width / 2,
                  "Inspect follows the active header even when unlinked and swapped")
        let second = pair.panes[swapped ? 0 : 1]
        let origin = second.contentView.bounds.origin
        second.move(to: NSPoint(x: origin.x + 0.25, y: origin.y))
        try check(!pair.framing.lastB && pair.framing.b == presentation.framing?.b,
                  "rounding a restored scroll origin must not choose a different proof for Split")
        second.move(to: NSPoint(x: origin.x + 1, y: origin.y))
        try check(pair.framing.lastB && pair.framing.b.centerX > 0.75,
                  "a one-point pan still selects B for Split")
    }
}

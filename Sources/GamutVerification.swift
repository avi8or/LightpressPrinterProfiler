import AppKit

func verifyGamutThumbnails()throws {
    for scale in [1,2] {
        let n=44*scale
        func pixels(_ style:SolidLook.Style,tint:NSColor?=nil)throws->[SIMD4<UInt8>] {
            guard let image=GamutThumbnail.image(style,tint:tint),image.size==NSSize(width:44,height:44),
                  let source=image.representations.compactMap({$0 as? NSBitmapImageRep}).first(where:{$0.pixelsWide==n && $0.pixelsHigh==n})?.cgImage,
                  let bitmap=CGContext(data:nil,width:n,height:n,bitsPerComponent:8,bytesPerRow:n*4,
                                       space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),
                  let data=bitmap.data else{throw WorkError("Missing \(scale)× sRGB thumbnail for \(style.title).")}
            bitmap.draw(source,in:CGRect(x:0,y:0,width:n,height:n))
            let pixels=withExtendedLifetime(bitmap){
                Array(UnsafeBufferPointer(start:data.assumingMemoryBound(to:SIMD4<UInt8>.self),count:n*n))
            }
            guard pixels[0].w==0,pixels.filter({$0.w>0 && $0.w<255}).count>n else{
                throw WorkError("The \(scale)× \(style.title) preview needs antialiased edges.")
            }
            return pixels
        }
        let solid=try pixels(.solid),wire=try pixels(.wireframe),both=try pixels(.both)
        let red=try pixels(.solid,tint:NSColor(srgbRed:1,green:0,blue:0,alpha:1))
        guard solid.map(\.w)==both.map(\.w),solid != both,wire.filter({$0.w>0}).count<solid.filter({$0.w>0}).count,
              solid.contains(where:{$0.y>128 && $0.z<100}),red.map(\.w)==solid.map(\.w),
              red.contains(where:{$0.x>128}),red.allSatisfy({$0.y==0 && $0.z==0}) else{
            throw WorkError("The \(scale)× sRGB style thumbnails lost their surface, grid or custom tint.")
        }
    }
    print("Verified 1× and 2× antialiased sRGB previews, wireframe, solid with wire and custom tint.")
}

func verifyGamutRepresentations()throws {
    try verifyGamutThumbnails()
    var failures=[String]()
    func expect(_ result:Bool,_ detail:String){if !result {failures.append(detail)}}
    func box(_ width:Double,_ occupied:Range<Int>)->[[NSPoint]] {
        let square=[NSPoint(x:-width,y:-width),NSPoint(x:width,y:-width),NSPoint(x:width,y:width),NSPoint(x:-width,y:width)]
        return (0..<100).map{occupied.contains($0) ? square:[]}
    }
    let small=box(10,0..<100),large=box(30,0..<100),trimmed=box(10,20..<80)
    let caps=GamutCoverage.difference([Lab(l:100,a:0,b:0),Lab(l:0,a:0,b:0)],of:small,against:large)
    expect(caps.allSatisfy{abs($0)<1e-9},"coincident cap centers should be neutral, got \(caps)")
    let edge=GamutCoverage.excess(Lab(l:83,a:14,b:0),over:trimmed)
    expect(abs(edge-5)<1e-9 && abs(GamutCoverage.excess(Lab(l:79,a:0,b:0),over:trimmed)+1)<1e-9,"offset cap outside/inside distances should be 5 and −1, got outer distance \(edge)")

    let names=["sRGB Profile","Display P3","AdobeRGB1998","ROMM RGB","Generic RGB Profile","DCI(P3) RGB","ITU-709","Generic Lab Profile"]
    let folder=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles")
    let files=names.enumerated().compactMap{ProfileCatalog.entry(folder.appendingPathComponent($1+".icc"),source:.project,origin:"Gamut check",name:String($0+1)+" "+$1)}
    guard files.count==8 else{throw WorkError("Missing system verification profile.")}
    let gray=try GamutSamples(WorkICC(folder.appendingPathComponent("Generic Gray Gamma 2.2 Profile.icc")))
    let grayPlot=WorkPlot([gray],names:["Gray"],l:50)
    expect(grayPlot.accessibilityLabel()?.contains("one point")==true,"gray L* 50 should announce one color: "+(grayPlot.accessibilityLabel() ?? ""))
    let browser=ProfileBrowser(),pane=ContextInspector(),window=NSWindow(contentRect:NSRect(x:0,y:0,width:1180,height:720),styleMask:.titled,backing:.buffered,defer:false)
    window.isReleasedWhenClosed=false;window.contentView=browser.view
    defer{browser.selectionChanged=nil;pane.populate=nil;window.close()}
    _=pane.view;pane.populate={browser.inspect($0,files:$1)}
    browser.show(files,folders:[]);browser.inspect(files.map(\.url),view:.gamut);pane.refresh()
    let shown=descendants(browser.view,WorkPlot.self).first?.names ?? []
    let legend=descendants(browser.view,NSTextField.self).map(\.stringValue)
    let inspector=descendants(pane.view,NSTextField.self).map(\.stringValue)
    expect(shown.count==7 && shown.last.map{legend.contains("G · "+$0) && inspector.contains("G · "+$0)}==true && WorkPlot.color(6) != WorkPlot.color(0),"seven drawable profiles must have distinct first/seventh colors and matching G labels")
    expect(legend.contains{$0.hasPrefix("7 profiles · ") && $0.contains("No drawable gamut:")} && !inspector.contains(where:{$0.contains(files.last!.name)}),"the unsupported Lab profile is excluded from the drawing count and analysis")

    var display=NSColorSpace.sRGB
    browser.displayColorSpace={_ in display}
    browser.inspect([files[0].url],view:.solid)
    guard let reference=descendants(browser.view,NSPopUpButton.self).first(where:{$0.accessibilityLabel()=="Reference color space"}) else{throw WorkError("Missing 3D reference control.")}
    reference.selectItem(at:1);_=reference.sendAction(reference.action,to:reference.target)
    pane.refresh()
    func coverage()->String {descendants(pane.view,NSTextField.self).map(\.stringValue).first{$0.contains("covers ")} ?? ""}
    let before=coverage()
    browser.selectionChanged={pane.refresh()}
    display = .displayP3
    NotificationCenter.default.post(name:NSWindow.didChangeScreenNotification,object:window)
    let after=coverage()
    expect(before.contains("covers 100%") && !after.isEmpty && before != after,"This display coverage should change from sRGB to P3 on the window notification: \(before) → \(after)")
    reference.selectItem(at:0);_=reference.sendAction(reference.action,to:reference.target)
    browser.comparisonWorkspaceActive=true
    var missing=files[1]
    missing.fileIssue="The original ICC bytes are unavailable."
    browser.show([files[0],missing],folders:[])
    let ordered=[files[0].url,missing.url]
    browser.openComparison(preferred:ordered,scope:nil)
    func status(_ text:String)->Bool {
        descendants(browser.view,NSTextField.self).contains{$0.stringValue==text && !$0.isHiddenOrHasHiddenAncestor}
    }
    expect(browser.selected.map(\.url)==ordered && status("Profile B unavailable"),"opening a missing revision must retain its identity")
    for view in [ProfileBrowser.ViewMode.gamut,.solid] {
        browser.inspect(ordered,view:view)
        expect(status("Profile B unavailable") && !status("Viewing one gamut"),"a missing B was treated as a single-profile choice")
        if view == .gamut {
            expect(descendants(browser.view,WorkPlot.self).first?.names==[files[0].name],"the missing ICC's bytes were plotted")
        }else{
            expect(browser.solid.count==1 && descendants(browser.view,GamutAppearanceEditor.self).map(\.subject)==["Profile A"],"3D needs only A when B is unavailable")
        }
        browser.inspect(Array(ordered.reversed()),view:view)
        expect(status("Profile A unavailable"),"missing A must not relabel B")
        if view == .gamut {
            expect(descendants(browser.view,WorkPlot.self).first?.slots==[1],"B needs its own dashed orange line when A is missing")
        }
        browser.inspect([files[0].url],view:view)
        expect(status("Viewing one gamut") && descendants(browser.view,NSPopUpButton.self).contains{$0.titleOfSelectedItem=="Choose second profile…"},"a single gamut needs a visible second-profile action")
    }
    browser.show(files,folders:[]);browser.inspect(ordered,view:.solid)
    let editors=descendants(browser.view,GamutAppearanceEditor.self)
    guard editors.count==2 else{throw WorkError("Expected two visible 3D appearance sections.")}
    func command(_ index:Int,_ title:String)throws {
        let menu=editors[index].actionMenu()
        guard let item=menu.item(withTitle:title),let action=item.action,NSApp.sendAction(action,to:item.target,from:item) else{
            throw WorkError("Missing gamut command "+title)
        }
    }
    let first=editors[0].look,second=editors[1].look
    try command(1,"Copy appearance");try command(0,"Paste appearance")
    expect(editors[0].look==second && status("Comparing two gamuts"),"paste should match both appearances")
    try command(0,"Reset appearance");try command(1,"Match Profile A")
    expect(editors[0].look==first && editors[1].look==first,"reset and match should restore the original style")
    try command(1,"Remove second profile")
    expect(browser.selected.map(\.url)==[ordered[0]] && status("Viewing one gamut"),"removing B should preserve A")
    var linkedA=files[0],linkedB=files[0]
    linkedA.projectID=UUID();linkedA.occurrence=UUID()
    linkedB.projectID=UUID();linkedB.occurrence=UUID()
    browser.show([linkedA,linkedB],folders:[])
    browser.inspect([linkedA,linkedB],view:.solid)
    func linkedRows()throws->[GamutAppearanceEditor] {
        let rows=descendants(browser.view,GamutAppearanceEditor.self).filter{$0.subject.hasPrefix("Profile")}
        guard rows.count==2 else{throw WorkError("Linked revisions lost a 3D appearance editor.")}
        return rows
    }
    let linked=try linkedRows()
    guard let hide=descendants(linked[1],NSButton.self).first(where:{$0.accessibilityLabel()=="Hide Profile B"}) else{
        throw WorkError("Missing visibility command for linked B.")
    }
    hide.performClick(nil)
    linked[0].setLook(.init(style:.both,paint:.single(.systemGreen)))
    expect(status("Viewing one gamut"),"Hiding B hid its linked partner.")
    reference.selectItem(at:2);_=reference.sendAction(reference.action,to:reference.target)
    let refreshed=try linkedRows()
    expect(!refreshed[0].look.hidden && refreshed[0].look.style == .both && refreshed[1].look.hidden &&
           refreshed[1].look.style == .wireframe && status("Viewing one gamut"),"A reference change shared the appearances of linked revisions.")
    browser.inspect([linkedA,linkedB],view:.gamut)
    browser.inspect([linkedA,linkedB],view:.solid)
    let reopened=try linkedRows()
    expect(reopened[0].look==linked[0].look && reopened[1].look.hidden,"Leaving 3D shared the appearance of linked revisions.")
    if let item=reopened[1].actionMenu().item(withTitle:"Match Profile A"),let action=item.action {
        _=NSApp.sendAction(action,to:item.target,from:item)
        var expected=reopened[0].look;expected.hidden=true
        expect(reopened[1].look==expected && status("Viewing one gamut"),"Match Profile A revealed hidden B.")
        guard let hideA=descendants(reopened[0],NSButton.self).first(where:{$0.accessibilityLabel()=="Hide Profile A"}),
              let showAll=descendants(browser.view,NSButton.self).first(where:{$0.title=="Show profiles"}) else{
            throw WorkError("Missing visibility controls for hidden profiles.")
        }
        hideA.performClick(nil)
        expect(reopened.allSatisfy{$0.look.hidden} && !showAll.isHidden,"Show profiles was unavailable when both volumes were hidden.")
        showAll.performClick(nil)
        expected.hidden=false
        expect(reopened.allSatisfy{$0.look==expected} && status("Comparing two gamuts"),"Show profiles lost the matched appearances.")
    }else{failures.append("The linked occurrence has no Match Profile A action.")}
    if !failures.isEmpty {throw WorkError(failures.joined(separator:"\n"))}
}

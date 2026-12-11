import AppKit

func verifyGamutRepresentations()throws {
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
    if !failures.isEmpty {throw WorkError(failures.joined(separator:"\n"))}
}

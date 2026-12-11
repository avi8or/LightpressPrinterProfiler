import AppKit
import UniformTypeIdentifiers

/// A wanted color as one profile would print it: the printer RGB the profile's absolute colorimetric table gives
/// for the color, the color the profile predicts for that RGB, and how far that lies from the color wanted.
struct WantedChartRow:Equatable {
    let color:WantedColor,rgb:[Double],printable:Lab,difference:Double
}

enum WantedChart {
    /// Device RGB, each channel from 0 to 1, for CIELAB (D50) colors through a profile's Lab-to-device table of
    /// one intent, looked up by ArgyllCMS's xicclu: `a` absolute colorimetric, `r` relative, `p` perceptual.
    static func recipes(_ labs:[Lab],profile:URL,intent:String="a")throws->[[Double]] {
        guard !labs.isEmpty else{return []}
        let task=Process(),output=Pipe()
        let input=FileManager.default.temporaryDirectory.appendingPathComponent("lightpress-xicclu-"+UUID().uuidString)
        try Data(labs.map{String(format:"%.6f %.6f %.6f\n",$0.l,$0.a,$0.b)}.joined().utf8).write(to:input,options:.withoutOverwriting)
        defer{try? FileManager.default.removeItem(at:input)}
        let handle=try FileHandle(forReadingFrom:input);defer{try? handle.close()}
        task.executableURL=try argyllTool("xicclu");task.arguments=["-fb","-i"+intent,"-pl",profile.path]
        task.standardInput=handle;task.standardOutput=output;task.standardError=FileHandle.nullDevice
        try task.run()
        let text=String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
        task.waitUntilExit()
        // xicclu answers each color with a line that ends in the device values and "[RGB]", then "(clip)" if it clipped them.
        let found=text.split(whereSeparator:\.isNewline).compactMap{line->[Double]? in
            guard let end=line.range(of:" [RGB]"),let arrow=line[..<end.lowerBound].range(of:"-> ",options:.backwards) else{return nil}
            let values=line[arrow.upperBound..<end.lowerBound].split(separator:" ").compactMap{Double($0)}
            return values.count==3 ? values.map{min(1,max(0,$0))}:nil
        }
        guard task.terminationStatus==0,found.count==labs.count else{
            throw WorkError("ArgyllCMS could not look these colors up in “\(profile.lastPathComponent)”. A chart needs an RGB profile with a Lab-to-device table.")
        }
        return found
    }
    /// Each color through a profile, in the list's order.
    static func rows(_ colors:[WantedColor],profile:URL)throws->[WantedChartRow] {
        guard !colors.isEmpty else{return []}
        let icc=try WorkICC(profile)
        guard icc.space=="RGB " else{throw WorkError("“\(icc.name)” is not an RGB profile, so it gives no printer RGB to put on a chart.")}
        let rgb=try recipes(colors.map(\.lab),profile:profile)
        let printed=try icc.predict(rgb.flatMap{$0}.map(Float.init),absolute:true)
        return zip(colors,zip(rgb,printed)).map{WantedChartRow(color:$0,rgb:$1.0,printable:$1.1,difference:workDE00($0.lab,$1.1))}
    }
    /// The chart's patches: one for each color, in the list's order, carrying its name and the values wanted.
    /// It is a chart for looking and measuring, so its patches are checks and none joins a fit.
    static func target(_ rows:[WantedChartRow],encoding:TargetEncoding,profileSHA256:String?)->SupplementalTarget {
        SupplementalTarget(purpose:.verification,profileSHA256:profileSHA256,fitSHA256:nil,patches:rows.map{
            .init(rgb:encoding.delivered($0.rgb),role:"validation",name:$0.color.name,wanted:$0.color.lab,condition:$0.color.condition,suppliedByArtist:$0.color.suppliedByArtist)
        })
    }
}

/// A file's RGB as it would print: converted from its working space to the printer's RGB by one rendering intent,
/// as an application printing through the profile converts it, and then read as the color the profile predicts.
struct FilePrint {
    static let spaces:[(name:String,space:CFString)]=[("sRGB",CGColorSpace.sRGB),("Adobe RGB (1998)",CGColorSpace.adobeRGB1998),("Display P3",CGColorSpace.displayP3),("ProPhoto RGB",CGColorSpace.rommrgb)]
    private let transform:ProofDeviceTransform,printer:WorkICC
    init(space:CFString,printer:WorkICC,intent:ProofIntent,bpc:Bool)throws {
        guard let data=CGColorSpace(name:space)?.copyICCData() else{throw WorkError("This working space is not available.")}
        transform=try ProofDeviceTransform(source:WorkICC(data:data as Data,fallbackName:"Working space"),printer:printer,intent:intent,bpc:bpc);self.printer=printer
    }
    /// The color each file RGB prints as; channels run from 0 to 1.
    func printed(_ rgb:[[Double]])throws->[Lab] {
        guard !rgb.isEmpty else{return []}
        return try printer.predict(try transform.recipes(rgb.flatMap{$0}.map(Float.init)).map{Float($0)/65535},absolute:true)
    }
    /// For each color, the file RGB found to print nearest it, and what that prints as. No table runs from a
    /// printed color back to a file value through an intent, so the value is searched for: from each of the
    /// four nearest of a 17 × 17 × 17 grid of file values, to whichever of its 26 neighbours prints nearer, in
    /// steps halved down to 1/2048, keeping the nearest of the four.
    /// Nearness is distance in L*a*b*, and the colors asked for are printable ones. ΔE00 is not used to search:
    /// for a color far outside the gamut it rates a gray nearer a vivid violet than any violet the printer has.
    func nearest(to wanted:[Lab])throws->[(rgb:[Double],printed:Lab)] {
        guard !wanted.isEmpty else{return []}
        let side=17,starts=4,grid=(0..<side*side*side).map{i in [i%side,i/side%side,i/(side*side)].map{Double($0)/Double(side-1)}},seen=try printed(grid)
        // Four searches for each color, side by side: best[color*starts+start].
        var best=wanted.flatMap{lab->[(rgb:[Double],printed:Lab,distance:Double)] in
            let distances=seen.map{$0.distance(lab)}
            return distances.indices.sorted{distances[$0]<distances[$1]}.prefix(starts).map{(grid[$0],seen[$0],distances[$0])}
        }
        let moves=(0..<27).filter{$0 != 13}.map{[$0%3-1,$0/3%3-1,$0/9-1].map(Double.init)}
        var step=0.5/Double(side-1),rounds=0
        while step>=1.0/2048,rounds<400 {
            rounds+=1
            // Every color's neighbours go through the profile together.
            let tries=best.flatMap{found in moves.map{move in zip(found.rgb,move).map{min(1,max(0,$0+$1*step))}}}
            let prints=try printed(tries)
            var moved=false
            for index in best.indices {
                for move in moves.indices {
                    let distance=prints[index*moves.count+move].distance(wanted[index/starts])
                    if distance<best[index].distance-1e-6 {best[index]=(tries[index*moves.count+move],prints[index*moves.count+move],distance);moved=true}
                }
            }
            if !moved {step/=2}
        }
        return wanted.indices.map{colour in
            let found=best[colour*starts..<(colour+1)*starts].min{$0.distance<$1.distance}!
            return (found.rgb,found.printed)
        }
    }
}

/// The sheet that shows the wanted colors through a profile before a chart is made of them: for each color the
/// values wanted, the color the profile's absolute colorimetric table places it at, and the ΔE00 between the two. A second section gives
/// the same colors as a file would hold them: the RGB, in a working space, that prints nearest each through the
/// profile by a rendering intent, and what a value the file holds now is predicted to print as.
final class WantedChartForm:NSObject {
    let spaceMenu=NSPopUpButton(frame:.zero,pullsDown:false),intentMenu=NSPopUpButton(frame:.zero,pullsDown:false)
    let compensation=NSButton(checkboxWithTitle:"Black point compensation",target:nil,action:nil)
    let colorMenu=NSPopUpButton(frame:.zero,pullsDown:false),now=["R","G","B"].map{channel in let field=FormTextField(string:"");field.setAccessibilityLabel("File "+channel+" now");return field}
    /// For each color, by its place in the list: the file RGB that prints nearest it and what that prints as.
    private(set) var fileGrid:WorkGrid?,nearest=[(rgb:[Double],printed:Lab)]()
    /// The value the file holds now for a color, by the color's name, with each channel from 0 to 1.
    private(set) var held=[String:[Double]]()
    private let fileBox=NSView()
    static let fileColumns=["Wanted color","Nearest file RGB","Prints as","ΔE00","File RGB now","Prints as","ΔE00"]
    let sheet=NSWindow(contentRect:.zero,styleMask:[.titled],backing:.buffered,defer:true)
    let profileMenu=NSPopUpButton(frame:.zero,pullsDown:false),problem=NSTextField(wrappingLabelWithString:"")
    let activity=NSProgressIndicator()
    private lazy var notice=workStack([activity,problem])
    private(set) var grid:WorkGrid?,rows=[WantedChartRow](),profile:URL?
    private var profileRequest=UUID(),fileRequest=UUID()
    private var fileKey:String?,fileTransform:FilePrint?
    private(set) var loadingProfile=false,loadingFile=false
    private lazy var retry=WorkButton("Retry"){[weak self] in
        guard let self,let url=profile else{return}
        if rows.isEmpty {choose(url)}else{fileKey=nil;showFile()}
    }
    private(set) lazy var cancel=WorkButton("Cancel"){[weak self] in self?.close()}
    private(set) lazy var done=WorkButton("Lay Out Chart…"){[weak self] in
        guard let self,let profile=self.profile,!self.rows.isEmpty else{return}
        self.close();self.submit(profile,self.rows)
    }
    private var width:NSLayoutConstraint?
    private let colors:[WantedColor],submit:(URL,[WantedChartRow])->Void,tableBox=NSView()
    static let columns=["Wanted color","Wanted L* a* b*","Absolute colorimetric L* a* b*","ΔE00","Printer RGB"]

    init(colors:[WantedColor],profiles:[CatalogProfile],submit:@escaping(URL,[WantedChartRow])->Void) {
        self.colors=colors;self.submit=submit
        super.init()
        let heading=label("New chart from wanted colors",13,.semibold)
        // Only RGB printer profiles are listed: a chart is printed through one. Other Profile… still takes any RGB file, so a mis-tagged printer profile can be used.
        let offered=profiles.filter{$0.space=="RGB " && $0.purpose=="Printer output"}.sorted{$0.name.lowercased()<$1.name.lowercased()}
        profileMenu.addItem(withTitle:"No profile chosen")
        for (index,entry) in offered.enumerated() {
            let duplicates=offered.filter{$0.name==entry.name}
            var title=entry.name
            if duplicates.count>1 {
                title+=" · "+entry.origin
                if duplicates.filter({$0.origin==entry.origin}).count>1 {title+=" · "+String(index+1)}
            }
            let item=NSMenuItem(title:title,action:nil,keyEquivalent:"");item.representedObject=entry.url;item.toolTip=entry.url.path
            profileMenu.menu?.addItem(item)
        }
        profileMenu.menu?.addItem(.separator());profileMenu.addItem(withTitle:"Other Profile…");profileMenu.lastItem?.tag = -1
        profileMenu.target=self;profileMenu.action=#selector(chooseProfile);profileMenu.setAccessibilityLabel("Profile to print through")
        let facts=NSTextField(wrappingLabelWithString:"“Printer RGB” is the patch recipe from the profile’s absolute colorimetric table. “Absolute colorimetric L* a* b*” is the predicted print color. A smaller ΔE00 means a closer match to the wanted color. For out-of-gamut colors, the table can return a different match from the closest printable color.")
        facts.font = .systemFont(ofSize:12);facts.textColor = .secondaryLabelColor
        activity.style = .spinning;activity.controlSize = .regular;activity.isIndeterminate=true;activity.isDisplayedWhenStopped=false
        activity.setAccessibilityElement(false)
        problem.isHidden=true;notice.isHidden=true;notice.detachesHiddenViews=true
        done.keyEquivalent="\r";cancel.keyEquivalent="\u{1b}"
        let spacer=NSView();spacer.setContentHuggingPriority(.init(1),for:.horizontal)
        let buttons=workStack([spacer,cancel,done]),choice=workStack([label("Print through",13),profileMenu])
        spaceMenu.addItems(withTitles:FilePrint.spaces.map(\.name));spaceMenu.setAccessibilityLabel("Working space of the file")
        intentMenu.addItems(withTitles:[ProofIntent.perceptual,.relative].map(\.rawValue));intentMenu.setAccessibilityLabel("Rendering intent")
        colorMenu.addItems(withTitles:colors.map(\.name));colorMenu.setAccessibilityLabel("Color whose file value is entered")
        compensation.state = .on
        for control in [spaceMenu,intentMenu,compensation,colorMenu] as [NSControl] {control.target=self;control.action=#selector(fileChanged)}
        for field in now {field.target=self;field.action=#selector(valueEntered);field.placeholderString="0–255";field.widthAnchor.constraint(equalToConstant:64).isActive=true}
        let fileHeading=label("The same colors in a file",13,.semibold)
        let fileChoice=workStack([label("File in",13),spaceMenu,label("printed",13),intentMenu,compensation])
        let fileFacts=NSTextField(wrappingLabelWithString:"“Nearest file RGB” is the file value found to print closest to the patch’s predicted color with these settings. “File RGB now” is the value entered for the file. Each “Prints as” column predicts the print from the RGB beside it. Both “ΔE00” columns measure the difference from the wanted color.")
        fileFacts.font = .systemFont(ofSize:12);fileFacts.textColor = .secondaryLabelColor
        let entry=workStack([label("File value now for",13),colorMenu]+zip(["R","G","B"],now).flatMap{[label($0,13),$1] as [NSView]})
        retry.isHidden=true
        let form=workStack([heading,choice,facts,notice,retry,tableBox,fileHeading,fileChoice,fileFacts,fileBox,entry,buttons],vertical:true)
        form.detachesHiddenViews=true;form.spacing=10;form.edgeInsets = .init(top:18,left:20,bottom:16,right:20);form.setCustomSpacing(18,after:tableBox)
        for wide in [facts,notice,tableBox,fileFacts,fileBox,buttons] as [NSView] {wide.widthAnchor.constraint(equalTo:form.widthAnchor,constant:-40).isActive=true}
        width=form.widthAnchor.constraint(equalToConstant:560)
        width!.priority = .defaultHigh
        let tableHeight=tableBox.heightAnchor.constraint(equalToConstant:150)
        tableHeight.priority = .init(500)
        NSLayoutConstraint.activate([width!,tableHeight,tableBox.heightAnchor.constraint(greaterThanOrEqualToConstant:48),
            fileBox.heightAnchor.constraint(equalTo:tableBox.heightAnchor)])
        sheet.isReleasedWhenClosed=false;sheet.contentView=form
        if let first=offered.first {profileMenu.selectItem(at:1);choose(first.url)} else {show([])}
        sheet.setContentSize(form.fittingSize)
    }
    func fit(in parent:NSWindow) {
        guard let form=sheet.contentView else{return}
        sheet.fitOpeningContent(form.fittingSize,relativeTo:parent)
    }
    @objc private func chooseProfile() {
        guard let item=profileMenu.selectedItem else{return}
        if let url=item.representedObject as? URL {choose(url);return}
        guard item.tag == -1 else{profileRequest=UUID();loadingProfile=false;profile=nil;message(nil);show([]);return}
        // The profile is asked for here, in place, when the one wanted is not among those listed.
        let panel=NSOpenPanel();panel.allowedContentTypes=["icc","icm"].compactMap{UTType(filenameExtension:$0)};panel.message="Choose the RGB printer profile to print the chart through."
        panel.beginSheetModal(for:sheet){[weak self] answer in
            guard let self else{return}
            guard answer == .OK,let url=panel.url else{self.select(self.profile);return}
            self.offer(url)
        }
    }
    /// Lists a profile chosen from a file, and shows the colors through it.
    func offer(_ url:URL) {
        if profileMenu.itemArray.first(where:{($0.representedObject as? URL)==url})==nil {
            let item=NSMenuItem(title:url.deletingPathExtension().lastPathComponent,action:nil,keyEquivalent:"");item.representedObject=url
            profileMenu.menu?.insertItem(item,at:1)
        }
        choose(url)
    }
    private func select(_ url:URL?) {
        profileMenu.selectItem(at:profileMenu.itemArray.firstIndex{url != nil && ($0.representedObject as? URL)==url} ?? 0)
    }
    private func choose(_ url:URL) {
        let request=UUID();profileRequest=request;loadingProfile=true
        profile=url;select(url)
        show([]);message("Looking up colors in "+url.lastPathComponent+"…")
        let colors=self.colors
        DispatchQueue.global(qos:.userInitiated).async {[weak self] in
            let result=Result{try WantedChart.rows(colors,profile:url)}
            DispatchQueue.main.async {
                guard let self,self.profileRequest==request else{return}
                self.loadingProfile=false
                switch result {
                case .success(let found):self.message(nil);self.show(found)
                case .failure(let error):self.message(error.localizedDescription,error:true)
                }
            }
        }
    }
    private func message(_ text:String?,error:Bool=false){
        if text==nil,notice.isHidden {return}
        let running=text != nil && !error
        activity.isHidden = !running
        if running{activity.startAnimation(nil)}else{activity.stopAnimation(nil)}
        problem.textColor=error ? .systemRed:.labelColor
        problem.stringValue=text ?? "";notice.isHidden=text==nil;problem.isHidden=text==nil;retry.isHidden = !error
        if let parent=sheet.sheetParent {fit(in:parent)}
    }
    @objc private func fileChanged() {
        let name=colorMenu.titleOfSelectedItem ?? ""
        for (field,value) in zip(now,held[name] ?? []) {field.stringValue=String(format:"%g",(value*2550).rounded()/10)}
        if held[name]==nil {for field in now {field.stringValue=""}}
        showFile()
    }
    /// Takes the three fields as the value the file holds now for the chosen color; an incomplete entry is no value.
    @objc private func valueEntered() {
        let typed=now.compactMap{Double($0.stringValue.trimmingCharacters(in:.whitespaces).replacingOccurrences(of:",",with:"."))}.filter{(0...255).contains($0)}
        held[colorMenu.titleOfSelectedItem ?? ""]=typed.count==3 ? typed.map{$0/255}:nil
        showFile()
    }
    /// The file section's figures for the profile, working space and intent chosen.
    private func showFile() {
        func values(_ lab:Lab)->String {String(format:"%.1f  %.1f  %.1f",lab.l,lab.a,lab.b)}
        func rgb(_ value:[Double])->String {value.map{String(format:"%.1f",$0*255)}.joined(separator:"  ")}
        var listed=[[String]]()
        if let profile,!rows.isEmpty {
            let intent=intentMenu.indexOfSelectedItem==0 ? ProofIntent.perceptual:.relative
            let space=max(0,spaceMenu.indexOfSelectedItem),bpc=compensation.state == .on
            let key=[profileRequest.uuidString,String(space),intent.rawValue,String(bpc)].joined(separator:"/")
            if key != fileKey {
                fileKey=key;let request=UUID();fileRequest=request;fileTransform=nil;nearest=[];loadingFile=true
                replaceFileGrid([]);message("Finding the nearest file RGB values…")
                let target=rows.map(\.printable)
                DispatchQueue.global(qos:.userInitiated).async {[weak self] in
                    let result=Result{let transform=try FilePrint(space:FilePrint.spaces[space].space,printer:try WorkICC(profile),intent:intent,bpc:bpc)
                        return (transform,try transform.nearest(to:target))}
                    DispatchQueue.main.async {
                        guard let self,self.fileRequest==request else{return}
                        self.loadingFile=false
                        switch result {
                        case .success(let value):self.fileTransform=value.0;self.nearest=value.1;self.showFile()
                        case .failure(let error):self.fileKey=nil;self.message(error.localizedDescription,error:true)
                        }
                    }
                }
                return
            }
            guard let print=fileTransform else{return}
            do{
                let entered=rows.map{held[$0.color.name]},prints=try print.printed(entered.compactMap{$0})
                var next=0
                listed=zip(rows,nearest).enumerated().map{index,pair in
                    let (row,found)=pair
                    var line=[row.color.name,rgb(found.rgb),values(found.printed),String(format:"%.1f",workDE00(row.color.lab,found.printed))]
                    if let value=entered[index] {line += [rgb(value),values(prints[next]),String(format:"%.1f",workDE00(row.color.lab,prints[next]))];next+=1} else {line += ["","",""]}
                    return line
                }
                message(nil)
            }catch{message(error.localizedDescription,error:true)}
        }else{fileRequest=UUID();fileKey=nil;fileTransform=nil;nearest=[];loadingFile=false}
        replaceFileGrid(listed)
    }
    private func replaceFileGrid(_ listed:[[String]]){
        let made=WorkGrid(Self.fileColumns,listed,title:"Wanted colors as file values",swatches:[SwatchColumn(.lab(.d50),[2]),SwatchColumn(.lab(.d50),[5])])
        fileGrid?.removeFromSuperview();fileGrid=made
        made.translatesAutoresizingMaskIntoConstraints=false;fileBox.addSubview(made)
        NSLayoutConstraint.activate([made.topAnchor.constraint(equalTo:fileBox.topAnchor),made.bottomAnchor.constraint(equalTo:fileBox.bottomAnchor),
            made.leadingAnchor.constraint(equalTo:fileBox.leadingAnchor),made.trailingAnchor.constraint(equalTo:fileBox.trailingAnchor)])
        width?.constant=max(560,[grid,fileGrid].compactMap{$0?.preferredViewport().width}.max() ?? 0)+40
        if let parent=sheet.sheetParent {fit(in:parent)}
    }
    private func show(_ found:[WantedChartRow]) {
        rows=found;done.isEnabled = !found.isEmpty
        func values(_ lab:Lab)->String {String(format:"%.1f  %.1f  %.1f",lab.l,lab.a,lab.b)}
        let made=WorkGrid(Self.columns,found.map{[$0.color.name,values($0.color.lab),values($0.printable),String(format:"%.1f",$0.difference),$0.rgb.map{String(format:"%.1f",$0*100)}.joined(separator:"  ")]},
                          title:"Wanted colors through the profile",swatches:[SwatchColumn(.lab(.d50),[1]),SwatchColumn(.lab(.d50),[2])])
        grid?.removeFromSuperview();grid=made
        made.translatesAutoresizingMaskIntoConstraints=false;tableBox.addSubview(made)
        NSLayoutConstraint.activate([made.topAnchor.constraint(equalTo:tableBox.topAnchor),made.bottomAnchor.constraint(equalTo:tableBox.bottomAnchor),
            made.leadingAnchor.constraint(equalTo:tableBox.leadingAnchor),made.trailingAnchor.constraint(equalTo:tableBox.trailingAnchor)])
        showFile()
    }
    func close() {profileRequest=UUID();fileRequest=UUID();loadingProfile=false;loadingFile=false;activity.stopAnimation(nil);sheet.sheetParent?.endSheet(sheet)}
}

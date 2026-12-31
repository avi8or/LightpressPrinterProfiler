import AppKit

/// The paper color Simulate Paper shows for a printer profile, and what is known about its measurement
struct PaperWhite {
    let lab:Lab?,condition:String?,issue:String?
    let attribution:String?
    private let isPreview:Bool
    /// Nil for display and other profiles, whose white point is not a paper
    init?(_ icc:WorkICC,mode:String?,basis:ProfileBasis?,stored:ProfileMeasurements?,correction:PaperWhiteEdit?=nil,preview:PaperWhiteEdit?=nil) {
        guard icc.purpose=="Printer output" else{return nil}
        lab=preview?.lab ?? ProfileBrowser.ends(icc)?.white
        isPreview=preview != nil
        if let edit=preview ?? correction {
            condition=edit.condition
            attribution=(isPreview ? "Preview only":"Corrected profile")+" · "+edit.source
            if let lab,let paper=stored?.paper,workDE00(lab,paper)>2 {
                issue=String(format:"This white differs from the original blank-paper readings by %.1f ΔE00. The stored readings are unchanged.",workDE00(lab,paper))
            }else{issue=nil}
            return
        }
        attribution=nil
        condition=(mode ?? stored?.mode).map{$0+(basis?.fwa.map{" · FWA "+$0} ?? "")}
        if let tag=icc.mediaWhite {
            if tag.distance(Lab(l:100,a:0,b:0))<0.1 {
                issue="This profile records plain D50 as its paper white, so “Simulate Paper” can’t show the paper’s color."
            }else if let lab,let paper=stored?.paper,workDE00(lab,paper)>2 {
                issue=String(format:"The blank-paper readings stored in this profile differ from its paper white by %.1f ΔE00. Check which paper was measured.",workDE00(lab,paper))
            }else{issue=nil}
        }else{issue="This profile has no readable paper white, so “Simulate Paper” can’t show the paper’s color."}
    }
    static func difference(_ a:Self?,_ b:Self?)->Double? {
        guard let a=a?.lab,let b=b?.lab else{return nil}
        return workDE00(a,b)
    }
    static func modeNote(_ a:(letter:String,white:Self?),_ b:(letter:String,white:Self?))->String? {
        guard let first=a.white?.condition,let second=b.white?.condition,first != second else{return nil}
        return "\(a.letter) uses \(first) and \(b.letter) uses \(second). Part of the paper white difference can come from the measurement mode."
    }
    static func swatch(_ lab:Lab)->NSImage? {
        guard let color=SpotSwatchView.color(lab) else{return nil}
        return NSImage(size:NSSize(width:12,height:12),flipped:false){bounds in
            let shape=NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:2.5,yRadius:2.5)
            color.setFill();shape.fill();NSColor.tertiaryLabelColor.setStroke();shape.stroke()
            return true
        }
    }
    func line(for letter:String)->NSView {
        let values=lab.map(ProfileBrowser.compact) ?? "–"
        let kind=attribution==nil ? "":(isPreview ? "Preview · ":"Corrected · ")
        let text=label(kind+values+(condition.map{" · "+$0} ?? ""),11)
        text.font = .monospacedDigitSystemFont(ofSize:11,weight:.regular);text.textColor = .secondaryLabelColor
        text.lineBreakMode = .byTruncatingTail
        // The profile menu beside it stretches at low priority and would squeeze equal text to nothing
        text.setContentCompressionResistancePriority(.defaultLow+1,for:.horizontal)
        text.setAccessibilityLabel("Paper white for \(letter), L* a* b*: \(values), measurement mode \(condition ?? "not recorded")"+(attribution.map{", "+$0} ?? ""))
        let row=workStack([]);row.spacing=4
        if let image=lab.flatMap(Self.swatch) {
            let swatch=NSImageView(image:image);swatch.setAccessibilityElement(false);row.addArrangedSubview(swatch)
        }
        row.addArrangedSubview(text)
        if issue != nil {
            let mark=NSImageView(image:NSImage(systemSymbolName:"exclamationmark.triangle.fill",accessibilityDescription:"Paper white warning for "+letter)!)
            mark.contentTintColor = .systemOrange;mark.setAccessibilityHelp(issue)
            row.addArrangedSubview(mark)
        }
        row.toolTip=(attribution.map{$0+"\n"} ?? "")+"Paper white as D50 L* a* b*. Measurement mode: \(condition ?? "not recorded")."+(issue.map{"\n"+$0} ?? "")
        return row
    }
}

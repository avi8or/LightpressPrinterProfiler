import AppKit

struct PatchColor {
    enum Mode:Int,CaseIterable {
        case rgb,hsb,lab
        var title:String {["RGB","HSB","Lab (D50)"][rawValue]}
        var labels:[String] {
            switch self {
            case .rgb:return ["Red","Green","Blue"]
            case .hsb:return ["Hue (°)","Saturation (%)","Brightness (%)"]
            case .lab:return ["L*","a*","b*"]
            }
        }
        var shortLabels:[String] {
            switch self {
            case .rgb:return ["R","G","B"]
            case .hsb:return ["H°","S%","B%"]
            case .lab:return labels
            }
        }
        var limits:[ClosedRange<Double>] {
            switch self {
            case .rgb:return [0...255,0...255,0...255]
            case .hsb:return [0...360,0...100,0...100]
            case .lab:return [0...100,-150...150,-150...150]
            }
        }
        fileprivate func display(_ value:Double)->String {
            self == .rgb ? String(Int(value.rounded())):String(format:"%.2f",value)
        }
        fileprivate func components(_ rgb:[Int])throws->[Double] {
            if self == .rgb {return rgb.map(Double.init)}
            let color=NSColor(srgbRed:CGFloat(rgb[0])/255,green:CGFloat(rgb[1])/255,blue:CGFloat(rgb[2])/255,alpha:1)
            if self == .hsb {
                return [Double(color.hueComponent)*360,Double(color.saturationComponent)*100,Double(color.brightnessComponent)*100]
            }
            guard let xyz=CGColorSpace(name:CGColorSpace.genericXYZ),
                  let v=color.cgColor.converted(to:xyz,intent:.relativeColorimetric,options:nil)?.components else{
                throw WorkError("Couldn’t convert the patch to Lab. Enter RGB values instead.")
            }
            let lab=labFromXYZ(Double(v[0]),Double(v[1]),Double(v[2]))
            return [lab.l,lab.a,lab.b]
        }
    }

    private(set) var mode=Mode.rgb
    private(set) var fields=["","",""]
    private var device:[Int]?,limited=false
    // Preserve typed Lab and HSB because multiple inputs round to the same RGB patch
    private var entries=[Mode:[String]](),problems=[Mode:String]()
    var error:String? {fields.contains("") ? nil:problems[mode]}
    var rgb:[Int]? {problems[mode]==nil ? device:nil}
    var clipped:Bool {limited && rgb != nil}
    var values:[Double] {
        let fallback=(try? mode.components(device ?? [128,128,128])) ?? [50,0,0]
        let bounds=mode.limits
        return fields.indices.map{i in
            if let n=Self.number(fields[i]),bounds[i].contains(n){return n}
            return fallback[i]
        }
    }
    mutating func select(_ next:Mode) {
        guard mode != next else{return}
        mode=next
        if let prior=entries[mode] {fields=prior;return}
        fields=["","",""]
        guard let device else{return}
        do {fields=try next.components(device).map(next.display)}
        catch {problems[mode]=error.localizedDescription}
    }
    mutating func set(_ text:String,at channel:Int) {
        guard fields[channel] != text else{return}
        fields[channel]=text;update()
    }
    mutating func slide(_ value:Double,at channel:Int) {
        let range=mode.limits[channel],fallback=values
        for i in fields.indices where fields[i].isEmpty {fields[i]=mode.display(fallback[i])}
        fields[channel]=mode.display(min(range.upperBound,max(range.lowerBound,value)))
        update()
    }
    private static func number(_ text:String)->Double? {
        Double(text.trimmingCharacters(in:.whitespaces).replacingOccurrences(of:",",with:"."))
    }
    private func converted()throws->(rgb:[Int],clipped:Bool) {
        let color:NSColor
        switch mode {
        case .rgb:
            let values=fields.compactMap{Int($0.trimmingCharacters(in:.whitespaces))}
            guard values.count==3,values.allSatisfy({(0...255).contains($0)}) else{throw WorkError("Enter whole RGB values from 0 to 255.")}
            return (values,false)
        case .hsb:
            let v=fields.compactMap(Self.number)
            guard v.count==3,zip(mode.limits,v).allSatisfy({$0.contains($1)}) else{
                throw WorkError("Use 0–360° for hue and 0–100% for saturation and brightness.")
            }
            color=NSColor(hue:CGFloat(v[0])/360,saturation:CGFloat(v[1])/100,brightness:CGFloat(v[2])/100,alpha:1)
        case .lab:
            let lab=try WantedColor(name:"",l:fields[0],a:fields[1],b:fields[2]).lab
            guard let swatch=TableColorSpace.lab(.d50).color([lab.l,lab.a,lab.b]) else{
                throw WorkError("Couldn’t convert these Lab values to sRGB. Check the D50 Lab values or enter the patch in RGB.")
            }
            color=swatch
        }
        let components=[color.redComponent,color.greenComponent,color.blueComponent]
        let clipped=components.contains{$0 < -0.00001 || $0 > 1.00001}
        return (components.map{Int((255*min(1,max(0,$0))).rounded())},clipped)
    }
    private mutating func update(){
        do {
            let result=try converted()
            device=result.rgb;limited=result.clipped
            entries=[mode:fields];problems.removeAll()
        }catch{
            entries[mode]=fields;problems[mode]=error.localizedDescription
        }
    }
}

func verifyPatchColor()throws {
    var color=PatchColor()
    guard color.rgb==nil,color.error==nil,color.fields==["","",""],color.values==[128,128,128] else{
        throw WorkError("A blank patch supplied a color before an edit.")
    }
    color.set("24",at:0);color.select(.hsb);color.select(.rgb)
    guard color.fields==["24","",""],color.rgb==nil else{throw WorkError("Changing modes lost a partial RGB entry.")}
    color.slide(100.7,at:1)
    guard color.rgb==[24,101,128] else{throw WorkError("The slider changed another RGB channel.")}
    color.set("256",at:2)
    guard color.rgb==nil,color.error != nil else{throw WorkError("RGB accepted an out-of-range channel.")}
    color.select(.hsb)
    color.set("240",at:0);color.set("100",at:1);color.set("100",at:2)
    guard color.rgb==[0,0,255] else{throw WorkError("HSB hue or percentage conversion changed.")}
    color.set("360",at:0)
    guard color.rgb==[255,0,0] else{throw WorkError("360 degrees did not wrap to red.")}
    color.select(.lab)
    guard abs(color.values[0]-54.29)<0.3 else{throw WorkError("The patch editor did not convert sRGB to D50 Lab.")}
    color.set("54,29",at:0);color.set("80.81",at:1);color.set("69.89",at:2)
    guard let red=color.rgb,red[0]>=253,red[1]<8,red[2]<8 else{throw WorkError("The D50 Lab reference did not convert to sRGB red.")}
    color.set("150",at:1);color.set("-150",at:2)
    let fields=color.fields,limited=color.rgb
    color.select(.rgb);color.select(.hsb);color.select(.lab)
    guard limited != nil,color.clipped,color.fields==fields,color.rgb==limited else{throw WorkError("Switching modes lost a clipped Lab entry.")}
    color.set("nan",at:0)
    guard color.rgb==nil,color.error != nil else{throw WorkError("Lab accepted a nonfinite channel.")}
    print("Verified blank and partial patch entry, RGB sliders, HSB, D50 Lab, clipping and mode switching.")
}

import Foundation

struct PatchSheetCapacity {
    let nominal:Int,row:Int,reserved:Int
    var first:Int {nominal-reserved}

    init(nominal:Int,reserved:Int=0) {
        self.nominal=nominal;self.reserved=reserved;row=0
    }

    init(log:String)throws {
        func count(_ key:String)throws->Int {
            guard let start=log.range(of:key)?.upperBound,let value=Int(log[start...].prefix(while:\.isNumber)) else{
                throw WorkError("printtarg did not report "+key.trimmingCharacters(in:CharacterSet(charactersIn:" ="))+".")
            }
            return value
        }
        nominal=try count("patches per page = ")
        row=try count("Test patches per row = ")
        let idKey="Target ID rows in first page = "
        let idRows=log.contains(idKey) ? try count(idKey):0
        guard row>0,nominal>=row,idRows<=nominal/row,idRows*row<nominal else{
            throw WorkError("No test patches fit beside the target identification rows. Increase the sheet length.")
        }
        reserved=idRows*row
    }

    // Each printtarg invocation reserves a DTP20 identification row on its first sheet
    func slots(on sheets:Int)->Int {sheets>0 ? sheets*nominal-reserved:0}
    func pages(for count:Int)->Int {count>0 ? (count+reserved+nominal-1)/nominal:0}
    func patches(on page:Int,total:Int)->Int {max(0,min(total,slots(on:page))-slots(on:page-1))}

    static func validateResolution(flags:[String])throws {
        guard let value=flags.first(where:{$0.hasPrefix("-t") || $0.hasPrefix("-T")}),
              let dpi=Int(value.dropFirst(2)) else{return}
        func number(_ key:String)->Double {flags.first{$0.hasPrefix(key)}.flatMap{Double($0.dropFirst(key.count))} ?? 1}
        let scale=number("-a"),narrow:Double,spacer:Double
        switch flags.first(where:{$0.hasPrefix("-i")}) {
        case "-i3p":(narrow,spacer)=(16*scale,2)
        case "-iCM":(narrow,spacer)=(14*scale,1)
        case "-iSS":(narrow,spacer)=(7*scale,0)
        // DTP20 has stepped lengths and DTP41 and DTP51 have fixed or stepped widths
        // Use the smaller supported dimensions where a multiplier has no effect
        case "-i20":(narrow,spacer)=(6.5,0)
        case "-i22":(narrow,spacer)=(8*scale,0)
        case "-i41":(narrow,spacer)=(min(12.7,7.366*scale),2.032)
        case "-i51":(narrow,spacer)=(min(10.16,10.16*scale),1.778)
        default:(narrow,spacer)=(8*scale,1)
        }
        // Each patch needs an interior pixel and each spacer needs at least one pixel
        let gap=flags.contains("-n") ? 0:spacer*number("-A")*scale
        let threshold=max(3*25.4/narrow,gap>0 ? 25.4/gap:0)
        guard threshold.isFinite,threshold>0,threshold<=9600 else{
            throw WorkError("Increase the patch or spacer size for TIFF output.")
        }
        guard Double(dpi)>=threshold else{
            throw WorkError("Use at least \(Int(ceil(threshold))) dpi to preserve patches and spacers at this size.")
        }
    }
}

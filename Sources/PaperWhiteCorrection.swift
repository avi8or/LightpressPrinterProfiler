import Foundation
import ColorSync
import CryptoKit

extension WorkICC {
    static func paperWhiteTag(_ lab:Lab)throws->Data {
        let y=(lab.l+16)/116
        func inverse(_ f:Double)->Double {f>6.0/29 ? f*f*f:(116*f-16)*27/24389}
        let xyz=iccD50XYZ * SIMD3(inverse(y+lab.a/500),inverse(y),inverse(y-lab.b/200))
        var white=Data("XYZ ".utf8)+Data(count:4)
        for value in [xyz.x,xyz.y,xyz.z] {
            let fixed=(value*65536).rounded()
            guard fixed>0,fixed<=Double(Int32.max) else{throw WorkError("Enter a paper white with positive D50 XYZ values.")}
            withUnsafeBytes(of:Int32(fixed).bigEndian){white.append(contentsOf:$0)}
        }
        return white
    }

    func correctingPaperWhite(_ lab:Lab,name:String)throws->Data {
        let v4=version.hasPrefix("4.")
        guard purpose=="Printer output",channels>0,v4 || version.hasPrefix("2.") else {
            throw WorkError("Choose a compatible v2 or v4 printer output profile.")
        }
        // ICC.1 §6.3: explicit absolute transforms bypass the media white point.
        guard !tags.contains(where:{$0.signature=="D2B3" || $0.signature=="B2D3"}) else {
            throw WorkError("This profile has a separate absolute color transform. Changing its white point alone would give inconsistent proofs.")
        }
        guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,!name.utf8.contains(0),
              let unicode=name.data(using:.utf16BigEndian) else {
            throw WorkError("Enter a name for the corrected profile.")
        }
        func word(_ n:Int)->Data {withUnsafeBytes(of:UInt32(n).bigEndian){Data($0)}}
        let white=try Self.paperWhiteTag(lab)
        guard let edited=ColorSyncProfileCreateMutableCopy(profile)?.takeRetainedValue() else{throw WorkError("ColorSync couldn’t copy “"+self.name+"”.")}
        ColorSyncProfileSetTag(edited,"wtpt" as CFString,white as CFData)
        var localized=Data("mluc".utf8)+word(0)+word(1)+word(12)
        localized+=Data("enUS".utf8)+word(unicode.count)+word(28)+unicode
        var description=localized
        if !v4 {
            let ascii=Data(name.unicodeScalars.map{$0.isASCII ? UInt8($0.value):63})+Data([0])
            description=Data("desc".utf8)+word(0)+word(ascii.count)+ascii
            description+=word(0)+word(name.utf16.count+1)+unicode+Data(count:2+70)
        }
        ColorSyncProfileSetTag(edited,"desc" as CFString,description as CFData)
        if !v4 && !name.canBeConverted(to:.ascii) || tags.contains(where:{$0.signature=="dscm"}) {
            ColorSyncProfileSetTag(edited,"dscm" as CFString,localized as CFData)
        }
        guard var bytes=ColorSyncProfileCopyData(edited,nil)?.takeRetainedValue() as Data?,bytes.count>=132 else {
            throw WorkError("ColorSync couldn’t write the updated profile.")
        }
        bytes.replaceSubrange(84..<100,with:Data(count:16))
        if v4 {
            // ICC.1 §7.2.18 excludes flags, rendering intent and the ID itself.
            var normalized=bytes
            normalized.replaceSubrange(44..<48,with:word(0))
            normalized.replaceSubrange(64..<68,with:word(0))
            bytes.replaceSubrange(84..<100,with:Data(Insecure.MD5.hash(data:normalized)))
        }
        let check=try WorkICC(data:bytes,fallbackName:"")
        guard check.name==name,check.training==training,let tag=check.mediaWhite,workDE00(tag,lab)<0.01,
              let prediction=try check.predict(Self.neutral(space:space,step:1),absolute:true).first,workDE00(prediction,lab)<0.5 else {
            throw WorkError("ColorSync couldn’t confirm the new name, readings and paper white in “"+name+"”. The original is unchanged.")
        }
        return bytes
    }
}

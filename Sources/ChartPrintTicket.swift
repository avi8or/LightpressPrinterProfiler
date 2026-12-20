import Foundation

enum ChartPrintTicket {
    static let request="%cupsJobTicket: cups-disable-cmm"
    private static let end=Data("\n%%EndComments".utf8)

    static func verify(in folder:URL,stem:String,flags:[String])throws->String {
        guard !flags.contains(where:{$0.hasPrefix("-t") || $0.hasPrefix("-T")}) else{return ""}
        let eps=flags.contains("-e"),include = !flags.contains("-U")
        let files=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).filter{url in
            guard url.pathExtension.lowercased()==(eps ? "eps":"ps") else{return false}
            let base=url.deletingPathExtension().lastPathComponent
            return base==stem || (eps && base.hasPrefix(stem+"_") && Int(base.dropFirst(stem.count+1)) != nil)
        }
        guard !files.isEmpty else{throw WorkError("ArgyllCMS did not write a PostScript file for "+stem+".")}
        var corrected=0
        for file in files {
            var bytes=try Data(contentsOf:file,options:.mappedIfSafe)
            guard bytes.starts(with:"%!PS".utf8),let marker=bytes.prefix(65536).range(of:end) else{
                throw WorkError("Cannot verify the CUPS ticket in "+file.lastPathComponent+". Choose TIFF or PostScript instead.")
            }
            let ticket=Data(("\n"+request+"\n").utf8)
            let header=bytes.prefix(through:marker.lowerBound)
            if eps,!include,let match=header.range(of:ticket) {
                // ArgyllCMS 3.5.0 tests randomization instead of -U for EPS, so strip only its exact ticket in staging
                bytes.removeSubrange(match.lowerBound+1..<match.upperBound)
                try bytes.write(to:file,options:.atomic)
                corrected+=1
            }
            let actual=try Data(contentsOf:file,options:.mappedIfSafe).prefix(65536)
            guard let stop=actual.range(of:end),
                  (actual.prefix(through:stop.lowerBound).range(of:ticket) != nil)==include,
                  include || actual.prefix(through:stop.lowerBound).range(of:Data("cups-disable-cmm".utf8))==nil else{
                throw WorkError("ArgyllCMS did not honor the CUPS ticket choice for "+file.lastPathComponent+". Choose TIFF or PostScript instead.")
            }
        }
        let note=corrected>0 ? "Lightpress removed the cups-disable-cmm header left by printtarg -e -U in \(corrected) EPS file(s). ":""
        return note+"Verified the CUPS ticket is "+(include ? "present":"absent")+" in all \(files.count) print file(s) for "+stem+".\n"
    }
}

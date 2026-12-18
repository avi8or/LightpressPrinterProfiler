import Foundation

// An ICC v2 namedColor2 paper-white swatch has no continuous proof transform
private func namedColorProfile()->Data {
    func words(_ values:UInt32...)->Data {values.map(\.bigEndian).withUnsafeBytes{Data($0)}}
    func block(_ text:String,_ length:Int)->Data {Data(text.utf8)+Data(count:length-text.utf8.count)}
    func description(_ text:String)->Data {
        let value=Data((text+"\0").utf8)
        return Data("desc".utf8)+words(0,UInt32(value.count))+value+Data(count:78)
    }
    let d50=words(0xf6d6,0x10000,0xd32d)
    var header=words(0,0,0x02400000)+Data("nmclRGB Lab ".utf8)
    header += words(0x07e90001,0x00010000,0)+Data("acsp".utf8)+Data(count:28)+d50+Data(count:48)
    let color=Data("ncl2".utf8)+words(0,0,1,3)+Data(count:64)+block("Paper",32)+words(0xff008000,0x8000ffff,0xffffffff)
    let tags=[("desc",description("Named colors fixture")),("cprt",Data("text".utf8)+words(0)+Data("Lightpress test\0".utf8)),
              ("wtpt",Data("XYZ ".utf8)+words(0)+d50),("ncl2",color)]
    var body=Data()
    header += words(UInt32(tags.count))
    for (name,value) in tags {
        header += Data(name.utf8)+words(UInt32(132+12*tags.count+body.count),UInt32(value.count))
        body += value
        while !body.count.isMultiple(of:4) {body.append(0)}
    }
    header.replaceSubrange(0..<4,with:words(UInt32(header.count+body.count)))
    return header+body
}

func verifyNamedProfile(in folder:URL,artwork:ProofPixels?=nil)throws->CatalogProfile {
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let file=folder.appendingPathComponent(UUID().uuidString+".icc")
    let absent=Result{try WorkICC(file)}
    guard case .failure(let missing as CocoaError)=absent,missing.code == .fileReadNoSuchFile else{
        throw WorkError("Opening a missing profile must report a file error.")
    }
    try namedColorProfile().write(to:file,options:.withoutOverwriting)
    let icc=try WorkICC(file)
    guard icc.purpose=="Named colors",icc.tags.contains(where:{$0.signature=="ncl2"}),
          let entry=ProfileCatalog.entry(file,source:.imported,origin:"Test"),entry.name=="Named colors fixture" else{
        throw WorkError("The test profile did not open as a named-color catalog entry.")
    }
    let pixels:ProofPixels
    if let artwork {pixels=artwork}
    else {
        let ramps=folder.appendingPathComponent("Ramps.tif")
        try ProofPixels.reference(at:ramps)
        pixels=try ProofPixels(ramps)
    }
    let result=Result{try pixels.render(icc,perceptual:false,bpc:false,paper:false)}
    guard case .failure(let error as WorkError)=result,error.message=="This profile doesn’t support the selected proof settings." else{
        throw WorkError("A named-color profile must fail at proof setup.")
    }
    print("Verified separate failures for a missing ICC and a named-color proof.")
    return entry
}

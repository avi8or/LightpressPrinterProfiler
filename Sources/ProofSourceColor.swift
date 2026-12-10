import Foundation
import ImageIO

/// ImageIO can supply sRGB even when the file has no color declaration. Inspect the container
/// before using its decoded color space for a proof that will also be opened in another application.
enum ProofSourceColor {
    static func profile(in url:URL,reader:CGImageSource,decoded:Data,metadata:[String:Any])throws->Data? {
        let type=CGImageSourceGetType(reader) as String? ?? ""
        switch type {
        case "public.jpeg":
            let data=try Data(contentsOf:url,options:.mappedIfSafe)
            return jpegProfile(data)
        case "public.png":
            if let png=metadata[kCGImagePropertyPNGDictionary as String] as? [String:Any],
               png[kCGImagePropertyPNGsRGBIntent as String] != nil ||
               (png[kCGImagePropertyPNGChromaticities as String] != nil && png[kCGImagePropertyPNGGamma as String] != nil) {return decoded}
            let data=try Data(contentsOf:url,options:.mappedIfSafe)
            var p=8
            while p+12<=data.count {
                let size=number(data,p,4),type=String(decoding:data[p+4..<p+8],as:UTF8.self)
                guard size<=data.count-p-12 else{return nil}
                if type=="iCCP"{return size>2 ? decoded:nil}
                if type=="cICP",size==4,data[p+8] != 2,data[p+9] != 2 {return decoded}
                if type=="IDAT"{break}
                p+=12+size
            }
            return nil
        case "public.heic","public.heif":
            return try heifProfile(Data(contentsOf:url,options:.mappedIfSafe),decoded:decoded)
        case "public.tiff":
            // For TIFF, ImageIO omits ProfileName when there is no tagged profile.
            return metadata[kCGImagePropertyProfileName as String] != nil ? decoded:nil
        default:return nil
        }
    }

    private static func number(_ data:Data,_ p:Int,_ count:Int)->Int {
        data[p..<p+count].reduce(0){$0*256+Int($1)}
    }

    private static func jpegProfile(_ data:Data)->Data? {
        guard data.starts(with:[0xff,0xd8]) else{return nil}
        var p=2,total=0,pieces=[Int:Data]()
        while p<data.count,data[p]==0xff {
            while p<data.count,data[p]==0xff {p+=1}
            guard p<data.count else{return nil}
            let marker=data[p];p+=1
            if marker==0xda || marker==0xd9 {break}
            if marker==1 || (0xd0...0xd7).contains(marker){continue}
            guard p+2<=data.count else{return nil}
            let size=number(data,p,2)
            guard size>=2,size<=data.count-p else{return nil}
            if marker==0xe2,size>=16,data[p+2..<p+14].elementsEqual("ICC_PROFILE\0".utf8) {
                let part=Int(data[p+14]),count=Int(data[p+15])
                guard part>0,part<=count,pieces[part]==nil,total==0 || total==count else{return nil}
                total=count;pieces[part]=Data(data[p+16..<p+size])
            }
            p+=size
        }
        guard total>0,pieces.count==total else{return nil}
        return (1...total).reduce(into:Data()){$0.append(pieces[$1]!)}
    }

    /// HEIF assigns color properties to individual images. A thumbnail's profile cannot
    /// establish the color space of the primary item.
    private static func heifProfile(_ data:Data,decoded:Data)->Data? {
        struct Box {let type:String,body:Range<Int>}
        func boxes(_ range:Range<Int>)->[Box] {
            var p=range.lowerBound,result=[Box]()
            while range.upperBound-p>=8 {
                var size=number(data,p,4),header=8
                if size==0 {size=range.upperBound-p}
                if size==1 {
                    guard range.upperBound-p>=16,number(data,p+8,4)==0 else{return []}
                    size=number(data,p+12,4);header=16
                }
                guard size>=header,size<=range.upperBound-p else{return []}
                result.append(Box(type:String(decoding:data[p+4..<p+8],as:UTF8.self),body:p+header..<p+size));p+=size
            }
            return result
        }
        guard let meta=boxes(data.indices).first(where:{$0.type=="meta"}),meta.body.count>=4 else{return nil}
        let children=boxes(meta.body.dropFirst(4))
        guard let pitm=children.first(where:{$0.type=="pitm"}),pitm.body.count>=6,
              let iprp=children.first(where:{$0.type=="iprp"}) else{return nil}
        let length=data[pitm.body.lowerBound]==0 ? 2:4
        guard pitm.body.count>=4+length else{return nil}
        let primary=number(data,pitm.body.lowerBound+4,length),properties=boxes(iprp.body)
        guard let ipco=properties.first(where:{$0.type=="ipco"}) else{return nil}
        let definitions=boxes(ipco.body)
        var declared:Data?
        for association in properties where association.type=="ipma" && association.body.count>=8 {
            let start=association.body.lowerBound,end=association.body.upperBound,idBytes=data[start]==0 ? 2:4
            let long=data[start+3]&1 != 0,width=long ? 2:1
            var p=start+8
            for _ in 0..<number(data,start+4,4) {
                guard end-p>=idBytes+1 else{return nil}
                let id=number(data,p,idBytes),count=Int(data[p+idBytes]);p+=idBytes+1
                guard count*width<=end-p else{return nil}
                if id==primary {
                    for i in 0..<count {
                        let slot=number(data,p+i*width,width)&(long ? 0x7fff:0x7f)
                        guard slot>0,slot<=definitions.count else{continue}
                        let box=definitions[slot-1],a=box.body.lowerBound
                        guard box.type=="colr",box.body.count>=4 else{continue}
                        switch String(decoding:data[a..<a+4],as:UTF8.self) {
                        case "prof","rICC": return Data(data[a+4..<box.body.upperBound])
                        case "nclx": if box.body.count>=11,number(data,a+4,2) != 2,number(data,a+6,2) != 2{declared=decoded}
                        default:break
                        }
                    }
                }
                p+=count*width
            }
        }
        return declared
    }
}

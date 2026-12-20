import Foundation
import ImageIO
import zlib

/// Require a source declaration because ImageIO can supply sRGB for untagged artwork
enum ProofSourceColor {
    static func profile(in url:URL,reader:CGImageSource,decoded:Data,metadata:[String:Any])throws->Data? {
        let type=CGImageSourceGetType(reader) as String? ?? ""
        switch type {
        case "public.jpeg":
            let data=try Data(contentsOf:url,options:.mappedIfSafe)
            return jpegProfile(data)
        case "public.png":
            return try pngProfile(Data(contentsOf:url,options:.mappedIfSafe),decoded:decoded,metadata:metadata)
        case "public.heic","public.heif":
            return try heifProfile(Data(contentsOf:url,options:.mappedIfSafe),decoded:decoded)
        case "public.tiff":
            return metadata[kCGImagePropertyProfileName as String] != nil ? decoded:nil
        default:return nil
        }
    }

    private static func number(_ data:Data,_ p:Int,_ count:Int)->Int {
        data[p..<p+count].reduce(0){$0*256+Int($1)}
    }

    private static func pngProfile(_ data:Data,decoded:Data,metadata:[String:Any])->Data? {
        guard let space=CGColorSpace(iccData:decoded as CFData) else{return nil}
        var tags=[String:Data](),p=8
        while data.count-p>=12 {
            let size=number(data,p,4),type=String(decoding:data[p+4..<p+8],as:UTF8.self)
            guard size<=data.count-p-12 else{return nil}
            if type=="IDAT" || type=="PLTE" {break}
            if ["iCCP","cICP","sRGB","gAMA","cHRM"].contains(type),size<=16_777_216 {
                let crc=data.withUnsafeBytes{crc32(0,$0.bindMemory(to:UInt8.self).baseAddress!+p+4,UInt32(size+4))}
                if Int(crc)==number(data,p+8+size,4) {
                    guard tags[type]==nil else{return nil}
                    tags[type]=data.subdata(in:p+8..<p+8+size)
                }
            }
            p+=size+12
        }
        // ImageIO can silently substitute its fallback space for unknown cICP or damaged iCCP data
        if let code=tags["cICP"],code.count==4,code[2]==0,code[3]==1 {
            let name:CFString?
            switch (code[0],code[1]) {
            case (1,13):name=CGColorSpace.sRGB
            case (12,13):name=CGColorSpace.displayP3
            case (1,8):name=CGColorSpace.linearSRGB
            case (12,8):name=CGColorSpace.linearDisplayP3
            default:name=nil
            }
            if let name {return CGColorSpace(name:name)==space ? decoded:nil}
        }
        if let tag=tags["iCCP"],let end=tag.firstIndex(of:0),(1...79).contains(end),tag.count>end+2,tag[end+1]==0 {
            // An embedded profile is only verified when its decoded bytes match the profile used for the pixels
            var size=UInt(decoded.count),count=UInt(tag.count-end-2)
            var bytes=[UInt8](repeating:0,count:decoded.count)
            let result=tag.withUnsafeBytes{uncompress2(&bytes,&size,$0.bindMemory(to:UInt8.self).baseAddress!+end+2,&count)}
            if result==Z_OK,size==decoded.count,count==tag.count-end-2,decoded.elementsEqual(bytes) {return decoded}
        }
        if let intent=tags["sRGB"],intent.count==1,intent[0]<4,CGColorSpace(name:CGColorSpace.sRGB)==space {return decoded}
        guard let chrm=tags["cHRM"],chrm.count==32,let gamma=tags["gAMA"],gamma.count==4,number(gamma,0,4)>0,
              let png=metadata[kCGImagePropertyPNGDictionary as String] as? [String:Any],
              png[kCGImagePropertyPNGChromaticities as String] != nil,png[kCGImagePropertyPNGGamma as String] != nil else{return nil}
        let xy=stride(from:0,to:32,by:4).map{number(chrm,$0,4)}
        for i in stride(from:0,to:8,by:2) where xy[i+1]==0 || xy[i]+xy[i+1]>100_000 {return nil}
        if space==CGColorSpace(name:CGColorSpace.sRGB) {
            guard xy==[31270,32900,64000,33000,30000,60000,15000,6000],number(gamma,0,4)==45455 else{return nil}
        }
        return decoded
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

    /// A thumbnail’s profile cannot identify the HEIF primary image’s color space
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

import Foundation

extension OriginalProofImage {
    func automaticPoints(in area:ProofCrop,excluding existing:[ProofPoint],count:Int,compositeOnWhite:Bool=false,
                         cancelled:()->Bool={false})throws->[ProofPoint] {
        guard area.fits(width,height) else{throw WorkError("The crop falls outside the image.")}
        guard count>0 else{return []}
        if cancelled(){throw CancellationError()}

        // Stagger a shared grid for all sample counts to avoid sampling the same phase of a repeating pattern
        let limit=128*128,rows=min(area.height,max(128,limit/area.width)),columns=min(area.width,limit/rows)
        var points=existing.filter(area.contains)
        let prior=points.count
        for y in 0..<rows {for x in 0..<columns {
            let u=(Double(x)+(Double(y)+0.5)/Double(rows))/Double(columns)
            let v=(Double(y)+(Double(x)+0.5)/Double(columns))/Double(rows)
            points.append(area.point(at:.init(x:u,y:v)))
        }}
        // Batch nearby pixels because each TIFF crop can trigger a fresh decode
        let samples=try nativeSamples(points,tileEdge:2048,cancelled:cancelled)
        if cancelled(){throw CancellationError()}
        let values=samples.map{compositeOnWhite ? $0.onWhite:$0.channels}
        let labs=try sourceLabs(values.flatMap{$0})
        func bin(_ lab:Lab)->Lab {
            Lab(l:(lab.l/5).rounded(),a:(lab.a/5).rounded(),b:(lab.b/5).rounded())
        }
        var population=[Lab:Int]()
        for i in prior..<samples.count where samples[i].alpha>0 {population[bin(labs[i]),default:0]+=1}
        var covered=Set((0..<prior).filter{samples[$0].alpha>0}.map{values[$0]})
        let candidates=(prior..<samples.count).filter{samples[$0].alpha>0 && !covered.contains(values[$0])}
        guard !candidates.isEmpty else{return []}

        // Limit the weight of broad flat areas so small subjects, shadows and neutrals still compete
        let weights=candidates.map{i in
            let lab=labs[i],frequency=Double(population[bin(lab)] ?? 1)
            let tone=lab.l<25 || hypot(lab.a,lab.b)<10 ? 1.3:1
            let x=points[i].x-area.x,y=points[i].y-area.y
            let inset=min((Double(min(x,area.width-1-x))+0.5)/Double(area.width),
                          (Double(min(y,area.height-1-y))+0.5)/Double(area.height))
            return (1+log2(frequency)/8)*tone*Double(samples[i].alpha)*(0.85+min(0.15,2*inset))
        }
        let span=Double(max(area.width,area.height))
        var colorGap=[Double](repeating:.infinity,count:candidates.count)
        var spatialGap=[Double](repeating:.infinity,count:candidates.count)
        func include(_ index:Int) {
            let anchor=labs[index],point=points[index]
            for (k,i) in candidates.enumerated() {
                let lab=labs[i],dl=lab.l-anchor.l,da=lab.a-anchor.a,db=lab.b-anchor.b
                colorGap[k]=min(colorGap[k],dl*dl+da*da+db*db)
                let dx=Double(points[i].x-point.x)/span,dy=Double(points[i].y-point.y)/span
                spatialGap[k]=min(spatialGap[k],dx*dx+dy*dy)
            }
        }
        // Exclude all visible prior colors in the crop but seed at most 256 distance updates
        for i in stride(from:0,to:prior,by:max(1,(prior+255)/256)) where samples[i].alpha>0 {
            if cancelled(){throw CancellationError()}
            include(i)
        }
        var selected=[ProofPoint]()
        while selected.count<count {
            if cancelled(){throw CancellationError()}
            var best:Int?,score = -1.0
            for (k,i) in candidates.enumerated() where !covered.contains(values[i]) {
                let point=points[i],dx=Double(point.x-area.x)+0.5-Double(area.width)/2
                let dy=Double(point.y-area.y)+0.5-Double(area.height)/2
                let center=1-(dx*dx+dy*dy)/(span*span)
                let spread=spatialGap[k].isInfinite ? center:spatialGap[k]/(0.01+spatialGap[k])
                let gap=colorGap[k].isInfinite ? 1:sqrt(colorGap[k])
                let value=weights[k]*(0.25+spread)*gap
                if value>score {best=i;score=value}
            }
            guard let best else{break}
            covered.insert(values[best])
            selected.append(points[best])
            include(best)
        }
        return selected
    }
}

import Foundation

extension PatchSheetCapacity {
    static let templateWarning="ArgyllCMS 3.5.0 can fail when creating DTP20 scan templates. Set Scan template to None for this reader."
}

/// Length follows the scan and width crosses it regardless of feed direction
struct I1ChartGeometry {
    let along,across,runIn,maximumTravel,minimumScale:Double
    let experimental:Bool

    init?(instrument:Int,guide:Int,polarized:Bool) {
        experimental=guide==3
        switch instrument {
        case 0:
            along=20;across=16;runIn=20
            maximumTravel=guide==2 ? 260:515
            // The 20 mm base length for printtarg -i3p needs 1.1× to meet X-Rite’s 22 mm freehand M3 minimum
            minimumScale=polarized && guide != 0 ? 1.1:1
        case 1,8,ChartReaderSettings.savedI1:
            along=10;across=8;runIn=10;maximumTravel=260
            // The i1Pro 2 guide (p. 41) requires 10 mm across the scan and printtarg scales both axes together
            minimumScale=instrument==1 ? 1.25:1
        default:return nil
        }
    }

    func patchSize(scale:Double)->CGSize {CGSize(width:across*scale,height:along*scale)}

    func travel(steps:Int,scale:Double,gapScale:Double)->Double {
        let gap=along/10*gapScale*scale
        // printtarg counts both end spacers in addition to the two clear areas
        return 2*runIn+Double(steps)*along*scale+(Double(steps)+1)*gap
    }

    func requirePass(steps:Int,scale:Double,gapScale:Double)throws {
        guard steps>0,scale>=minimumScale,scale.isFinite,gapScale>=0,gapScale.isFinite else{
            throw WorkError("Choose “Apply minimum” to use patches large enough for this reader.")
        }
        let distance=travel(steps:steps,scale:scale,gapScale:gapScale)
        guard experimental || distance<=maximumTravel+0.0001 else{
            throw WorkError("Each pass needs \(distance.formatted()) mm including the start and stop. Reduce the pass span to \(maximumTravel.formatted()) mm.")
        }
    }

    static func check(_ reference:WorkTable,preset:TargetPreset,flags:[String])throws {
        guard let instrument=preset.menus["instrument"],let guide=preset.menus["guide"],
              let setup=Self(instrument:instrument,guide:guide,polarized:preset.menus["condition"]==1) else{return}
        let scale=flags.first{$0.hasPrefix("-a")}.flatMap{Double($0.dropFirst(2))} ?? 1
        let gap=flags.first{$0.hasPrefix("-A")}.flatMap{Double($0.dropFirst(2))} ?? 1
        try setup.requirePass(steps:reference.metadata["STEPS_IN_PASS"].flatMap(Int.init) ?? 0,
                              scale:scale,gapScale:flags.contains("-n") ? 0:gap)
    }
}

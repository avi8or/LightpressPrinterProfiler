import Foundation

extension WorkICC {
    func requireRGBChart()throws {
        guard purpose=="Printer output",space=="RGB " else{
            throw WorkError("Lightpress generates charts for RGB printer profiles. Use Import to add a matching printer chart and its TI3 readings.")
        }
    }

    func spotPrediction(_ rgb:[Double],bases:[ProfileBasis])throws->Lab {
        guard purpose=="Printer output",space=="RGB ",rgb.count==3,rgb.allSatisfy({(0...1).contains($0)}) else{
            throw WorkError("Choose an RGB printer profile and a patch with valid RGB values.")
        }
        guard bases.allSatisfy({$0 == .standard}) else{
            throw WorkError("This profile has a different measurement basis. Use Validate with compatible readings, or read this patch without a baseline.")
        }
        // Measured reflection includes paper white, as in Validate
        guard let prediction=try predict(rgb.map(Float.init),absolute:true).first else{throw WorkError("“\(name)” returned no Lab prediction for this RGB patch. Verify the profile or read the patch without a baseline.")}
        return prediction
    }
}

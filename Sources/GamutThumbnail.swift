import AppKit
import simd

// The fixed camera lets tint changes reuse the projected sRGB surface
enum GamutThumbnail {
    private static let divisions = 16
    private static let width = 44 * 8

    private struct Pixel {
        var rgb = SIMD3<Float>.zero
        var depth = -Float.infinity
        var gridDistance = Float.infinity
        var light: Float = 0
    }

    private static func sheetRGB(_ sheet: Int, _ uv: SIMD2<Float>) -> SIMD3<Float> {
        let axis = sheet / 2
        var rgb = SIMD3<Float>.zero
        rgb[axis] = Float(sheet % 2)
        rgb[(axis + 1) % 3] = uv.x / Float(divisions)
        rgb[(axis + 2) % 3] = uv.y / Float(divisions)
        return rgb
    }

    private static let surface: [Pixel] = {
        guard let bytes=NSColorSpace.sRGB.iccProfileData,
              let profile=try? WorkICC(data:bytes,fallbackName:"sRGB"),
              let samples=try? GamutSamples(profile),samples.side==divisions+1,
              let mesh=GamutMesh(samples) else{return []}
        let n = divisions, yaw = Float.pi * 16 / 180, pitch = Float.pi * 26 / 180
        var vertices = [SIMD3<Float>]()
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for sample in mesh.points {
            let a = Float(sample.a), b = Float(sample.b), l = Float(sample.l) - 50
            let z = a * sin(yaw) - b * cos(yaw)
            let point = SIMD3(a * cos(yaw) + b * sin(yaw), z * sin(pitch) - l * cos(pitch),
                              z * cos(pitch) + l * sin(pitch))
            low = simd_min(low, point)
            high = simd_max(high, point)
            vertices.append(point)
        }
        let center = (low + high) / 2
        let scale = Float(width) * 0.9 / max(high.x - low.x, high.y - low.y)
        let middle = Float(width - 1) / 2
        let points = vertices.map { ($0 - center) * scale + SIMD3(middle, middle, 0) }
        var pixels = [Pixel](repeating: Pixel(), count: width * width)
        for sheet in 0..<6 {
            let start = sheet * (n + 1) * (n + 1)
            for row in 0..<n {
                for column in 0..<n {
                    for corner in 0...1 {
                        let x = column + corner, y = row + corner
                        let index = start + y * (n + 1) + x
                        let step = corner == 0 ? 1 : -1
                        draw(points[index], points[index + step], points[index + step * (n + 1)],
                             sheet: sheet, origin: SIMD2(Float(x), Float(y)), step: Float(step), into: &pixels)
                    }
                }
            }
        }
        return pixels
    }()

    private static func draw(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, sheet: Int,
                             origin: SIMD2<Float>, step: Float, into pixels: inout [Pixel]) {
        let u = b - a, v = c - a, normal = simd_cross(u, v)
        guard abs(normal.z) > 0.0001 else { return }
        // Screen-space derivatives keep wire width constant across sloping faces
        let dx = SIMD2(v.y, -u.y) / normal.z, dy = SIMD2(-v.x, u.x) / normal.z
        let distances = SIMD2(1 / hypot(dx.x, dy.x), 1 / hypot(dx.y, dy.y))
        let facing = simd_normalize(normal) * (normal.z > 0 ? Float(1) : -1)
        let light = 0.38 + 0.62 * max(0, simd_dot(facing, SIMD3<Float>(-0.48, -0.60, 0.64)))
        for y in Int(min(a.y, b.y, c.y))...Int(max(a.y, b.y, c.y)) {
            for x in Int(min(a.x, b.x, c.x))...Int(max(a.x, b.x, c.x)) {
                let st = (Float(x) - a.x) * dx + (Float(y) - a.y) * dy
                guard st.x >= -0.00001, st.y >= -0.00001, st.x + st.y <= 1.00001 else { continue }
                let depth = a.z + st.x * u.z + st.y * v.z
                let index = y * width + x
                guard depth > pixels[index].depth else { continue }
                let uv = origin + step * st
                let grid = (uv / Float(4)).rounded(.toNearestOrEven) * Float(4)
                let edge = simd_abs(uv - grid) * distances
                pixels[index] = Pixel(rgb: sheetRGB(sheet, uv), depth: depth, gridDistance: min(edge.x, edge.y), light: light)
            }
        }
    }

    private static let originals=SolidLook.Style.allCases.map{render($0,tint:nil)}
    static func image(_ style:SolidLook.Style, tint:NSColor?)->NSImage? {
        if let tint {return render(style,tint:tint)}
        return originals[style.rawValue]
    }
    private static func render(_ style:SolidLook.Style, tint:NSColor?)->NSImage? {
        guard !surface.isEmpty else{return nil}
        let custom = tint?.usingColorSpace(.sRGB).map {
            SIMD3(Float($0.redComponent), Float($0.greenComponent), Float($0.blueComponent))
        }
        let brightness = custom.map { simd_dot($0, SIMD3(0.21, 0.72, 0.07)) } ?? 1
        let ink: Float = brightness < 0.37 ? 1 : 0
        let pixels = surface.map { pixel -> SIMD4<UInt8> in
            guard pixel.depth.isFinite else { return .zero }
            var color = pixel.rgb
            if style == .wireframe {
                guard pixel.gridDistance < 4.25 else { return .zero }
                if let custom { color = custom }
            } else {
                if let custom { color = custom * pixel.light }
                if style == .both && pixel.gridDistance < 3 { color = color * 0.25 + 0.75 * ink }
            }
            func byte(_ value: Float) -> UInt8 { UInt8(clamping: Int((value * 255).rounded())) }
            return SIMD4(byte(color.x), byte(color.y), byte(color.z), 255)
        }
        guard let provider = CGDataProvider(data: pixels.withUnsafeBytes { Data($0) } as CFData) else { return nil }
        guard let source=CGImage(width: width, height: width, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else{return nil}
        let image=NSImage(size:NSSize(width:44,height:44))
        for size in [44,88] {
            guard let bitmap=CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:0,
                                       space:source.colorSpace!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{continue}
            bitmap.interpolationQuality = .high
            bitmap.draw(source,in:CGRect(x:0,y:0,width:size,height:size))
            if let cg=bitmap.makeImage(){
                let rep=NSBitmapImageRep(cgImage:cg)
                rep.size=image.size
                image.addRepresentation(rep)
            }
        }
        return image
    }
}

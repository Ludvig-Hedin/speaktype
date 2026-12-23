import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// A small, local cartoon description. The source photo and landmarks never leave prepare().
enum SelfieReactions {
    private struct Face: Codable {
        let skin, hair, iris: Int
        let width, spacing: Int
        let fringe, longHair, beard, bald: Bool
    }

    private enum Failure: LocalizedError {
        case photo, face, render
        var errorDescription: String? {
            switch self {
            case .photo: return "Choose a photo Hum can read."
            case .face: return "Choose a selfie with your face clearly visible."
            case .render: return "Couldn’t create this reaction. Try again."
            }
        }
    }

    #if DEBUG
    static var sample: Data {
        (try? JSONEncoder().encode(Face(skin: 0xffc595, hair: 0x84472b, iris: 0x238f91, width: 79,
                                        spacing: 33, fringe: true, longHair: false, beard: false, bald: false))) ?? Data()
    }
    #endif

    static func prepare(_ data: Data) throws -> Data {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: 640]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let bitmap = canvas(image.width, image.height), let pixels = bitmap.data else { throw Failure.photo }
        let request = VNDetectFaceLandmarksRequest()
        try VNImageRequestHandler(cgImage: image).perform([request])
        guard let observation = request.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }),
              let features = observation.landmarks,
              let left = features.leftEye, let right = features.rightEye,
              left.pointCount > 0, right.pointCount > 0 else { throw Failure.face }

        let box = VNImageRectForNormalizedRect(observation.boundingBox, image.width, image.height)
        guard box.width > 40, box.height > 40 else { throw Failure.face }
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = pixels.assumingMemoryBound(to: UInt8.self)
        func center(_ region: VNFaceLandmarkRegion2D) -> CGPoint {
            let points = region.normalizedPoints
            return CGPoint(x: points.map(\.x).reduce(0,+) / CGFloat(points.count),
                           y: points.map(\.y).reduce(0,+) / CGFloat(points.count))
        }
        // Vision uses a bottom-left origin. Bitmap memory starts at the top row.
        func sample(_ x: CGFloat, _ y: CGFloat, radius: CGFloat = 0.036) -> Int {
            let column = Int(box.minX + box.width * x)
            let row = image.height - 1 - Int(box.minY + box.height * y)
            let r = max(1, Int(box.width * radius))
            var red = 0, green = 0, blue = 0, n = 0
            for dy in -r...r where (0..<image.height).contains(row + dy) {
                for dx in -r...r where (0..<image.width).contains(column + dx) {
                    let i = (row + dy) * bitmap.bytesPerRow + (column + dx) * 4
                    red += Int(bytes[i]); green += Int(bytes[i+1]); blue += Int(bytes[i+2]); n += 1
                }
            }
            guard n > 0 else { return 0x52302c }
            return (red / n) << 16 | (green / n) << 8 | (blue / n)
        }
        func light(_ color: Int) -> Int {
            ((color >> 16) * 3 + ((color >> 8) & 255) * 6 + (color & 255)) / 10
        }
        func close(_ a: Int, _ b: Int) -> Bool {
            [0, 8, 16].allSatisfy { abs(((a >> $0) & 255) - ((b >> $0) & 255)) < 34 }
        }
        let l = center(left), r = center(right)
        let eyeY = (l.y + r.y) / 2
        let cheek = mix(sample(l.x, l.y - 0.15), sample(r.x, r.y - 0.15), 0.5)
        let skin = mix(cheek, 0xffc69d, 0.18)
        let top = min(1.05, (CGFloat(image.height) - box.minY) / box.height - 0.025)
        let hair = [0.24, 0.5, 0.76].map { sample($0, top) }.sorted { light($0) < light($1) }[1]
        let chinY = (features.outerLips.map { $0.pointCount > 0 ? center($0).y : 0.25 } ?? 0.25) * 0.5
        let chin = sample(0.5, chinY)
        let bald = close(hair, cheek)
        let long = !bald && close(hair, sample(-0.02, 0.21)) && close(hair, sample(1.02, 0.21))
        let iris = sample(l.x, l.y, radius: 0.016)
        let eyeColor = (iris & 255) > (iris >> 16) ? 0x398aa7 : (((iris >> 8) & 255) > (iris >> 16) ? 0x599274 : 0x91563b)
        let face = Face(skin: skin, hair: mix(bald ? chin : hair, 0x49242a, 0.14), iris: eyeColor,
                        width: min(85, max(72, Int(92 * box.width / box.height))),
                        spacing: min(37, max(29, Int(abs(r.x - l.x) * 79))),
                        fringe: !close(sample(0.34, eyeY + 0.19), cheek), longHair: long,
                        beard: light(chin) < light(cheek) * 2 / 3, bald: bald)
        return try JSONEncoder().encode(face)
    }

    static func render(_ face: Data, mood: String, animated: Bool) throws -> Data {
        let avatar = try JSONDecoder().decode(Face.self, from: face)
        let count = animated ? 12 : 1
        let output = NSMutableData()
        let type = animated ? UTType.gif : UTType.png
        guard let writer = CGImageDestinationCreateWithData(output, type.identifier as CFString, count, nil)
        else { throw Failure.render }
        if animated {
            CGImageDestinationSetProperties(writer, [kCGImagePropertyGIFDictionary:
                [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        }
        for index in 0..<count {
            try autoreleasepool {
                guard let context = canvas(240, 240) else { throw Failure.render }
                context.translateBy(x: 0, y: 240)
                context.scaleBy(x: 1, y: -1)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                let phase = CGFloat(index) * 2 * .pi / CGFloat(count)
                draw(avatar, mood: mood, phase: phase, in: context)
                guard let frame = context.makeImage() else { throw Failure.render }
                let timing = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.09]] as CFDictionary
                CGImageDestinationAddImage(writer, frame, animated ? timing : nil)
            }
        }
        guard CGImageDestinationFinalize(writer) else { throw Failure.render }
        return output as Data
    }

    private static func canvas(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func mix(_ a: Int, _ b: Int, _ weight: CGFloat) -> Int {
        var result = 0
        for offset in [0, 8, 16] {
            let x = CGFloat((a >> offset) & 255), y = CGFloat((b >> offset) & 255)
            result |= Int(x + (y - x) * weight) << offset
        }
        return result
    }

    private static func draw(_ face: Face, mood: String, phase: CGFloat, in c: CGContext) {
        let ink = 0x321f30, white = 0xffffff, pink = 0xff4269, gold = 0xffbd20
        let shade = mix(face.skin, 0xb7343a, 0.32)
        let bounce = cos(phase), wiggle = sin(phase)
        func color(_ v: Int) -> CGColor {
            CGColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
                    blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        func paint(_ fill: Int?, _ stroke: Int?, _ weight: CGFloat) {
            if let fill { c.setFillColor(color(fill)) }
            if let stroke { c.setStrokeColor(color(stroke)); c.setLineWidth(weight) }
            c.drawPath(using: stroke == nil ? .fill : (fill == nil ? .stroke : .fillStroke))
        }
        func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ fill: Int,
                  _ stroke: Int? = nil, _ weight: CGFloat = 5) {
            c.addEllipse(in: CGRect(x: x-w, y: y-h, width: 2*w, height: 2*h))
            paint(fill, stroke, weight)
        }
        func arc(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ stroke: Int, _ thickness: CGFloat) {
            c.move(to: CGPoint(x: x-w, y: y))
            c.addQuadCurve(to: CGPoint(x: x+w, y: y), control: CGPoint(x: x, y: y+h*2))
            paint(nil, stroke, thickness)
        }
        func heart(_ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
            c.saveGState()
            c.translateBy(x: x, y: y)
            c.scaleBy(x: size / 22, y: size / 22)
            c.move(to: CGPoint(x: 0, y: 21))
            c.addCurve(to: CGPoint(x: 0, y: -11), control1: CGPoint(x: -48, y: -8), control2: CGPoint(x: -13, y: -31))
            c.addCurve(to: CGPoint(x: 0, y: 21), control1: CGPoint(x: 13, y: -31), control2: CGPoint(x: 48, y: -8))
            paint(pink, ink, 3.5)
            oval(-11,-9,4,3,white)
            c.restoreGState()
        }
        func sparkle(_ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
            for i in 0..<8 {
                let t = CGFloat(i) * .pi / 4
                let radius = i.isMultiple(of: 2) ? size : size * 0.36
                let p = CGPoint(x: x + cos(t)*radius, y: y + sin(t)*radius)
                if i == 0 { c.move(to: p) } else { c.addLine(to: p) }
            }
            c.closePath()
            paint(gold, ink, 3)
        }

        let jump: CGFloat = mood == "laugh" ? 7*cos(2*phase) : (mood == "bored" ? -3 : 5*bounce)
        c.translateBy(x: 120, y: 124-jump)
        c.rotate(by: (mood == "facepalm" ? -0.15 : (mood == "wink" ? 0.12 : 0)) + 0.055*wiggle)
        let w = CGFloat(face.width), eyeX = CGFloat(face.spacing)
        if face.longHair {
            c.addPath(CGPath(roundedRect: CGRect(x: -w-9, y: -72, width: w*2+18, height: 164),
                             cornerWidth: 42, cornerHeight: 42, transform: nil))
            paint(face.hair, ink, 6)
        }
        for s: CGFloat in [-1,1] {
            oval(s*w, 20, 15, 19, face.skin, ink)
            oval(s*w, 21, 7, 9, shade)
        }
        oval(0, 4, w, 84, face.skin, ink, 6)
        if face.beard {
            c.move(to: CGPoint(x: -w+4, y: 24))
            c.addQuadCurve(to: CGPoint(x: w-4, y: 24), control: CGPoint(x: 0, y: 65))
            c.addCurve(to: CGPoint(x: -w+4, y: 24), control1: CGPoint(x: 51, y: 111), control2: CGPoint(x: -51, y: 111))
            paint(face.hair, nil, 0)
            oval(0,48,36,22,face.skin)
        }
        if !face.bald {
            let fringe: CGFloat = face.fringe ? 9 : -4
            c.move(to: CGPoint(x: -w, y: -3))
            c.addQuadCurve(to: CGPoint(x: -61, y: -74), control: CGPoint(x: -w-15, y: -52))
            c.addQuadCurve(to: CGPoint(x: 30, y: -94), control: CGPoint(x: -29, y: -108))
            c.addQuadCurve(to: CGPoint(x: 67, y: -103), control: CGPoint(x: 60, y: -88))
            c.addQuadCurve(to: CGPoint(x: 61, y: -79), control: CGPoint(x: 73, y: -93))
            c.addQuadCurve(to: CGPoint(x: w, y: -4), control: CGPoint(x: w+12, y: -61))
            c.addQuadCurve(to: CGPoint(x: 36, y: -58), control: CGPoint(x: w-12, y: -49))
            c.addQuadCurve(to: CGPoint(x: -36, y: -36+fringe), control: CGPoint(x: 9, y: -32+fringe))
            c.addLine(to: CGPoint(x: -17, y: -55+fringe))
            c.addQuadCurve(to: CGPoint(x: -w, y: -3), control: CGPoint(x: -66, y: -46+fringe))
            paint(face.hair, ink, 5)
            arc(-28,-73,20,-7,mix(face.hair,white,0.28),7)
        }
        for s: CGFloat in [-1,1] {
            let x = s*eyeX
            oval(x*1.42,32,14,7,mix(face.skin,pink,0.46))
            let wide = mood == "big-eyes" || mood == "shocked"
            arc(x, wide ? -25 : -16, 11, mood == "bored" ? 1 : -4, mix(face.hair,ink,0.6), 5)
            if mood == "love" {
                heart(x, 11, 21+3*bounce)
            } else if mood == "laugh" || mood == "facepalm" || (mood == "wink" && s > 0) {
                arc(x, 16, 15, -12, ink, 7)
                if mood == "laugh" { oval(x*1.64, 24+5*wiggle, 6, 9, 0x51c4ff, ink, 2) }
            } else if mood == "bored" {
                arc(x, 15+wiggle, 15, 2, ink, 6)
            } else if mood != "cool" {
                let radius: CGFloat = wide ? 26+2*bounce : 17
                oval(x,10,radius,radius+2,white,ink,4)
                let px = x-s*2+wiggle*3
                let pupil: CGFloat = mood == "shocked" ? 7 : radius*0.79
                oval(px,11,pupil,pupil+1,ink)
                oval(px,14,pupil*0.81,pupil*0.73,face.iris)
                oval(px,9,pupil*0.64,pupil*0.7,ink)
                oval(px-4,5,4.8,4.8,white)
                oval(px+4,13,2.4,2.4,white)
            }
        }
        if mood == "cool" {
            arc(0,0,72,-5,ink,7)
            for s: CGFloat in [-1,1] {
                c.addPath(CGPath(roundedRect: CGRect(x: 34*s-30, y: -5, width: 60, height: 40),
                                 cornerWidth: 15, cornerHeight: 16, transform: nil))
                paint(ink, nil, 0)
                c.move(to: CGPoint(x: 34*s-12+wiggle*5,y: 22))
                c.addLine(to: CGPoint(x: 34*s+2+wiggle*5,y: 6))
                paint(nil,white,4)
            }
        }
        arc(0,28,5,3,shade,4)
        switch mood {
        case "shocked": oval(0,54,12,15+4*bounce,ink)
        case "bored", "facepalm": arc(0,53,15,-3+wiggle,ink,5)
        case "laugh", "party", "thumbs-up":
            let depth: CGFloat = mood == "laugh" ? 22+4*cos(2*phase) : 14+2*bounce
            oval(0,51,26,depth,ink)
            oval(0,51+depth*0.55,14,depth*0.29,pink)
            arc(0,51-depth*0.54,16,2,white,5)
        default: arc(0,45,19,10+2*bounce,ink,5)
        }
        switch mood {
        case "thumbs-up", "facepalm":
            let palm = mood == "facepalm"
            c.translateBy(x: palm ? 15 : 78, y: palm ? 9-9*bounce : 54-7*bounce)
            c.rotate(by: palm ? -0.25 : 0.13*wiggle)
            oval(0,12,27,26,white,ink)
            if palm {
                for x: CGFloat in [-18,-6,6,18] {
                    let y: CGFloat = abs(x) < 10 ? -39 : -29
                    c.move(to: CGPoint(x:x,y:6))
                    c.addLine(to: CGPoint(x:x,y:y))
                    paint(nil,ink,18)
                    c.move(to: CGPoint(x:x,y:10))
                    c.addLine(to: CGPoint(x:x,y:y))
                    paint(nil,white,12)
                }
                oval(-22,8,10,16,white,ink,3)
            } else {
                c.move(to: CGPoint(x:-9,y:3))
                c.addQuadCurve(to: CGPoint(x:-2,y:-32),control: CGPoint(x:2,y:-15))
                paint(nil,ink,27)
                c.move(to: CGPoint(x:-9,y:4))
                c.addQuadCurve(to: CGPoint(x:-2,y:-32),control: CGPoint(x:2,y:-15))
                paint(nil,white,18)
                for y: CGFloat in [0,12,24] { oval(15,y,15,8,white,ink,3) }
            }
        case "love": heart(82,-65,17+4*wiggle); heart(-82,-54,16-4*wiggle)
        case "party":
            for i in 0..<12 {
                let x: CGFloat = i.isMultiple(of: 2) ? 99 : -99
                let y = (CGFloat(i)*31 + phase*180/(2 * .pi)).truncatingRemainder(dividingBy: 180)-90
                oval(x+7*cos(y*0.08),y,4,7,[pink,0x33b8ff,gold][i%3],ink,2)
            }
        case "bored":
            for i in 0..<2 {
                let x = 70 + CGFloat(i)*22, y = -49 - CGFloat(i)*30 - wiggle*5
                for (color, weight) in [(white, 10), (ink, 6)] {
                    c.move(to: CGPoint(x:x-9,y:y-9)); c.addLine(to: CGPoint(x:x+9,y:y-9))
                    c.addLine(to: CGPoint(x:x-9,y:y+9)); c.addLine(to: CGPoint(x:x+9,y:y+9))
                    paint(nil,color,CGFloat(weight))
                }
            }
        case "big-eyes", "cool", "wink":
            sparkle(-84,-55,13+wiggle*4)
            sparkle(89,-40,15-wiggle*4)
        default: break
        }
    }
}

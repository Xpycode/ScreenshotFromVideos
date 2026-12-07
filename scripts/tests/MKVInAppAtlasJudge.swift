//
//  MKVInAppAtlasJudge.swift
//  Direct-MKV task 3.1: reads Atlas window screenshots of the app (files only, no GUI).
//
//  crop-picture SHOT X Y W H OUT
//      Crops the player picture: the bounding box of the fixture's green background inside the player rect
//      (pixels of SHOT), written as PNG for the fixture's marker verifier.
//  outline SHOT X Y W H PICTURE
//      Finds the strip's accent outline inside the strip rect and judges which cell it marks by the
//      fixture's moving white bar: the outlined cell's bar must sit where PICTURE's bar does (the
//      cropped player picture), and the cells to its left and right must not. Exit 0 when it does.
//

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Bitmap {
    let width: Int
    let height: Int
    var pixels: [UInt8]  // RGBA

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }

    func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (y * width + x) * 4
        return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
    }

    func gray(_ x: Int, _ y: Int) -> Double {
        let (r, g, b) = rgb(min(max(x, 0), width - 1), min(max(y, 0), height - 1))
        return 0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)
    }
}

func load(_ path: String) -> CGImage {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        FileHandle.standardError.write(Data("cannot read \(path)\n".utf8)); exit(2)
    }
    return image
}

func ints(_ args: ArraySlice<String>) -> [Int] { args.map { Int($0)! } }

let args = Array(CommandLine.arguments.dropFirst())
guard let mode = args.first else { print("usage: crop-picture|outline ..."); exit(2) }

switch mode {
case "crop-picture" where args.count == 7:
    let image = load(args[1])
    let bitmap = Bitmap(image)
    // Every fixture picture has a green background reaching all four edges; neutral greys of the
    // pane, divider and bar around the surface are never green.
    let r = ints(args[2...5])
    var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
    func isGreen(_ x: Int, _ y: Int) -> Bool {
        let (red, green, blue) = bitmap.rgb(x, y)
        return green > red + 25 && green > blue + 25
    }
    for y in max(0, r[1])..<min(r[1] + r[3], bitmap.height) {
        for x in max(0, r[0])..<min(r[0] + r[2], bitmap.width) where isGreen(x, y) {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
    }
    guard maxX > minX, maxY > minY,
          let crop = image.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)),
          let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[6]) as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { print("crop-picture: no picture found"); exit(1) }
    CGImageDestinationAddImage(dest, crop, nil)
    guard CGImageDestinationFinalize(dest) else { print("crop-picture: write failed"); exit(1) }
    print("picture \(minX),\(minY) \(crop.width)x\(crop.height)")

case "outline" where args.count == 7:
    let shot = Bitmap(load(args[1]))
    let r = ints(args[2...5])
    let picture = Bitmap(load(args[6]))
    // Theme.accent is sRGB (0.9, 0.5, 0.2). The outline is the accent rectangle whose horizontal
    // edges are long runs; queued cells also carry small accent dots, which are ignored.
    func isAccent(_ x: Int, _ y: Int) -> Bool {
        let (red, green, blue) = shot.rgb(x, y)
        return abs(red - 230) < 30 && abs(green - 128) < 35 && abs(blue - 51) < 45
    }
    var runs: [(y: Int, start: Int, end: Int)] = []
    for y in max(0, r[1])..<min(r[1] + r[3], shot.height) {
        var best = (start: 0, end: -1), current = -1
        for x in max(0, r[0])..<min(r[0] + r[2], shot.width) {
            if isAccent(x, y) {
                if current < 0 { current = x }
                if x - current > best.end - best.start { best = (current, x) }
            } else {
                current = -1
            }
        }
        if best.end > best.start { runs.append((y, best.start, best.end)) }
    }
    let longest = runs.map { $0.end - $0.start }.max() ?? 0
    let edges = runs.filter { $0.end - $0.start >= longest * 8 / 10 }
    guard longest > 40, let top = edges.first, let bottom = edges.last, bottom.y - top.y > 20 else {
        print("outline: none fully visible"); exit(1)
    }
    let minX = edges.map(\.start).min()!, maxX = edges.map(\.end).max()!
    let minY = top.y, maxY = bottom.y
    // Fixture pictures carry a white vertical bar whose horizontal position changes from picture
    // to picture. A cell draws its thumbnail scaled to fill and centre-cropped; a 4:3 picture in a
    // 16:9 cell is cropped only vertically, so the bar keeps its horizontal fraction. The outline
    // agrees with the picture when the outlined cell's bar sits where the picture's bar does, and
    // its neighbours' bars do not.
    func barFraction(_ bitmap: Bitmap, x: Int, y: Int, w: Int, h: Int) -> Double {
        var best = 0, bestValue = -1.0
        for column in 0..<w {
            var sum = 0.0
            let rows = stride(from: y + h * 6 / 10, to: y + h * 95 / 100, by: 1)
            var n = 0
            for row in rows { sum += bitmap.gray(x + column, row); n += 1 }
            let mean = sum / Double(max(n, 1))
            if mean > bestValue { bestValue = mean; best = column }
        }
        return (Double(best) + 0.5) / Double(w)
    }
    let inset = max(3, (maxX - minX) / 60)
    let cell = (x: minX + inset, y: minY + inset, w: maxX - minX - 2 * inset, h: maxY - minY - 2 * inset)
    let target = barFraction(picture, x: 0, y: 0, w: picture.width, h: picture.height)
    let pitch = maxX - minX + 2
    func distance(dx: Int) -> Double? {
        let x0 = cell.x + dx
        guard x0 >= r[0], x0 + cell.w <= r[0] + r[2] else { return nil }
        return abs(barFraction(shot, x: x0, y: cell.y, w: cell.w, h: cell.h) - target)
    }
    let own = distance(dx: 0)!
    let left = distance(dx: -pitch)
    let right = distance(dx: pitch)
    let agrees = own < 0.06 && [left, right].compactMap { $0 }.allSatisfy { $0 > own }
    print(String(format: "outline cell %d,%d %dx%d; picture bar at %.3f; bar offset own=%.3f left=%@ right=%@ -> %@",
                 cell.x, cell.y, cell.w, cell.h, target, own,
                 left.map { String(format: "%.3f", $0) } ?? "n/a", right.map { String(format: "%.3f", $0) } ?? "n/a",
                 agrees ? "outline matches the picture" : "OUTLINE DOES NOT MATCH"))
    exit(agrees ? 0 : 1)

default:
    print("usage: crop-picture SHOT X Y W H OUT | outline SHOT X Y W H PICTURE")
    exit(2)
}

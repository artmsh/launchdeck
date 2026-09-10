// Driver for the LaunchDeck icon generator. Compiled by packaging/icon/make-icon.sh together with
// the three files of Sources/LaunchDeckIcon, so the committed .icns and the committed source can
// never describe different artwork.
//
// Usage: icongen <output.iconset directory>
//
// Every slot in IconGeometry.iconsetSlots is drawn NATIVELY at its own pixel size. Nothing is
// downsampled from a master: Apple's own icons use a different tile fraction, a different shadow
// and a different glow per size, and one master cannot satisfy all of them.
//
// The Unknown Rule applies to this enumeration as a prohibition on partial success: if any single
// slot fails to render or encode, the driver names it and exits non-zero rather than leaving a
// short iconset behind for iconutil to happily pack. A nine-slot .icns that reports success is
// exactly the present-and-confident failure this project refuses — and it is the defect in the
// artifact this generator replaces.

import CoreGraphics
import Foundation
import ImageIO

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("icongen: \(message)\n".utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    fail("usage: icongen <output.iconset directory>")
}

let outputDirectory = URL(fileURLWithPath: arguments[1], isDirectory: true)
do {
    try FileManager.default.createDirectory(
        at: outputDirectory, withIntermediateDirectories: true)
} catch {
    fail("could not create \(outputDirectory.path): \(error.localizedDescription)")
}

var written: [String] = []
for slot in IconGeometry.iconsetSlots {
    let geometry = IconGeometry(pt: slot.pt, scale: slot.scale)
    let name = geometry.iconsetFilename
    guard let image = IconArtwork.makeImage(geometry: geometry) else {
        fail("could not render slot \(name) (\(geometry.px)px)")
    }
    let url = outputDirectory.appendingPathComponent(name)
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL, "public.png" as CFString, 1, nil)
    else {
        fail("could not open \(url.path) for writing")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        fail("could not encode \(name)")
    }
    written.append(name)
    print(name)
}

guard written.count == IconGeometry.iconsetSlots.count else {
    fail("emitted \(written.count) of \(IconGeometry.iconsetSlots.count) slots")
}
print("emitted \(written.count)")

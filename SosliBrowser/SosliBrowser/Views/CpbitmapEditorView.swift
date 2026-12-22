import SwiftUI
import CoreGraphics
import CoreImage
import PhotosUI

// MARK: - cpbitmap codec
//
// Format analysis based on the open-source converter
// https://github.com/cpbitmap/cpbitmap.github.io (GPL-3.0), which in turn
// documents Simon Whitehead's 2011 reverse engineering and dr15's
// Stack Overflow implementation. Reimplemented here from the published
// format facts:
//   [ pixel data ][ optional metadata ][ footer: 6 × Int32 LE ]
//   footer: fields[1] = width, fields[2] = height
//   pixels: BGRA (32 bpp), row alignment depends on the iOS version the file
//           was written on: ≤ iOS 9 → 4 px, iOS 10/11 → 8 px, ≥ iOS 12 → 16 px
//
// Verified against a real sample (248×59, 15182 b): some cpbitmap files are
// 8-BIT GRAYSCALE masks (text/shape layers), not BGRA — 59 rows × 256 b
// stride (248 px + 8 b pad), followed by a bplist holding a double (3.0),
// 4 b padding and the footer. The layout detector therefore tries 32 bpp
// first (classic wallpapers) and falls back to 8 bpp.
//
/// Codec for Apple's `.cpbitmap` container (wallpaper / lock screen images).
///
/// Files newer than iOS 11 can hold several layers. We address the FIRST
/// pixel block and leave every other byte of the file untouched on save, so
/// extra layers, trailing metadata and the footer survive a round trip.
enum CpbitmapCodec {

    /// Row alignments to try, newest first (iOS 12+ default).
    static let alignments = [16, 8, 4]

    struct Layout {
        let width: Int
        let height: Int
        let strideBytes: Int
        let rowBytes: Int
        let pixelStart: Int   // offset of the first pixel block
        let pixelLength: Int  // strideBytes * height
        let alignment: Int    // row alignment in pixels (4, 8 or 16)
        let bitsPerPixel: Int // 32 (BGRA) or 8 (grayscale mask)
        let footer: Data      // the original trailing 24 bytes
    }

    /// Detects the layout. `alignment` forces a specific row alignment;
    /// nil auto-detects by finding the variant whose pixel block fits the
    /// file (exact fit first — that is a single-layer file). 32 bpp is tried
    /// before 8 bpp so classic BGRA wallpapers keep their layout.
    static func layout(of data: Data, alignment: Int? = nil) -> Layout? {
        guard data.count >= 24 else { return nil }
        var fields: [Int32] = []
        data.suffix(24).withUnsafeBytes { raw in
            let ints = raw.bindMemory(to: Int32.self)
            for i in 0..<6 { fields.append(ints[i]) }
        }
        let width = Int(fields[1])
        let height = Int(fields[2])
        guard width > 0, height > 0, width <= 16384, height <= 16384 else { return nil }

        let pixelBudget = data.count - 24
        guard pixelBudget > 0 else { return nil }
        let candidates = alignment.map { [$0] } ?? alignments

        func make(bpp: Int, alignment a: Int, pixelStart: Int, pixelLength: Int) -> Layout {
            let strideBytes = ((width + a - 1) / a) * a * (bpp / 8)
            return Layout(width: width, height: height, strideBytes: strideBytes,
                          rowBytes: width * (bpp / 8), pixelStart: pixelStart,
                          pixelLength: pixelLength, alignment: a,
                          bitsPerPixel: bpp, footer: data.suffix(24))
        }

        for bpp in [32, 8] {
            // 1) Single-layer: pixel block ends exactly at the footer.
            for a in candidates {
                let strideBytes = ((width + a - 1) / a) * a * (bpp / 8)
                let pixelLength = strideBytes * height
                if pixelLength == pixelBudget {
                    return make(bpp: bpp, alignment: a, pixelStart: 0, pixelLength: pixelLength)
                }
            }
            // 2) Multi-layer / trailing metadata: first block starts at offset 0.
            for a in candidates {
                let strideBytes = ((width + a - 1) / a) * a * (bpp / 8)
                let pixelLength = strideBytes * height
                if pixelLength <= pixelBudget {
                    return make(bpp: bpp, alignment: a, pixelStart: 0, pixelLength: pixelLength)
                }
            }
        }
        return nil
    }

    /// Decodes the first layer into a CGImage. Rows keep their padding —
    /// CGImage accepts a larger `bytesPerRow`, so no repacking is needed.
    static func decode(_ data: Data) -> CGImage? {
        guard let l = layout(of: data) else { return nil }
        let pixelData = data.subdata(in: l.pixelStart..<(l.pixelStart + l.pixelLength))
        guard let provider = CGDataProvider(data: pixelData as CFData) else { return nil }

        if l.bitsPerPixel == 8 {
            // Grayscale mask: 8 bpp, no alpha.
            return CGImage(width: l.width, height: l.height,
                           bitsPerComponent: 8, bitsPerPixel: 8,
                           bytesPerRow: l.strideBytes,
                           space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) ?? CGColorSpaceCreateDeviceGray(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                           provider: provider, decode: nil,
                           shouldInterpolate: false, intent: .defaultIntent)
        }
        // BGRA in memory == little-endian 32 bit with alpha as the first
        // (most significant) component.
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGImage(width: l.width, height: l.height,
                       bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: l.strideBytes,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                       provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Renders `image` into the file's native pixel format and splices it
    /// back into `original`, keeping every other byte (extra layers,
    /// trailing metadata, footer).
    static func encode(_ image: CGImage, into original: Data) -> Data? {
        guard let l = layout(of: original) else { return nil }

        var buffer = [UInt8](repeating: 0, count: l.pixelLength)
        let drawn: Bool = buffer.withUnsafeMutableBytes { raw in
            if l.bitsPerPixel == 8 {
                // Grayscale target — CGContext converts the RGBA source.
                guard let ctx = CGContext(data: raw.baseAddress,
                                          width: l.width, height: l.height,
                                          bitsPerComponent: 8, bytesPerRow: l.strideBytes,
                                          space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) ?? CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: l.width, height: l.height))
                return true
            }
            let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue
                | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let ctx = CGContext(data: raw.baseAddress,
                                      width: l.width, height: l.height,
                                      bitsPerComponent: 8, bytesPerRow: l.strideBytes,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: bitmapInfo) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: l.width, height: l.height))
            return true
        }
        guard drawn else { return nil }

        var out = Data()
        out.reserveCapacity(original.count)
        out.append(original.subdata(in: 0..<l.pixelStart))
        out.append(contentsOf: buffer)
        out.append(original.subdata(in: (l.pixelStart + l.pixelLength)..<original.count))
        return out
    }

    /// Aspect-fill crop + scale so an imported photo lands on the exact
    /// canvas the file expects.
    static func fit(_ image: CGImage, toWidth width: Int, height: Int) -> CGImage? {
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        guard iw > 0, ih > 0 else { return nil }
        let tw = CGFloat(width), th = CGFloat(height)
        let scale = max(tw / iw, th / ih)
        let dw = iw * scale, dh = ih * scale
        let dx = (tw - dw) / 2, dy = (th - dh) / 2

        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: bitmapInfo) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: dx, y: dy, width: dw, height: dh))
        return ctx.makeImage()
    }
}

// MARK: - Editor

/// Viewer + editor for `.cpbitmap` files: preview, photo import,
/// brightness/contrast/saturation, save back in place, export as PNG.
struct CpbitmapEditorView: View {
    @ObservedObject var engine: SosliEngine
    let path: String

    @State private var originalData: Data?
    @State private var baseImage: CGImage?
    @State private var previewImage: CGImage?
    @State private var layoutInfo: String = ""
    @State private var loading = true
    @State private var status: String = ""

    @State private var brightness: Double = 0
    @State private var contrast: Double = 1
    @State private var saturation: Double = 1

    @State private var pickerItem: PhotosPickerItem?
    @State private var showPicker = false
    @Environment(\.dismiss) private var dismiss

    private let ciContext = CIContext(options: nil)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if loading {
                ProgressView().tint(.white).scaleEffect(1.5)
            } else if previewImage == nil {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 28, weight: .ultraLight)).foregroundColor(.gray)
                    Text("COULD NOT DECODE CPBITMAP")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .tracking(1).foregroundColor(.white.opacity(0.7))
                    Text(status)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.gray).multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        if let preview = previewImage {
                            Image(decorative: preview, scale: 1.0)
                                .resizable()
                                .scaledToFit()
                                .border(Color.white.opacity(0.12), width: 0.5)
                        }

                        Text(layoutInfo)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(.gray)

                        VStack(spacing: 12) {
                            slider("BRIGHTNESS", value: $brightness, range: -0.5...0.5, reset: 0)
                            slider("CONTRAST",   value: $contrast,   range: 0.5...1.5,  reset: 1)
                            slider("SATURATION", value: $saturation, range: 0...2,      reset: 1)
                        }
                        .padding(.horizontal, 16)

                        HStack(spacing: 12) {
                            Button(action: { showPicker = true }) {
                                label("IMPORT PHOTO", color: .white)
                            }
                            Button(action: { resetFilters() }) {
                                label("RESET", color: .gray)
                            }
                        }

                        if !status.isEmpty {
                            Text(status)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundColor(.green)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        }
                    }
                    .padding(.vertical, 12)
                }
            }
        }
        .navigationTitle((path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if let url = engine.exportURL {
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }.foregroundColor(.white)
                } else {
                    Button(action: { exportPNG() }) {
                        Image(systemName: "square.and.arrow.up").foregroundColor(.white)
                    }
                }
                Button("SAVE") { save() }
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(.green)
            }
        }
        .photosPicker(isPresented: $showPicker, selection: $pickerItem, matching: .images)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = UIImage(data: data)?.cgImage,
                   let l = CpbitmapCodec.layout(of: originalData ?? Data()),
                   let fitted = CpbitmapCodec.fit(img, toWidth: l.width, height: l.height) {
                    baseImage = fitted
                    applyFilters()
                    status = "IMPORTED \(img.width)×\(img.height) → \(l.width)×\(l.height)"
                } else {
                    status = "IMPORT FAILED"
                }
            }
        }
        .onChange(of: brightness) { _, _ in applyFilters() }
        .onChange(of: contrast)   { _, _ in applyFilters() }
        .onChange(of: saturation) { _, _ in applyFilters() }
        .onAppear(perform: load)
    }

    private func label(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(1)
            .foregroundColor(color)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Capsule().stroke(color.opacity(0.5)))
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, reset: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(1)
                    .foregroundColor(.gray)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.7))
            }
            Slider(value: value, in: range).tint(.orange)
        }
    }

    // MARK: load / render / save

    private func load() {
        // Escape handshake off the main thread — this can block noticeably.
        engine.requestJITTokenAsync(for: path) { _ in }
        DispatchQueue.global(qos: .userInitiated).async {
            let data = try? Data(contentsOf: URL(fileURLWithPath: path))
            var image: CGImage?
            if let d = data { image = CpbitmapCodec.decode(d) }
            let info: String
            if let d = data, let l = CpbitmapCodec.layout(of: d) {
                let layers = (d.count - 24 - l.pixelLength) > 0 ? " · extra: \(d.count - 24 - l.pixelLength) b" : ""
                info = "\(l.width)×\(l.height) · \(l.bitsPerPixel) bpp · align \(l.alignment)px · stride \(l.strideBytes) b · \(d.count) b\(layers)"
            } else {
                info = "invalid footer or truncated pixel data"
            }
            DispatchQueue.main.async {
                originalData = data
                baseImage = image
                previewImage = image
                layoutInfo = info
                status = image == nil ? info : ""
                loading = false
            }
        }
    }

    private func resetFilters() {
        brightness = 0; contrast = 1; saturation = 1
        previewImage = baseImage
    }

    private func applyFilters() {
        guard let base = baseImage else { return }
        let input = CIImage(cgImage: base)
        guard let filter = CIFilter(name: "CIColorControls") else { return }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(brightness, forKey: kCIInputBrightnessKey)
        filter.setValue(contrast, forKey: kCIInputContrastKey)
        filter.setValue(saturation, forKey: kCIInputSaturationKey)
        guard let output = filter.outputImage else { return }
        previewImage = ciContext.createCGImage(output, from: output.extent) ?? base
    }

    private func save() {
        guard let data = originalData else { return }
        guard let image = previewImage ?? baseImage else { return }
        guard let encoded = CpbitmapCodec.encode(image, into: data) else {
            status = "ENCODE FAILED"
            return
        }
        do {
            try encoded.write(to: URL(fileURLWithPath: path), options: .atomic)
            originalData = encoded
            baseImage = image
            status = "SAVED \(encoded.count) b"
            engine.log.append("\n[cpbitmap] wrote \(path) (\(encoded.count) b)")
        } catch {
            status = "WRITE FAILED: \(error.localizedDescription)"
            engine.log.append("\n[cpbitmap] write failed \(path): \(error.localizedDescription)")
        }
    }

    private func exportPNG() {
        guard let image = previewImage ?? baseImage else { return }
        let ci = CIImage(cgImage: image)
        guard let png = ciContext.pngRepresentation(of: ci, format: .RGBA8,
                                                    colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()) else {
            status = "PNG EXPORT FAILED"
            return
        }
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension + ".png"
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        do {
            try png.write(to: dest)
            engine.exportURL = dest
            status = "PNG READY: \(name)"
        } catch {
            status = "PNG EXPORT FAILED: \(error.localizedDescription)"
        }
    }
}

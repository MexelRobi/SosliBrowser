import SwiftUI
import CoreGraphics
import CoreImage
import PhotosUI
import UIKit

// MARK: - PNG editor
//
// Viewer + editor for raster images inside the sandbox: preview, photo import,
// brightness / contrast / saturation, rotation, flip, save back in place and
// export as PNG. Encoding always happens through CoreImage so the result is a
// real PNG regardless of the source format (jpg, heic, bmp, …).

struct PngEditorView: View {
    @ObservedObject var engine: SosliEngine
    let path: String

    @State private var sourceImage: CGImage?    // as loaded or as imported
    @State private var workingImage: CGImage?   // source + geometry transforms
    @State private var previewImage: CGImage?   // working + color filters
    @State private var info: String = ""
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
                    Text("COULD NOT DECODE IMAGE")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .tracking(1).foregroundColor(.white.opacity(0.7))
                    Text(status.isEmpty ? info : status)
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

                        Text(info)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(.gray)

                        VStack(spacing: 12) {
                            slider("BRIGHTNESS", value: $brightness, range: -0.5...0.5)
                            slider("CONTRAST",   value: $contrast,   range: 0.5...1.5)
                            slider("SATURATION", value: $saturation, range: 0...2)
                        }
                        .padding(.horizontal, 16)

                        HStack(spacing: 10) {
                            Button(action: { rotate(clockwise: false) }) { label("↺", color: .white) }
                            Button(action: { rotate(clockwise: true) })  { label("↻", color: .white) }
                            Button(action: { flip(horizontal: true) })    { label("⇋", color: .white) }
                            Button(action: { flip(horizontal: false) })   { label("⇵", color: .white) }
                        }

                        HStack(spacing: 12) {
                            Button(action: { showPicker = true }) { label("IMPORT PHOTO", color: .white) }
                            Button(action: { resetAll() })        { label("RESET", color: .gray) }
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
                Button(action: { exportPNG() }) {
                    Image(systemName: "square.and.arrow.up").foregroundColor(.white)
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
                   let img = UIImage(data: data)?.cgImage {
                    sourceImage = img
                    workingImage = img
                    applyFilters()
                    status = "IMPORTED \(img.width)×\(img.height)"
                } else {
                    status = "IMPORT FAILED"
                }
            }
        }
        .onChange(of: brightness) { _, _ in applyFilters() }
        .onChange(of: contrast)   { _, _ in applyFilters() }
        .onChange(of: saturation) { _, _ in applyFilters() }
        .onAppear {
            engine.exportURL = nil
            load()
        }
    }

    private func label(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundColor(color)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Capsule().stroke(color.opacity(0.5)))
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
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

    // MARK: load / filters / geometry

    private func load() {
        DispatchQueue.global(qos: .userInitiated).async {
            let data = try? Data(contentsOf: URL(fileURLWithPath: path))
            let img = data.flatMap { UIImage(data: $0)?.cgImage }
            let info: String
            if let img {
                let bytes = data?.count ?? 0
                info = "\(img.width)×\(img.height) · \(byteString(Int64(bytes)))"
            } else if let data {
                info = "not a raster image · \(byteString(Int64(data.count)))"
            } else {
                info = "unreadable file"
            }
            DispatchQueue.main.async {
                sourceImage = img
                workingImage = img
                previewImage = img
                self.info = info
                status = img == nil ? info : ""
                loading = false
            }
        }
    }

    private func resetAll() {
        brightness = 0; contrast = 1; saturation = 1
        workingImage = sourceImage
        applyFilters()
        status = "RESET"
    }

    private func applyFilters() {
        guard let base = workingImage else { return }
        let input = CIImage(cgImage: base)
        guard let filter = CIFilter(name: "CIColorControls") else { return }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(brightness, forKey: kCIInputBrightnessKey)
        filter.setValue(contrast, forKey: kCIInputContrastKey)
        filter.setValue(saturation, forKey: kCIInputSaturationKey)
        guard let output = filter.outputImage else { return }
        previewImage = ciContext.createCGImage(output, from: output.extent) ?? base
    }

    private func rotate(clockwise: Bool) {
        guard let img = workingImage, let turned = Self.rotate(img, clockwise: clockwise) else { return }
        workingImage = turned
        applyFilters()
        status = "ROTATED \(turned.width)×\(turned.height)"
    }

    private func flip(horizontal: Bool) {
        guard let img = workingImage, let flipped = Self.flip(img, horizontal: horizontal) else { return }
        workingImage = flipped
        applyFilters()
        status = horizontal ? "FLIPPED HORIZONTAL" : "FLIPPED VERTICAL"
    }

    private static func context(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height,
                  bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                      | CGImageAlphaInfo.premultipliedFirst.rawValue)
    }

    private static func rotate(_ image: CGImage, clockwise: Bool) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard let ctx = context(width: image.height, height: image.width) else { return nil }
        ctx.translateBy(x: h / 2, y: w / 2)
        ctx.rotate(by: clockwise ? -.pi / 2 : .pi / 2)
        ctx.draw(image, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        return ctx.makeImage()
    }

    private static func flip(_ image: CGImage, horizontal: Bool) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard let ctx = context(width: image.width, height: image.height) else { return nil }
        if horizontal {
            ctx.translateBy(x: w, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        } else {
            ctx.translateBy(x: 0, y: h)
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    // MARK: save / export

    private func pngData(from image: CGImage) -> Data? {
        let ci = CIImage(cgImage: image)
        return ciContext.pngRepresentation(of: ci, format: .RGBA8,
                                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
    }

    private func save() {
        guard let image = previewImage ?? workingImage else { return }
        guard let png = pngData(from: image) else {
            status = "ENCODE FAILED"
            return
        }
        do {
            try png.write(to: URL(fileURLWithPath: path), options: .atomic)
            sourceImage = image
            workingImage = image
            info = "\(image.width)×\(image.height) · \(byteString(Int64(png.count)))"
            status = "SAVED \(byteString(Int64(png.count)))"
            engine.log.append("\n[png] wrote \(path) (\(png.count) b)")
        } catch {
            status = "WRITE FAILED: \(error.localizedDescription)"
            engine.log.append("\n[png] write failed \(path): \(error.localizedDescription)")
        }
    }

    private func exportPNG() {
        guard let image = previewImage ?? workingImage else { return }
        guard let png = pngData(from: image) else {
            status = "PNG ENCODE FAILED"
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

    private func byteString(_ bytes: Int64) -> String {
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        return fmt.string(fromByteCount: bytes)
    }
}

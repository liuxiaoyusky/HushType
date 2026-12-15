import AVKit
import SwiftUI

/// Live session status only. The display never receives speech samples or transcripts.
@MainActor
final class VoicePicture: NSObject, @preconcurrency AVPictureInPictureControllerDelegate,
                          AVPictureInPictureSampleBufferPlaybackDelegate {
    static var supported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    enum State: Equatable { case ready(Date), listening(Date), processing }

    let layer = AVSampleBufferDisplayLayer()
    private var controller: AVPictureInPictureController?
    private var onStop: (() -> Void)?
    private var started = false
    private var previousFrame = ""
    private var lastDraw = Date.distantPast
    var active: Bool {
        started && controller?.isPictureInPictureActive == true && layer.sampleBufferRenderer.status != .failed
    }

    func start(until limit: Date, onStop: @escaping () -> Void) async -> Bool {
        guard Self.supported, controller == nil else { return false }
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer, playbackDelegate: self
        )
        let pip = AVPictureInPictureController(contentSource: source)
        controller = pip
        pip.delegate = self
        pip.requiresLinearPlayback = true
        var requested = false
        for _ in 0..<60 {
            guard !Task.isCancelled, controller === pip else { return false }
            if active {
                self.onStop = onStop
                return true
            }
            if layer.superlayer != nil, !layer.bounds.isEmpty {
                update(.ready(limit))
                if !requested, pip.isPictureInPicturePossible {
                    requested = true
                    pip.startPictureInPicture()
                }
            }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
        }
        stop()
        return false
    }

    func stop() {
        let pip = controller
        controller = nil
        onStop = nil
        started = false
        pip?.delegate = nil
        pip?.stopPictureInPicture()
        layer.sampleBufferRenderer.flush()
        previousFrame = ""
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pip: AVPictureInPictureController) {
        guard controller === pip else { pip.stopPictureInPicture(); return }
        started = true
    }

    func pictureInPictureController(_ pip: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        if controller === pip { stop() }
    }

    func pictureInPictureControllerWillStopPictureInPicture(_ pip: AVPictureInPictureController) {
        guard controller === pip else { return }
        controller = nil
        started = false
        pip.delegate = nil
        onStop?()
    }

    nonisolated func pictureInPictureController(_ pip: AVPictureInPictureController, setPlaying playing: Bool) {
        guard !playing else { return }
        Task { @MainActor [weak self] in
            if self?.controller === pip { self?.onStop?() }
        }
    }
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ pip: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ pip: AVPictureInPictureController) -> Bool { false }
    nonisolated func pictureInPictureController(_ pip: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(_ pip: AVPictureInPictureController, skipByInterval interval: CMTime,
                                    completion: @escaping () -> Void) { completion() }

    func update(_ state: State) {
        let now = Date()
        let title: String, symbol: String, detail: String
        switch state {
        case .ready(let end):
            title = "麦克风已关"
            symbol = "mic.slash.fill"
            detail = end == .distantFuture ? "轻声 · 点键盘说话" : "轻声 · " + Self.clock(ceil(end.timeIntervalSince(now)))
        case .listening(let start):
            title = "正在听"
            symbol = "waveform"
            detail = "轻声 · " + Self.clock(now.timeIntervalSince(start))
        case .processing:
            title = "正在整理"
            symbol = "text.alignleft"
            detail = "轻声 · 麦克风已关"
        }
        let frame = title + detail
        guard frame != previousFrame || now.timeIntervalSince(lastDraw) >= 5 else { return }
        let renderer = layer.sampleBufferRenderer
        guard renderer.isReadyForMoreMediaData,
              let buffer = Self.draw(title: title, detail: detail, symbol: symbol),
              let format = try? CMVideoFormatDescription(imageBuffer: buffer) else { return }
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 1),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        guard let sample = try? CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing) else { return }
        sample.sampleAttachments[0][.displayImmediately] = true
        renderer.enqueue(sample)
        previousFrame = frame
        lastDraw = now
    }

    private static func clock(_ seconds: TimeInterval) -> String {
        let n = max(0, Int(seconds))
        return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
            : String(format: "%02d:%02d", n / 60, n % 60)
    }

    private static func draw(title: String, detail: String, symbol: String) -> CVPixelBuffer? {
        let width = 480, height = 236
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary] as CFDictionary
        var storage: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &storage) == kCVReturnSuccess,
              let buffer = storage, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let canvas = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                     bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return nil }
        canvas.translateBy(x: 0, y: CGFloat(height))
        canvas.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(canvas)
        defer { UIGraphicsPopContext() }
        UIColor(red: 0.07, green: 0.19, blue: 0.16, alpha: 1).setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: width, height: height))
        let mint = UIColor(red: 0.68, green: 0.93, blue: 0.82, alpha: 1)
        UIImage(systemName: symbol)?.withTintColor(mint, renderingMode: .alwaysOriginal)
            .draw(in: CGRect(x: 48, y: 85, width: 66, height: 66))
        title.draw(at: CGPoint(x: 146, y: 60), withAttributes: [
            .font: UIFont.systemFont(ofSize: 48, weight: .semibold), .foregroundColor: UIColor.white
        ])
        detail.draw(at: CGPoint(x: 148, y: 137), withAttributes: [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 29, weight: .medium), .foregroundColor: mint
        ])
        return buffer
    }
}

struct VoicePicturePreview: UIViewRepresentable {
    let picture: VoicePicture
    final class Surface: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            layer.sublayers?.first?.frame = bounds
        }
    }
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.layer.addSublayer(picture.layer)
        return view
    }
    func updateUIView(_ view: Surface, context: Context) {}
}

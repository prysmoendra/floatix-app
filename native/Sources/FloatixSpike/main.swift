// SPIKE (dibuang): rekam satu jendela Brave dengan ScreenCaptureKit ke panel melayang.
// Pakai: swift run FloatixSpike [judul-sebagian] [fps]
import AppKit
import ScreenCaptureKit
import CoreMedia
import QuartzCore

let args = CommandLine.arguments
let titleHint = args.count > 1 ? args[1].lowercased() : ""
let fps = args.count > 2 ? Int(args[2]) ?? 30 : 30
func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }

final class Sink: NSObject, SCStreamOutput, SCStreamDelegate {
    let layer: CALayer
    var frames = 0, latSum = 0.0, latMax = 0.0, t0 = CACurrentMediaTime()
    init(layer: CALayer) { self.layer = layer }
    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let att = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = att[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let px = CMSampleBufferGetImageBuffer(sb),
              let surf = CVPixelBufferGetIOSurface(px)?.takeUnretainedValue() else { return }
        // latensi: dari waktu tangkap (host clock) sampai frame sampai di sini
        let pts = CMSampleBufferGetPresentationTimeStamp(sb).seconds
        let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        let lat = (now - pts) * 1000
        DispatchQueue.main.async {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.layer.contents = surf
            CATransaction.commit()
        }
        frames += 1; latSum += lat; latMax = max(latMax, lat)
        let el = CACurrentMediaTime() - t0
        if el >= 3 {
            log(String(format: "fps %.1f  latensi rata2 %.1f ms  maks %.1f ms  ukuran %dx%d",
                       Double(frames) / el, latSum / Double(max(frames, 1)), latMax,
                       CVPixelBufferGetWidth(px), CVPixelBufferGetHeight(px)))
            frames = 0; latSum = 0; latMax = 0; t0 = CACurrentMediaTime()
        }
    }
    func stream(_ s: SCStream, didStopWithError e: Error) { log("stream berhenti: \(e)"); exit(1) }
}

final class App: NSObject, NSApplicationDelegate {
    var panel: NSPanel!, stream: SCStream?, sink: Sink?
    func applicationDidFinishLaunching(_ n: Notification) { Task { await start() } }

    @MainActor func start() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            let brave = content.windows.filter {
                $0.owningApplication?.bundleIdentifier == "com.brave.Browser" && $0.windowLayer == 0 && $0.frame.width > 200
            }
            for w in brave { log("jendela: '\(w.title ?? "")' \(Int(w.frame.width))x\(Int(w.frame.height)) onScreen=\(w.isOnScreen)") }
            guard let win = brave.first(where: { titleHint.isEmpty || ($0.title ?? "").lowercased().contains(titleHint) }) ?? brave.first
            else { log("tidak ada jendela Brave"); exit(1) }
            log("rekam: '\(win.title ?? "")'")

            let scale = NSScreen.main?.backingScaleFactor ?? 2
            let cfg = SCStreamConfiguration()
            cfg.width = Int(win.frame.width * scale)       // resolusi penuh retina: teks tetap tajam saat panel diperkecil
            cfg.height = Int(win.frame.height * scale)
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            cfg.queueDepth = 3
            cfg.showsCursor = false

            let aspect = win.frame.width / win.frame.height
            let vis = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            let w: CGFloat = 480, h = w / aspect
            panel = NSPanel(contentRect: NSRect(x: vis.maxX - w - 20, y: vis.minY + 20, width: w, height: h),
                            styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isMovableByWindowBackground = true
            panel.contentAspectRatio = NSSize(width: aspect, height: 1)
            let v = NSView(); v.wantsLayer = true
            v.layer!.backgroundColor = .black
            v.layer!.contentsGravity = .resizeAspect
            v.layer!.minificationFilter = .trilinear       // perkecilan halus, teks tidak bergerigi
            panel.contentView = v
            panel.orderFrontRegardless()

            let sink = Sink(layer: v.layer!)
            let st = SCStream(filter: SCContentFilter(desktopIndependentWindow: win), configuration: cfg, delegate: sink)
            try st.addStreamOutput(sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "spike.frames", qos: .userInteractive))
            try await st.startCapture()
            stream = st; self.sink = sink
            log("mulai, \(fps) fps target, \(cfg.width)x\(cfg.height)")
        } catch { log("gagal: \(error)"); exit(1) }
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

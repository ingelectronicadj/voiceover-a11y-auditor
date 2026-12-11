// vo_usb_capture.swift - Captura nativa de pantalla (.png), video (.mp4) y sesion continua VoiceOver real (`watch`)
// desde un iPhone fisico conectado por USB usando CoreMediaIO + AVFoundation + Vision, sin dependencias externas.
import Foundation
import AVFoundation
import CoreMediaIO
import CoreMedia
import CoreVideo
import AppKit
import Vision

func enableIOSScreenCaptureDevices() {
    var prop = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
    )
    var allow: UInt32 = 1
    let size = UInt32(MemoryLayout<UInt32>.size)
    CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &prop, 0, nil, size, &allow)
}

func findIOSCaptureDevices(udid: String = "") -> [AVCaptureDevice] {
    enableIOSScreenCaptureDevices()
    if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
        let sem = DispatchSemaphore(value: 0)
        AVCaptureDevice.requestAccess(for: .video) { _ in sem.signal() }
        _ = sem.wait(timeout: .now() + 15.0)
    }
    for _ in 1...6 {
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        let all = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external],
            mediaType: nil,
            position: .unspecified
        ).devices
        let uLow = udid.lowercased().replacingOccurrences(of: "-", with: "")
        if !uLow.isEmpty && uLow != "physical" && uLow != "booted" {
            let exact = all.filter {
                let idNorm = $0.uniqueID.lowercased().replacingOccurrences(of: "-", with: "")
                return idNorm.contains(uLow) || $0.localizedName.lowercased().contains(udid.lowercased())
            }
            if !exact.isEmpty { return exact }
        }
        let iphones = all.filter {
            let n = $0.localizedName.lowercased()
            let m = $0.modelID.lowercased()
            return n.contains("iphone") || n.contains("ipad") || m.contains("ios")
        }
        if !iphones.isEmpty { return iphones }
    }
    return []
}

class FrameGrabber: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var outPath: String
    var captured = false

    init(outPath: String) {
        self.outPath = outPath
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !captured, let imgBuf = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImg = CIImage(cvPixelBuffer: imgBuf)
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(ciImg, from: ciImg.extent) else { return }
        let rep = NSBitmapImageRep(cgImage: cg)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: outPath))
            captured = true
        }
    }
}

class ContinuousVoiceOverWatcher: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    let imgDir: String
    let maxSteps: Int
    let ciCtx = CIContext()
    var writer: AVAssetWriter?
    var writerInput: AVAssetWriterInput?
    var audioInput: AVAssetWriterInput?
    var startedSession = false
    var lastAnalysisTime: CFAbsoluteTime = 0
    var pendingCaption: String = ""
    var pendingHits: Int = 0
    var committedCaption: String = ""
    var lastStepTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    var steps = [[String: Any]]()
    var treeNodes = [[String: Any]]()
    var finishedByMaxSteps = false

    init(imgDir: String, videoPath: String?, maxSteps: Int) {
        self.imgDir = imgDir
        self.maxSteps = maxSteps
        super.init()
        if let vp = videoPath, !vp.isEmpty {
            try? FileManager.default.removeItem(atPath: vp)
            try? FileManager.default.createDirectory(
                at: URL(fileURLWithPath: vp).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if let w = try? AVAssetWriter(outputURL: URL(fileURLWithPath: vp), fileType: .mp4) {
                let settings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: 1170,
                    AVVideoHeightKey: 2532,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: 3_200_000,
                        AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel
                    ]
                ]
                let inp = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
                inp.expectsMediaDataInRealTime = true
                let audSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 128_000
                ]
                let aInp = AVAssetWriterInput(mediaType: .audio, outputSettings: audSettings)
                aInp.expectsMediaDataInRealTime = true
                if w.canAdd(inp) {
                    w.add(inp)
                    if w.canAdd(aInp) {
                        w.add(aInp)
                        self.audioInput = aInp
                    }
                    w.startWriting()
                    self.writer = w
                    self.writerInput = inp
                }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !finishedByMaxSteps else { return }

        if output is AVCaptureAudioDataOutput {
            if let aInp = audioInput, startedSession, CMSampleBufferDataIsReady(sampleBuffer), aInp.isReadyForMoreMediaData {
                aInp.append(sampleBuffer)
            }
            return
        }

        // 1. Grabar en tiempo real el stream de video H.264 nativo del iPhone (incluye cursor y panel reales de VoiceOver)
        if let w = writer, let inp = writerInput, CMSampleBufferDataIsReady(sampleBuffer) {
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if !startedSession {
                w.startSession(atSourceTime: pts)
                startedSession = true
            }
            if inp.isReadyForMoreMediaData {
                inp.append(sampleBuffer)
            }
        }

        // 2. Muestrear cada ~0.35s la franja inferior del Panel de Subtitulos nativo de iOS VoiceOver
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastAnalysisTime >= 0.35,
              let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastAnalysisTime = now

        let ciFull = CIImage(cvPixelBuffer: pb)
        let ext = ciFull.extent
        guard ext.width > 100 && ext.height > 200 else { return }

        // En CoreImage el origen (0,0) es bottom-left: la franja inferior 0..6.8% contiene exclusivamente el Caption Panel de iOS VoiceOver
        let capRect = CGRect(x: 0, y: 0, width: ext.width, height: ext.height * 0.068)
        guard let capCG = ciCtx.createCGImage(ciFull.cropped(to: capRect), from: capRect) else { return }

        // Verificar que realmente existe el panel oscuro de subtitulos de VoiceOver (evita leer botones normales del footer si VoiceOver aun no esta encendido)
        if !hasDarkVoiceOverCaptionPanel(cg: capCG) {
            return
        }

        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["es-ES", "en-US"]
        req.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: capCG)
        try? handler.perform([req])

        var lines = [(Double, Double, String)]()
        for obs in req.results ?? [] {
            if let top = obs.topCandidates(1).first, top.confidence >= 0.35 {
                let bb = obs.boundingBox
                let s = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                if s.count >= 2 && s != "VoiceOver" {
                    lines.append((1.0 - bb.origin.y, bb.origin.x, s))
                }
            }
        }
        lines.sort { (a, b) in
            if abs(a.0 - b.0) > 0.18 { return a.0 < b.0 }
            return a.1 < b.1
        }
        let caption = lines.map { $0.2 }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !caption.isEmpty else { return }

        // Exigir 2 lecturas consecutivas iguales (~0.35s) para estabilizar mientras termina la animacion del subtitulo
        if caption == pendingCaption {
            pendingHits += 1
        } else {
            pendingCaption = caption
            pendingHits = 1
            return
        }

        guard pendingHits >= 2 && caption != committedCaption else { return }
        committedCaption = caption
        lastStepTime = now

        guard let fullCG = ciCtx.createCGImage(ciFull, from: ext) else { return }
        let stepNum = steps.count + 1
        let pngName = String(format: "step_%03d.png", stepNum)
        let pngPath = (imgDir as NSString).appendingPathComponent(pngName)
        let rep = NSBitmapImageRep(cgImage: fullCG)
        if let pngData = rep.representation(using: .png, properties: [:]) {
            try? pngData.write(to: URL(fileURLWithPath: pngPath))
        }

        let box = detectRealVoiceOverCursorBox(cg: fullCG)
        let hdrTitle = extractTopHeaderTitle(cg: fullCG)
        let labelPart = caption.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? caption
        let uLow = caption.lowercased()
        let isClickable = uLow.contains("button") || uLow.contains("botón") || uLow.contains("link") || uLow.contains("vínculo") || uLow.contains("enlace") || uLow.contains("tab") || uLow.contains("pestaña")
        let isChecked = uLow.contains("selected") || uLow.contains("seleccionado") || (uLow.contains("checked") && !uLow.contains("unchecked"))

        var traits = [String]()
        if uLow.contains("header") || uLow.contains("encabezado") || uLow.contains("heading") { traits.append("Header") }
        if uLow.contains("button") || uLow.contains("botón") { traits.append("Button") }
        if uLow.contains("link") || uLow.contains("vínculo") || uLow.contains("enlace") { traits.append("Link") }
        if uLow.contains("image") || uLow.contains("imagen") { traits.append("Image") }
        if uLow.contains("tab") || uLow.contains("pestaña") { traits.append("Tab") }
        if isChecked { traits.append("Selected") }

        let nodeDict: [String: Any] = [
            "text": labelPart,
            "desc": caption,
            "value": "",
            "cls": traits.isEmpty ? "VoiceOverReal" : traits.joined(separator: ", "),
            "native_cls": "UIAccessibilityElement",
            "controller": "",
            "traits": traits,
            "rid": "",
            "hint": "",
            "clickable": isClickable,
            "focusable": true,
            "checked": isChecked ? "true" : "false",
            "bounds": box as Any,
            "pkg": ""
        ]
        let stepDict: [String: Any] = [
            "i": stepNum,
            "png": pngPath,
            "box": box as Any,
            "node": nodeDict,
            "label": labelPart,
            "utterance": caption,
            "raw_caption": caption,
            "page_title": hdrTitle,
            "is_skeleton": false,
            "screen_change": false,
            "in_overlay": false
        ]
        steps.append(stepDict)
        treeNodes.append(nodeDict)
        let padLbl = labelPart.padding(toLength: 42, withPad: " ", startingAt: 0)
        fputs(String(format: "      %3d. %@ | VoiceOver: %@\n", stepNum, String(padLbl.prefix(42)), String(caption.prefix(72))), stderr)

        if steps.count >= maxSteps {
            finishedByMaxSteps = true
        }
    }

    func finishVideo() {
        guard let w = writer, let inp = writerInput else { return }
        if startedSession {
            inp.markAsFinished()
            audioInput?.markAsFinished()
            let sem = DispatchSemaphore(value: 0)
            w.finishWriting { sem.signal() }
            _ = sem.wait(timeout: .now() + 5.0)
        } else {
            w.cancelWriting()
        }
    }
}

func hasDarkVoiceOverCaptionPanel(cg: CGImage) -> Bool {
    let w = cg.width, h = cg.height
    guard w > 40 && h > 20 else { return false }
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(
        data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else { return false }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    var darkCount = 0
    var sampleCount = 0
    for y in stride(from: Int(Double(h) * 0.20), to: Int(Double(h) * 0.85), by: 4) {
        for x in stride(from: Int(Double(w) * 0.08), to: Int(Double(w) * 0.92), by: 8) {
            let i = (y * w + x) * 4
            let r = Int(buf[i]), g = Int(buf[i + 1]), b = Int(buf[i + 2])
            sampleCount += 1
            if r <= 88 && g <= 88 && b <= 95 && abs(r - g) <= 14 && abs(g - b) <= 16 {
                darkCount += 1
            }
        }
    }
    return sampleCount > 0 && Double(darkCount) / Double(sampleCount) >= 0.16
}

func detectRealVoiceOverCursorBox(cg: CGImage) -> [Int]? {
    return nil
}

func extractTopHeaderTitle(cg: CGImage) -> String {
    let w = cg.width, h = cg.height
    let hdrH = Int(Double(h) * 0.16)
    guard let sub = cg.cropping(to: CGRect(x: 0, y: Int(Double(h) * 0.05), width: w, height: hdrH)) else { return "" }
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .fast
    req.recognitionLanguages = ["es-ES", "en-US"]
    let handler = VNImageRequestHandler(cgImage: sub)
    try? handler.perform([req])
    let txts = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count >= 3 }
    return txts.joined(separator: " ")
}

let args = Array(CommandLine.arguments.dropFirst())
let cmd = args.first ?? "list"

func argVal(_ flag: String, default defVal: String = "") -> String {
    if let i = args.firstIndex(of: flag), i + 1 < args.count {
        return args[i + 1]
    }
    return defVal
}

let udid = argVal("--udid")

if cmd == "list" {
    let devs = findIOSCaptureDevices(udid: udid)
    let arr = devs.map { ["name": $0.localizedName, "uniqueID": $0.uniqueID, "modelID": $0.modelID] }
    let data = try! JSONSerialization.data(withJSONObject: arr)
    print(String(data: data, encoding: .utf8)!)
    exit(0)
}

if cmd == "screenshot" {
    let out = argVal("--out", default: args.count > 1 ? args[1] : "")
    guard !out.isEmpty else {
        fputs("usage: vo_usb_capture screenshot --out <file.png> [--udid <udid>]\n", stderr)
        exit(1)
    }
    guard let dev = findIOSCaptureDevices(udid: udid).first,
          let input = try? AVCaptureDeviceInput(device: dev) else {
        fputs("no USB iOS capture device found\n", stderr)
        exit(2)
    }
    let session = AVCaptureSession()
    session.sessionPreset = .high
    guard session.canAddInput(input) else { exit(3) }
    session.addInput(input)

    let vOut = AVCaptureVideoDataOutput()
    vOut.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
    let grabber = FrameGrabber(outPath: out)
    let q = DispatchQueue(label: "vo.usb.grab")
    vOut.setSampleBufferDelegate(grabber, queue: q)
    guard session.canAddOutput(vOut) else { exit(4) }
    session.addOutput(vOut)

    session.startRunning()
    let deadline = Date().addingTimeInterval(4.0)
    while !grabber.captured && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.06))
    }
    session.stopRunning()
    if grabber.captured {
        print(out)
        exit(0)
    }
    exit(5)
}

if cmd == "watch" {
    let outDir = argVal("--out-dir", default: ".")
    let videoOut = argVal("--video-out")
    let maxSteps = Int(argVal("--steps", default: "60")) ?? 60
    let idleSec = Double(argVal("--idle-sec", default: "15")) ?? 15.0

    let imgDir = (outDir as NSString).appendingPathComponent("img")
    try? FileManager.default.createDirectory(atPath: imgDir, withIntermediateDirectories: true)

    guard let dev = findIOSCaptureDevices(udid: udid).first,
          let input = try? AVCaptureDeviceInput(device: dev) else {
        fputs("ERROR: No se encontro el feed USB de video del iPhone fisico.\n", stderr)
        exit(2)
    }

    let session = AVCaptureSession()
    session.sessionPreset = .high
    guard session.canAddInput(input) else { exit(3) }
    session.addInput(input)

    let vOut = AVCaptureVideoDataOutput()
    vOut.alwaysDiscardsLateVideoFrames = true
    vOut.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
    let watcher = ContinuousVoiceOverWatcher(imgDir: imgDir, videoPath: videoOut.isEmpty ? nil : videoOut, maxSteps: maxSteps)
    let q = DispatchQueue(label: "vo.usb.watch")
    vOut.setSampleBufferDelegate(watcher, queue: q)
    guard session.canAddOutput(vOut) else { exit(4) }
    session.addOutput(vOut)

    let aOut = AVCaptureAudioDataOutput()
    aOut.setSampleBufferDelegate(watcher, queue: q)
    if session.canAddOutput(aOut) {
        session.addOutput(aOut)
    }

    var shouldStop = false
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let sigIntSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    sigIntSrc.setEventHandler { shouldStop = true }
    sigIntSrc.resume()
    let sigTermSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    sigTermSrc.setEventHandler { shouldStop = true }
    sigTermSrc.resume()

    fputs("      [VoiceOver Real iPhone USB] Activa VoiceOver en el iPhone (triple clic lateral) con 'Panel de subtitulos' encendido y desliza por la vista.\n", stderr)
    fputs("      [VoiceOver Real iPhone USB] Grabando video real + capturando cada paso automaticamente (se cerrara tras \(Int(idleSec))s sin avances tras empezar, o Ctrl+C)...\n", stderr)

    session.startRunning()
    let globalStart = CFAbsoluteTimeGetCurrent()
    while !shouldStop && !watcher.finishedByMaxSteps {
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        let now = CFAbsoluteTimeGetCurrent()
        if !watcher.steps.isEmpty && (now - watcher.lastStepTime) >= idleSec {
            fputs("      [VoiceOver Real iPhone USB] \(Int(idleSec))s sin nuevos pasos -> finalizando captura (\(watcher.steps.count) pasos).\n", stderr)
            break
        }
        if watcher.steps.isEmpty && (now - globalStart) >= 90.0 {
            fputs("      [VoiceOver Real iPhone USB] 90s sin detectar el Panel de subtitulos de VoiceOver -> verifica que VoiceOver y 'Panel de subtitulos' esten activos.\n", stderr)
            break
        }
    }
    session.stopRunning()
    q.sync {}
    watcher.finishVideo()

    let outPayload: [String: Any] = ["steps": watcher.steps, "tree_nodes": watcher.treeNodes]
    let jData = try! JSONSerialization.data(withJSONObject: outPayload)
    print(String(data: jData, encoding: .utf8)!)
    exit(0)
}

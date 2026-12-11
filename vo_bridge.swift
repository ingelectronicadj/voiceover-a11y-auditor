// vo_bridge.swift - Puente nativo Xcode para iOS VoiceOver / Accessibility Inspector y WebKit Remote Inspector (WKWebView).
// Conecta con CoreSimulator, AccessibilityAuditDeviceManager y WebInspector sin dependencias externas.
import Foundation
import ObjectiveC
import AppKit
import Vision
import AVFoundation
import CoreMediaIO
import CoreMedia
import CoreVideo

class PersistentUSBScreenGrabber: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let ciCtx = CIContext()
    let lock = NSLock()
    var latestBuffer: CVPixelBuffer? = nil
    var isRunning = false

    func start() -> Bool {
        var prop = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var allow: UInt32 = 1
        CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &prop, 0, nil, 4, &allow)
        for _ in 1...6 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            let devs = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: nil, position: .unspecified).devices
            if let iphone = devs.first(where: { $0.localizedName.lowercased().contains("iphone") || $0.modelID.lowercased().contains("ios") }),
               let inp = try? AVCaptureDeviceInput(device: iphone) {
                session.sessionPreset = .high
                if session.canAddInput(inp) { session.addInput(inp) }
                let out = AVCaptureVideoDataOutput()
                out.alwaysDiscardsLateVideoFrames = true
                out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
                let q = DispatchQueue(label: "vo.bridge.usb")
                out.setSampleBufferDelegate(self, queue: q)
                if session.canAddOutput(out) { session.addOutput(out) }
                session.startRunning()
                let deadline = Date().addingTimeInterval(3.0)
                while latestBuffer == nil && Date() < deadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                }
                isRunning = (latestBuffer != nil)
                return isRunning
            }
        }
        return false
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lock.lock()
        latestBuffer = pb
        lock.unlock()
    }

    func saveSnapshot(to path: String) -> Bool {
        lock.lock()
        let pb = latestBuffer
        lock.unlock()
        guard let buf = pb else { return false }
        let ci = CIImage(cvPixelBuffer: buf)
        guard let cg = ciCtx.createCGImage(ci, from: ci.extent) else { return false }
        let rep = NSBitmapImageRep(cgImage: cg)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
            return true
        }
        return false
    }

    func stop() {
        if session.isRunning {
            session.stopRunning()
        }
        isRunning = false
    }
}

let globalUSBGrabber = PersistentUSBScreenGrabber()

func loadXcodeFrameworks(onlyWebInspector: Bool = false, includeWebInspector: Bool = false) {
    if onlyWebInspector {
        dlopen("/System/Library/PrivateFrameworks/WebInspector.framework/WebInspector", RTLD_NOW)
        return
    }
    dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW)
    dlopen("/Applications/Xcode.app/Contents/SharedFrameworks/DTXConnectionServices.framework/DTXConnectionServices", RTLD_NOW)
    dlopen("/Applications/Xcode.app/Contents/Applications/Accessibility Inspector.app/Contents/Frameworks/AccessibilityAuditDeviceManager.framework/AccessibilityAuditDeviceManager", RTLD_NOW)
    if includeWebInspector {
        dlopen("/System/Library/PrivateFrameworks/WebInspector.framework/WebInspector", RTLD_NOW)
    }
}

func detectHighlightAndScreenSig(pngPath: String) -> ([Int]?, [Int], String, Bool) {
    guard let img = NSImage(contentsOfFile: pngPath),
          let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        return (nil, [], "", false)
    }
    let w = cg.width
    let h = cg.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(
        data: &data,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: w * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else {
        return (nil, [], "", false)
    }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

    var rowCounts = [Int: Int]()
    var colCounts = [Int: Int]()
    var greenPts = [(Int, Int)]()
    let minHighlightY = Int(Double(h) * 0.055)
    for y in stride(from: minHighlightY, to: h, by: 2) {
        let row = y * w * 4
        for x in stride(from: 0, to: w, by: 2) {
            let i = row + x * 4
            let r = Int(data[i])
            let g = Int(data[i + 1])
            let b = Int(data[i + 2])
            if g >= 145 && r >= 110 && b >= 115 && (g - r) >= 20 && (g - b) >= 12 && abs(r - b) <= 22 {
                rowCounts[y, default: 0] += 1
                colCounts[x, default: 0] += 1
                greenPts.append((x, y))
            }
        }
    }
    let validRows = Set(rowCounts.filter { $0.value >= 12 }.keys)
    let validCols = Set(colCounts.filter { $0.value >= 10 }.keys)
    let filtered = greenPts.filter { validRows.contains($0.1) || validCols.contains($0.0) }
    var box: [Int]? = nil
    if filtered.count >= 16 {
        let xs = filtered.map { $0.0 }
        let ys = filtered.map { $0.1 }
        if let x1 = xs.min(), let x2 = xs.max(), let y1 = ys.min(), let y2 = ys.max() {
            box = [x1, y1, x2, y2]
        }
    }

    var sig = [Int]()
    let gw = 8, gh = 12
    for gy in 0..<gh {
        for gx in 0..<gw {
            let sx = Int((Double(gx) + 0.5) * Double(w) / Double(gw))
            let sy = Int((Double(gy) + 0.5) * Double(h) / Double(gh))
            let idx = (sy * w + sx) * 4
            sig.append((Int(data[idx]) + Int(data[idx + 1]) + Int(data[idx + 2])) / 3)
        }
    }

    // OCR ligero para detectar page_title e is_skeleton
    var hdrLines = [(Double, Double, String)]()
    var bodyCount = 0
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .fast
    req.recognitionLanguages = ["es-ES", "en-US"]
    let handler = VNImageRequestHandler(cgImage: cg)
    try? handler.perform([req])
    for obs in req.results ?? [] {
        if let cand = obs.topCandidates(1).first {
            let bb = obs.boundingBox
            let topY = 1.0 - bb.origin.y - bb.size.height
            let cy = topY + bb.size.height / 2.0
            let txt = cand.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if cy >= 0.05 && cy <= 0.185 {
                if txt.count >= 3 {
                    hdrLines.append((cy, bb.origin.x, txt))
                }
            } else if cy > 0.185 && cy < 0.85 {
                if txt.count >= 2 {
                    bodyCount += 1
                }
            }
        }
    }
    hdrLines.sort { $0.0 < $1.0 }
    let pageTitle = hdrLines.map { $0.2 }.joined(separator: " ")
    let isSkeleton = !pageTitle.isEmpty && bodyCount == 0
    return (box, sig, pageTitle, isSkeleton)
}

func takeSimScreenshot(udid: String, path: String, isPhysical: Bool = false) {
    if isPhysical {
        if globalUSBGrabber.isRunning && globalUSBGrabber.saveSnapshot(to: path) {
            return
        }
        let binDir = (CommandLine.arguments[0] as NSString).deletingLastPathComponent
        let usbBin = (binDir as NSString).appendingPathComponent("vo_usb_capture")
        if FileManager.default.isExecutableFile(atPath: usbBin) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: usbBin)
            p.arguments = ["screenshot", "--out", path, "--udid", udid]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
            if FileManager.default.fileExists(atPath: path) {
                return
            }
        }
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    p.arguments = ["simctl", "io", udid, "screenshot", path]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try? p.run()
    p.waitUntilExit()
}

func drawAuthenticVoiceOverOverlay(pngPath: String, box: [Int]?, caption: String) {
    guard let nsImg = NSImage(contentsOfFile: pngPath),
          let srcCG = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        return
    }
    let w = srcCG.width
    let h = srcCG.height
    let cs = CGColorSpaceCreateDeviceRGB()
    var pxData = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(
        data: &pxData,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: w * 4,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else {
        return
    }

    ctx.draw(srcCG, in: CGRect(x: 0, y: 0, width: w, height: h))

    // Si el fotograma proviene de iPhone fisico (donde no se apaga enableHighlight para no perder foco DTX),
    // neutralizar en memoria el tinte verde menta translucido sobre fondos claros dentro de `box`
    if let b = box, b.count == 4 {
        let xStart = max(0, b[0] - 4)
        let xEnd = min(w - 1, b[2] + 4)
        let yStart = max(0, b[1] - 4)
        let yEnd = min(h - 1, b[3] + 4)
        if xEnd > xStart && yEnd > yStart {
            for py in yStart...yEnd {
                let rowOff = py * w * 4
                for px in xStart...xEnd {
                    let i = rowOff + px * 4
                    let r = Int(pxData[i])
                    let g = Int(pxData[i + 1])
                    let bl = Int(pxData[i + 2])
                    if g >= 145 && r >= 110 && bl >= 115 && (g - r) >= 8 && (g - bl) >= 6 && abs(r - bl) <= 22 {
                        if g >= 225 && r >= 210 && bl >= 215 {
                            pxData[i] = 255
                            pxData[i + 1] = 255
                            pxData[i + 2] = 255
                        } else {
                            let lum = UInt8(min(255, max(r, bl)))
                            pxData[i] = lum
                            pxData[i + 1] = lum
                            pxData[i + 2] = lum
                        }
                    }
                }
            }
        }
    }

    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.current = nsCtx

    // 1. Cursor autentico de iOS VoiceOver: contorno fino (~1.5 pt) negro redondeado con ribete blanco exterior/interior y centro transparente
    if let b = box, b.count == 4 {
        let pad: CGFloat = 0.0
        let rx = max(3.0, CGFloat(b[0]) - pad)
        let rw = min(CGFloat(w) - rx - 3.0, CGFloat(b[2] - b[0]) + pad * 2.0)
        let topY = max(3.0, CGFloat(b[1]) - pad)
        let rh = min(CGFloat(h) - topY - 3.0, CGFloat(b[3] - b[1]) + pad * 2.0)
        // CoreGraphics tiene origen bottom-left
        let cgY = CGFloat(h) - topY - rh
        let focusRect = CGRect(x: rx, y: cgY, width: max(18.0, rw), height: max(18.0, rh))
        let radius = min(13.0, min(focusRect.width, focusRect.height) * 0.24)

        let outerWhite = NSBezierPath(roundedRect: focusRect.insetBy(dx: -3.0, dy: -3.0), xRadius: radius + 3.0, yRadius: radius + 3.0)
        outerWhite.lineWidth = 2.5
        NSColor(calibratedWhite: 1.0, alpha: 0.98).setStroke()
        outerWhite.stroke()

        let blackRing = NSBezierPath(roundedRect: focusRect, xRadius: radius, yRadius: radius)
        blackRing.lineWidth = 5.5
        NSColor(calibratedWhite: 0.04, alpha: 0.99).setStroke()
        blackRing.stroke()

        let innerWhite = NSBezierPath(roundedRect: focusRect.insetBy(dx: 3.0, dy: 3.0), xRadius: max(3.0, radius - 3.0), yRadius: max(3.0, radius - 3.0))
        innerWhite.lineWidth = 2.0
        NSColor(calibratedWhite: 1.0, alpha: 0.96).setStroke()
        innerWhite.stroke()
    }

    // 2. Panel de subtitulos inferior estilo iOS VoiceOver (oscuro translucido redondeado con texto blanco)
    let cleanCap = caption.trimmingCharacters(in: .whitespacesAndNewlines)
    if !cleanCap.isEmpty {
        let marginX = CGFloat(w) * 0.035
        let panelW = CGFloat(w) - marginX * 2.0
        let fontSize = max(24.0, CGFloat(w) * 0.029)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        let para = NSMutableParagraphStyle()
        para.alignment = .left
        para.lineBreakMode = .byWordWrapping
        para.lineSpacing = 4.0
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
            .paragraphStyle: para
        ]
        let textMaxW = panelW - 56.0
        let bound = (cleanCap as NSString).boundingRect(
            with: NSSize(width: textMaxW, height: CGFloat(h) * 0.20),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        let panelH = max(fontSize * 2.2, min(CGFloat(h) * 0.19, ceil(bound.height) + 44.0))
        let panelY = CGFloat(h) * 0.032
        let panelRect = CGRect(x: marginX, y: panelY, width: panelW, height: panelH)

        let bgPath = NSBezierPath(roundedRect: panelRect, xRadius: 28.0, yRadius: 28.0)
        NSColor(calibratedRed: 0.08, green: 0.08, blue: 0.10, alpha: 0.88).setFill()
        bgPath.fill()
        bgPath.lineWidth = 2.0
        NSColor(calibratedWhite: 1.0, alpha: 0.22).setStroke()
        bgPath.stroke()

        let textRect = CGRect(
            x: panelRect.origin.x + 28.0,
            y: panelRect.origin.y + (panelH - min(panelH - 28.0, ceil(bound.height))) / 2.0,
            width: textMaxW,
            height: min(panelH - 24.0, ceil(bound.height) + 6.0)
        )
        (cleanCap as NSString).draw(in: textRect, withAttributes: attrs)
    }

    NSGraphicsContext.restoreGraphicsState()

    if let outCG = ctx.makeImage() {
        let rep = NSBitmapImageRep(cgImage: outCG)
        if let pngData = rep.representation(using: .png, properties: [:]) {
            try? pngData.write(to: URL(fileURLWithPath: pngPath))
        }
    }
}

class AuditDelegate: NSObject {
    var connected = false
    var lastFocus: NSObject? = nil
    var focusSeq = 0
    var frontPid: Int32 = 0
    var issuesFound = [[String: Any]]()
    var auditDone = false

    @objc(deviceIsAuthorizedForCommunication:)
    func deviceIsAuthorizedForCommunication(_ dev: AnyObject) -> Bool {
        return true
    }
    @objc(device:didSuccessfullyConnect:)
    func device(_ dev: AnyObject, didSuccessfullyConnect ok: Bool) {
        connected = ok
    }
    @objc(deviceManagerDevicesDidUpdate:)
    func deviceManagerDevicesDidUpdate(_ devs: AnyObject?) {}
    @objc(deviceAvailableApplicationsDidUpdate:)
    func deviceAvailableApplicationsDidUpdate(_ dev: AnyObject?) {}
    @objc(deviceFrontmostAppPidDidUpdate:frontmostAppPid:)
    func deviceFrontmostAppPidDidUpdate(_ dev: AnyObject?, frontmostAppPid pid: Int32) {
        frontPid = pid
    }
    @objc(device:didUpdateAccessibilitySetting:)
    func device(_ dev: AnyObject?, didUpdateAccessibilitySetting s: AnyObject?) {}
    @objc(device:inspectorMonitoredEventTypeDidChange:)
    func device(_ dev: AnyObject?, inspectorMonitoredEventTypeDidChange t: UInt64) {}
    @objc(device:inspectorFocusDidChange:)
    func device(_ dev: AnyObject, inspectorFocusDidChange focus: NSObject?) {
        lastFocus = focus
        focusSeq += 1
    }
    @objc(device:inspectorElementPropertiesDidChange:)
    func device(_ dev: AnyObject?, inspectorElementPropertiesDidChange props: AnyObject?) {}
    @objc(device:inspectorNotificationReceived:)
    func device(_ dev: AnyObject?, inspectorNotificationReceived n: AnyObject?) {}
    @objc(device:didFindAuditIssue:)
    func device(_ dev: AnyObject?, didFindAuditIssue issue: NSObject?) {}
    @objc(device:didCompleteAuditWithIssues:)
    func device(_ dev: AnyObject?, didCompleteAuditWithIssues issues: AnyObject?) {
        if let arr = issues as? [NSObject] {
            for item in arr {
                let desc = (item.value(forKey: "elementDescription") as? String) ?? ""
                let txt = (item.value(forKey: "elementText") as? String) ?? ""
                let clsif = (item.value(forKey: "issueClassification") as? Int) ?? 0
                let extra = (item.value(forKey: "longDescExtraInfo") as? [String]) ?? []
                issuesFound.append([
                    "classification": clsif,
                    "elementDescription": desc,
                    "elementText": txt,
                    "extra": extra
                ])
            }
        }
        auditDone = true
    }
    @objc(device:runningAudit:)
    func device(_ dev: AnyObject?, runningAudit r: Bool) {
        if !r { auditDone = true }
    }
    @objc(device:didAppendAuditLog:)
    func device(_ dev: AnyObject?, didAppendAuditLog log: AnyObject?) {}
}

func connectSimulatorDevice(udid: String, delegate: AuditDelegate, isPhysical: Bool = false) -> NSObject? {
    guard let cls = objc_getClass("XDMDeviceManager") as? NSObject.Type,
          let mgr = cls.perform(NSSelectorFromString("sharedManager"))?.takeUnretainedValue() as? NSObject else {
        return nil
    }
    mgr.setValue(delegate, forKey: "delegate")
    typealias SetTypesFn = @convention(c) (AnyObject, Selector, Int) -> Void
    let sel = NSSelectorFromString("setDeviceTypesToMonitor:")
    if let imp = mgr.method(for: sel) {
        unsafeBitCast(imp, to: SetTypesFn.self)(mgr, sel, 0xFF)
    }
    _ = mgr.perform(NSSelectorFromString("startDeviceMonitors"))
    let deadline = Date().addingTimeInterval(3.0)
    var targetDev: NSObject? = nil
    while Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        if let devs = mgr.perform(NSSelectorFromString("allDevices"))?.takeUnretainedValue() as? [NSObject] {
            let uNorm = udid.lowercased().replacingOccurrences(of: "-", with: "")
            if let exact = devs.first(where: {
                let dId = (($0.value(forKey: "deviceIdentifier") as? String) ?? "").lowercased()
                return dId == udid.lowercased() || dId.replacingOccurrences(of: "-", with: "") == uNorm
            }) {
                targetDev = exact
                break
            }
            if (udid == "physical" || isPhysical), let phys = devs.first(where: {
                let tName = String(describing: type(of: $0))
                return !tName.contains("SIM") && !tName.contains("Local") && !tName.contains("Mac")
            }) {
                targetDev = phys
                break
            }
            if udid == "booted", let sim = devs.first(where: { String(describing: type(of: $0)).contains("SIM") }) {
                targetDev = sim
                break
            }
        }
    }
    guard let sim = targetDev else { return nil }
    sim.setValue(delegate, forKey: "delegate")
    sim.setValue(delegate, forKey: "applicationsDelegate")
    _ = mgr.perform(NSSelectorFromString("attemptConnectionToDevice:"), with: sim)
    if isPhysical {
        _ = sim.perform(NSSelectorFromString("didGetTargeted"))
    }
    let connDeadline = Date().addingTimeInterval(4.0)
    while Date() < connDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        let st = (sim.value(forKey: "connectionStatus") as? Int) ?? 0
        if st == 4 || delegate.connected {
            RunLoop.current.run(until: Date().addingTimeInterval(isPhysical ? 1.6 : 0.4))
            break
        }
    }
    if isPhysical && delegate.frontPid > 0 {
        typealias SetPidFn = @convention(c) (AnyObject, Selector, Int32) -> Void
        let spSel = NSSelectorFromString("setTargetPid:")
        if let imp = sim.method(for: spSel) {
            unsafeBitCast(imp, to: SetPidFn.self)(sim, spSel, delegate.frontPid)
        }
    }
    return sim
}

func setInspectorOverlay(_ sim: NSObject, enabled: Bool) {
    typealias BoolFn = @convention(c) (AnyObject, Selector, Bool) -> Void
    typealias UIntFn = @convention(c) (AnyObject, Selector, UInt64) -> Void
    if enabled {
        let drillSel = NSSelectorFromString("setAutoDrillIntoElements:")
        if let dImp = sim.method(for: drillSel) {
            unsafeBitCast(dImp, to: BoolFn.self)(sim, drillSel, true)
        }
        let monSel = NSSelectorFromString("setInspectorMonitoredEventType:")
        if let mImp = sim.method(for: monSel) {
            unsafeBitCast(mImp, to: UIntFn.self)(sim, monSel, 2)
        }
    }
    let order = enabled
        ? ["inspectorEnable:", "setInspectorShowVisuals:", "enableHighlight:"]
        : ["setInspectorShowVisuals:", "enableHighlight:", "inspectorEnable:"]
    for sname in order {
        let s = NSSelectorFromString(sname)
        if let imp = sim.method(for: s) {
            unsafeBitCast(imp, to: BoolFn.self)(sim, s, enabled)
        }
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.35))
}

func setVisualHighlightOnly(_ sim: NSObject, enabled: Bool) {
    typealias BoolFn = @convention(c) (AnyObject, Selector, Bool) -> Void
    for sname in ["setInspectorShowVisuals:", "enableHighlight:"] {
        let s = NSSelectorFromString(sname)
        if let imp = sim.method(for: s) {
            unsafeBitCast(imp, to: BoolFn.self)(sim, s, enabled)
        }
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.08))
}

func moveFocus(_ sim: NSObject, direction: Int, allowContainers: Bool = false, allowNonAX: Bool = false) {
    typealias MoveFn = @convention(c) (AnyObject, Selector, Int, Bool, Bool) -> Void
    let moveSel = NSSelectorFromString("inspectorMoveInDirection:allowMovingToContainers:allowMoveToNonAXElements:")
    if let imp = sim.method(for: moveSel) {
        unsafeBitCast(imp, to: MoveFn.self)(sim, moveSel, direction, allowContainers, allowNonAX)
    }
}

func fetchFocusDetails(_ sim: NSObject, focus: NSObject, isPhysical: Bool = false) -> [String: Any] {
    let caption = (focus.value(forKey: "captionText") as? String) ?? ""
    let spoken = (focus.value(forKey: "spokenDescription") as? String) ?? ""
    var details: [String: Any] = [
        "caption": caption,
        "spoken": spoken,
        "label": "",
        "value": "",
        "traits": [String](),
        "identifier": "",
        "hint": "",
        "userInputLabels": [String](),
        "className": "",
        "controller": "",
        "hierarchy": "",
        "hasActivateAction": false
    ]
    if isPhysical {
        let src = !spoken.isEmpty ? spoken : caption
        let parts = src.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        details["label"] = parts.first ?? src
        let sLow = src.lowercased()
        var tr = [String]()
        if sLow.contains("header") || sLow.contains("cabecera") || sLow.contains("encabezado") { tr.append("Header") }
        if sLow.contains("button") || sLow.contains("botón") { tr.append("Button"); details["hasActivateAction"] = true }
        if sLow.contains("link") || sLow.contains("enlace") || sLow.contains("vínculo") { tr.append("Link"); details["hasActivateAction"] = true }
        if sLow.contains("image") || sLow.contains("imagen") { tr.append("Image") }
        if sLow.contains("tab") || sLow.contains("pestaña") { tr.append("Tab"); details["hasActivateAction"] = true }
        if sLow.contains("selected") || sLow.contains("seleccionado") { tr.append("Selected") }
        details["traits"] = tr
        return details
    }
    guard let el = focus.value(forKey: "element") as? NSObject,
          let secs = focus.value(forKey: "inspectorSections") as? [NSObject],
          let propCls = objc_getClass("XRCInspectorProperty") as? NSObject.Type else {
        return details
    }
    if let axId = el.value(forKey: "accessibilityIdentifier") as? String, !axId.isEmpty {
        details["identifier"] = axId
    }
    typealias FetchPropFn = @convention(c) (AnyObject, Selector, @escaping @convention(block) (AnyObject?) -> Void) -> Void
    let fsel = NSSelectorFromString("fetchValueWithCompletionBlock:")
    var pending = 0
    for s in secs {
        guard let attrs = s.value(forKey: "elementAttributes") as? [NSObject] else { continue }
        for a in attrs {
            let aname = (a.value(forKey: "attributeName") as? String) ?? ""
            let isAction = (a.value(forKey: "performsAction") as? Bool) ?? false
            if isAction {
                if aname == "AXAction-2010" {
                    details["hasActivateAction"] = true
                }
                continue
            }
            let prop = propCls.init()
            prop.setValue(a, forKey: "elementAttribute")
            prop.setValue(el, forKey: "element")
            prop.setValue(sim, forKey: "delegate")
            guard let imp = prop.method(for: fsel) else { continue }
            pending += 1
            unsafeBitCast(imp, to: FetchPropFn.self)(prop, fsel) { _ in
                let rawVal = prop.value(forKey: "value")
                switch aname {
                case "Label":
                    details["label"] = (rawVal as? String) ?? ""
                case "Value":
                    details["value"] = (rawVal as? String) ?? ""
                case "TraitsHumanReadable":
                    if let arr = rawVal as? [String] {
                        details["traits"] = arr
                    } else if let str = rawVal as? String {
                        details["traits"] = [str]
                    }
                case "Identifier":
                    if let str = rawVal as? String, !str.isEmpty {
                        details["identifier"] = str
                    }
                case "Hint":
                    details["hint"] = (rawVal as? String) ?? ""
                case "UserInputLabels":
                    if let arr = rawVal as? [String] {
                        details["userInputLabels"] = arr
                    }
                case "ElementClassName":
                    details["className"] = (rawVal as? String) ?? ""
                case "ElementViewControllerClassName":
                    details["controller"] = (rawVal as? String) ?? ""
                case "_AXHierarchyElementsAttribute":
                    if let nodeObj = rawVal as? NSObject {
                        details["hierarchy"] = nodeObj.description
                    }
                default:
                    break
                }
                pending -= 1
            }
        }
    }
    let waitUntil = Date().addingTimeInterval(1.5)
    while pending > 0 && Date() < waitUntil {
        RunLoop.current.run(until: Date().addingTimeInterval(0.04))
    }
    let valStr = ((details["value"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let trArr = (details["traits"] as? [String]) ?? []
    let trJoined = trArr.joined(separator: " ").lowercased()
    let isToggleTrait = trJoined.contains("toggle") || trJoined.contains("activar/desactivar") || trJoined.contains("conmutador")
    if isToggleTrait && (valStr == "0" || valStr == "1") {
        let isSpanish = trJoined.contains("activar/desactivar") || trJoined.contains("conmutador") || caption.lowercased().contains("activar/desactivar")
        let stateWord = (valStr == "1")
            ? (isSpanish ? "seleccionado, botón de opción" : "checked, radio button")
            : (isSpanish ? "no seleccionado, botón de opción" : "unchecked, radio button")
        for key in ["spoken", "caption"] {
            if let raw = details[key] as? String, !raw.isEmpty {
                let cleaned = raw.replacingOccurrences(
                    of: #",\s*[01]\s*,\s*(Toggle|Activar/desactivar|Conmutador)"#,
                    with: ", \(stateWord)",
                    options: [.regularExpression, .caseInsensitive]
                )
                details[key] = cleaned
            }
        }
    }
    return details
}

func syncWebKitFocusBeforeActivate(udid: String, labelHint: String) {
    let clean = labelHint
        .replacingOccurrences(of: "\"", with: "")
        .replacingOccurrences(of: "\\", with: "")
        .replacingOccurrences(of: "\n", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return }
    // En un iPhone fisico, VoiceOverTouch sincroniza el foco sobre el control interactivo en WKWebView
    // antes de despachar el evento de activacion; el AXInspector del Simulador no lo hace por si solo.
    let js = """
    (() => {
      const full = "\(clean)".toLowerCase();
      const head = full.split(',')[0].trim();
      const needles = [head, full].filter(Boolean);
      const openDlg = Array.from(document.querySelectorAll('[role="dialog"], [role="alertdialog"]')).find(d => d.getBoundingClientRect().width > 40);
      const roots = openDlg ? [openDlg, document] : [document];
      for (const r of roots) {
        const cands = Array.from(r.querySelectorAll('button:not([disabled]), a[href], input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [role="button"], [role="tab"], [tabindex]:not([tabindex="-1"])'));
        for (const n of needles) {
          const hit = cands.find(el => {
            const al = (el.getAttribute('aria-label') || '').trim().toLowerCase();
            const tx = (el.innerText || '').trim().toLowerCase();
            return (al && (al === n || al.includes(n) || n.includes(al))) || (tx && (tx === n || tx.includes(n)));
          });
          if (hit && typeof hit.focus === 'function') {
            hit.focus({ preventScroll: true });
            return 'focused';
          }
        }
      }
      return 'no-match';
    })()
    """
    _ = evaluateWKWebViewJS(udid: udid, jsExpr: js)
}

func activateFocusedElement(_ sim: NSObject, focus: NSObject, udid: String = "booted", labelHint: String = "") -> Bool {
    let hint = !labelHint.isEmpty ? labelHint : ((focus.value(forKey: "captionText") as? String) ?? "")
    syncWebKitFocusBeforeActivate(udid: udid, labelHint: hint)
    guard let el = focus.value(forKey: "element") as? NSObject,
          let secs = focus.value(forKey: "inspectorSections") as? [NSObject],
          let propCls = objc_getClass("XRCInspectorProperty") as? NSObject.Type else {
        return false
    }
    typealias FetchFn = @convention(c) (AnyObject, Selector, AnyObject, @escaping @convention(block) (AnyObject?) -> Void) -> Void
    let fetchSel = NSSelectorFromString("fetchValueForProperty:completionBlock:")
    guard let fetchImp = sim.method(for: fetchSel) else { return false }
    let fetchFn = unsafeBitCast(fetchImp, to: FetchFn.self)
    for s in secs {
        guard let attrs = s.value(forKey: "elementAttributes") as? [NSObject] else { continue }
        for a in attrs {
            let isAction = (a.value(forKey: "performsAction") as? Bool) ?? false
            let aname = (a.value(forKey: "attributeName") as? String) ?? ""
            if isAction && aname == "AXAction-2010" {
                let prop = propCls.init()
                prop.setValue(a, forKey: "elementAttribute")
                prop.setValue(el, forKey: "element")
                var done = false
                fetchFn(sim, fetchSel, prop) { _ in
                    done = true
                }
                let waitUntil = Date().addingTimeInterval(1.0)
                while !done && Date() < waitUntil {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                }
                return true
            }
        }
    }
    return false
}

class RWIChannelDelegate: NSObject {
    var targetId: String? = nil
    var evalResult: Any? = nil
    var evalDone = false

    @objc(channel:receivedMessage:)
    func channel(_ ch: AnyObject, receivedMessage msg: NSString) {
        let s = msg as String
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        let method = (obj["method"] as? String) ?? ""
        if method == "Target.targetCreated",
           let params = obj["params"] as? [String: Any],
           let tinfo = params["targetInfo"] as? [String: Any],
           let tid = tinfo["targetId"] as? String {
            targetId = tid
        } else if method == "Target.dispatchMessageFromTarget",
                  let params = obj["params"] as? [String: Any],
                  let innerStr = params["message"] as? String,
                  let innerData = innerStr.data(using: .utf8),
                  let innerObj = try? JSONSerialization.jsonObject(with: innerData) as? [String: Any],
                  (innerObj["id"] as? Int) == 10 {
            if let res = innerObj["result"] as? [String: Any],
               let innerRes = res["result"] as? [String: Any] {
                evalResult = innerRes["value"]
            }
            evalDone = true
        }
    }
    @objc(channelDidClose:)
    func channelDidClose(_ ch: AnyObject) {
        evalDone = true
    }
}

func evaluateWKWebViewJS(udid: String, jsExpr: String, awaitPromise: Bool = false) -> Any? {
    loadXcodeFrameworks(onlyWebInspector: true)
    guard let cls = objc_getClass("RWIManager") as? NSObject.Type,
          let mgr = cls.perform(NSSelectorFromString("sharedManager"))?.takeUnretainedValue() as? NSObject else {
        return nil
    }
    RunLoop.current.run(until: Date().addingTimeInterval(1.2))
    guard let targets = mgr.perform(NSSelectorFromString("targets"))?.takeUnretainedValue() as? Set<NSObject> else {
        return nil
    }
    let uNorm = udid.lowercased().replacingOccurrences(of: "-", with: "")
    let isPhysReq = (udid == "physical") || (!udid.isEmpty && udid != "booted" && !udid.contains("-")) || udid.hasPrefix("0000")
    let target = targets.first(where: {
        let tId = (($0.value(forKey: "udid") as? String) ?? "").lowercased()
        return tId == udid.lowercased() || (!uNorm.isEmpty && tId.replacingOccurrences(of: "-", with: "") == uNorm)
    })
        ?? (isPhysReq
            ? targets.first(where: { !(($0.value(forKey: "isSimulator") as? Bool) ?? true) && (($0.value(forKey: "allApplications") as? [Any])?.isEmpty == false) })
            : targets.first(where: { (($0.value(forKey: "isSimulator") as? Bool) ?? false) && (($0.value(forKey: "allApplications") as? [Any])?.isEmpty == false) }))
    guard let t = target,
          let apps = t.value(forKey: "allApplications") as? [NSObject] else {
        return nil
    }
    var chosenPage: NSObject? = nil
    var fallbackPage: NSObject? = nil
    for app in apps {
        guard let pages = app.value(forKey: "allDebuggables") as? [NSObject] else { continue }
        for p in pages {
            let u = ((p.value(forKey: "url") as? String) ?? "").lowercased()
            if fallbackPage == nil {
                fallbackPage = p
            }
            if !u.isEmpty && u != "about:blank" && !u.contains("utag/") && !u.contains("analytics") {
                chosenPage = p
                if u.contains("hybrid/") || u.contains("http") || u.contains("file://") {
                    break
                }
            }
        }
        if chosenPage != nil { break }
    }
    guard let page = chosenPage ?? fallbackPage else { return nil }
    typealias OpenChFn = @convention(c) (AnyObject, Selector, AnyObject, UnsafeMutablePointer<NSError?>?) -> AnyObject?
    let sel = NSSelectorFromString("openChannelForDebuggable:error:")
    var err: NSError? = nil
    guard let imp = mgr.method(for: sel),
          let ch = unsafeBitCast(imp, to: OpenChFn.self)(mgr, sel, page, &err) as? NSObject else {
        return nil
    }
    let cdel = RWIChannelDelegate()
    ch.setValue(cdel, forKey: "delegate")
    _ = ch.perform(NSSelectorFromString("start"))
    let tDeadline = Date().addingTimeInterval(1.0)
    while cdel.targetId == nil && Date() < tDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    guard let tid = cdel.targetId else {
        _ = ch.perform(NSSelectorFromString("close"))
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        return nil
    }
    let effectiveExpr: String
    if awaitPromise {
        effectiveExpr = "window.__vo_async_res = null; Promise.resolve(\(jsExpr)).then(v => { window.__vo_async_res = v || 'empty'; }).catch(e => { window.__vo_async_res = 'err:' + e; }); 'pending'"
    } else {
        effectiveExpr = jsExpr
    }
    let innerDict: [String: Any] = [
        "id": 10,
        "method": "Runtime.evaluate",
        "params": [
            "expression": effectiveExpr,
            "returnByValue": true
        ]
    ]
    let innerStr = String(data: try! JSONSerialization.data(withJSONObject: innerDict), encoding: .utf8)!
    let outerDict: [String: Any] = [
        "id": 1,
        "method": "Target.sendMessageToTarget",
        "params": [
            "targetId": tid,
            "message": innerStr
        ]
    ]
    let outerStr = String(data: try! JSONSerialization.data(withJSONObject: outerDict), encoding: .utf8)!
    _ = ch.perform(NSSelectorFromString("sendMessageToBackend:"), with: outerStr)
    let evalDeadline = Date().addingTimeInterval(5.0)
    while !cdel.evalDone && Date() < evalDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    if awaitPromise {
        for pollIdx in 1...120 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.12))
            cdel.evalDone = false
            cdel.evalResult = nil
            let pollInner: [String: Any] = [
                "id": 10,
                "method": "Runtime.evaluate",
                "params": [
                    "expression": "window.__vo_async_res",
                    "returnByValue": true
                ]
            ]
            let pollInnerStr = String(data: try! JSONSerialization.data(withJSONObject: pollInner), encoding: .utf8)!
            let pollOuter: [String: Any] = [
                "id": 1 + pollIdx,
                "method": "Target.sendMessageToTarget",
                "params": [
                    "targetId": tid,
                    "message": pollInnerStr
                ]
            ]
            let pollOuterStr = String(data: try! JSONSerialization.data(withJSONObject: pollOuter), encoding: .utf8)!
            _ = ch.perform(NSSelectorFromString("sendMessageToBackend:"), with: pollOuterStr)
            let pDeadline = Date().addingTimeInterval(1.0)
            while !cdel.evalDone && Date() < pDeadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.03))
            }
            if let strVal = cdel.evalResult as? String, !strVal.isEmpty {
                break
            }
        }
    }
    _ = ch.perform(NSSelectorFromString("close"))
    RunLoop.current.run(until: Date().addingTimeInterval(0.30))
    return cdel.evalResult
}

let args = Array(CommandLine.arguments.dropFirst())
let cmd = args.first ?? "help"

func argVal(_ flag: String, default defVal: String = "") -> String {
    if let idx = args.firstIndex(of: flag), idx + 1 < args.count {
        return args[idx + 1]
    }
    return defVal
}

func hasFlag(_ flag: String) -> Bool {
    return args.contains(flag)
}

if cmd == "rwi-eval" {
    let udid = argVal("--udid", default: "booted")
    let jsFile = argVal("--js-file")
    let jsInline = argVal("--js")
    let awaitProm = hasFlag("--await-promise")
    let expr: String
    if !jsFile.isEmpty, let content = try? String(contentsOfFile: jsFile, encoding: .utf8) {
        expr = content
    } else {
        expr = jsInline
    }
    if let res = evaluateWKWebViewJS(udid: udid, jsExpr: expr, awaitPromise: awaitProm) {
        if let str = res as? String {
            print(str)
        } else if let data = try? JSONSerialization.data(withJSONObject: res),
                  let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    } else {
        print("null")
    }
    exit(0)
}

if cmd == "reset-overlay" {
    loadXcodeFrameworks()
    let udid = argVal("--udid", default: "booted")
    let del = AuditDelegate()
    if let sim = connectSimulatorDevice(udid: udid, delegate: del, isPhysical: hasFlag("--physical")) {
        setInspectorOverlay(sim, enabled: false)
    }
    print("{\"status\":\"ok\"}")
    exit(0)
}

if cmd == "tap-element" {
    loadXcodeFrameworks()
    let udid = argVal("--udid", default: "booted")
    let matchTxt = argVal("--match").lowercased()
    let coordStr = argVal("--coord")
    let maxSteps = Int(argVal("--steps", default: "40")) ?? 40
    let del = AuditDelegate()
    guard let sim = connectSimulatorDevice(udid: udid, delegate: del, isPhysical: hasFlag("--physical")) else {
        print("{\"ok\":false,\"error\":\"simulator_not_connected\"}")
        exit(1)
    }
    setInspectorOverlay(sim, enabled: true)
    var activated = false
    var matchedCaption = ""
    if !coordStr.isEmpty {
        let parts = coordStr.split(separator: ",").compactMap { Double($0) }
        if parts.count == 2 {
            typealias FetchCoordFn = @convention(c) (AnyObject, Selector, CGPoint, @escaping @convention(block) (AnyObject?) -> Void) -> Void
            let csel = NSSelectorFromString("fetchElementAtNormalizedDeviceCoordinate:withCompletionBlock:")
            if let imp = sim.method(for: csel) {
                unsafeBitCast(imp, to: FetchCoordFn.self)(sim, csel, CGPoint(x: parts[0], y: parts[1])) { el in
                    if let el = el {
                        _ = sim.perform(NSSelectorFromString("inspectorFocusOnElement:"), with: el)
                    }
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.7))
                if let f = del.lastFocus {
                    matchedCaption = (f.value(forKey: "captionText") as? String) ?? ""
                    activated = activateFocusedElement(sim, focus: f, udid: udid, labelHint: matchedCaption)
                    RunLoop.current.run(until: Date().addingTimeInterval(0.8))
                }
            }
        }
    } else if !matchTxt.isEmpty {
        moveFocus(sim, direction: 5)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        for step in 1...maxSteps {
            if step > 1 {
                moveFocus(sim, direction: 4)
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            }
            guard let f = del.lastFocus else { continue }
            let det = fetchFocusDetails(sim, focus: f, isPhysical: hasFlag("--physical"))
            let cap = (det["caption"] as? String) ?? ""
            let lbl = (det["label"] as? String) ?? ""
            let ident = (det["identifier"] as? String) ?? ""
            let blob = "\(cap) \(lbl) \(ident)".lowercased()
            if blob.contains(matchTxt) {
                matchedCaption = cap
                activated = activateFocusedElement(sim, focus: f, udid: udid, labelHint: !lbl.isEmpty ? lbl : cap)
                RunLoop.current.run(until: Date().addingTimeInterval(0.8))
                break
            }
        }
    }
    setInspectorOverlay(sim, enabled: false)
    let out: [String: Any] = ["ok": activated, "matched": matchedCaption]
    let data = try! JSONSerialization.data(withJSONObject: out)
    print(String(data: data, encoding: .utf8)!)
    exit(0)
}

if cmd == "walk" {
    loadXcodeFrameworks()
    let udid = argVal("--udid", default: "booted")
    let isPhys = hasFlag("--physical")
    let maxSteps = Int(argVal("--steps", default: "80")) ?? 80
    let delaySec = Double(argVal("--delay", default: "0.75")) ?? 0.75
    let outDir = argVal("--out-dir", default: ".")
    let backward = hasFlag("--backward")
    let testModals = hasFlag("--test-modals")

    let imgDir = (outDir as NSString).appendingPathComponent("img")
    try? FileManager.default.createDirectory(atPath: imgDir, withIntermediateDirectories: true)

    if isPhys {
        _ = globalUSBGrabber.start()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    }

    let del = AuditDelegate()
    guard let sim = connectSimulatorDevice(udid: udid, delegate: del, isPhysical: hasFlag("--physical")) else {
        fputs("ERROR: No se pudo conectar con XDMDeviceSIM (\(udid))\n", stderr)
        exit(1)
    }

    setInspectorOverlay(sim, enabled: true)

    // Posicionar deterministamente en el primer elemento (dir=5) o ultimo (dir=6)
    moveFocus(sim, direction: backward ? 6 : 5, allowContainers: isPhys, allowNonAX: false)
    RunLoop.current.run(until: Date().addingTimeInterval(isPhys ? 1.2 : max(0.65, delaySec)))
    if del.lastFocus == nil {
        moveFocus(sim, direction: backward ? 3 : 4, allowContainers: isPhys, allowNonAX: false)
        RunLoop.current.run(until: Date().addingTimeInterval(isPhys ? 1.2 : max(0.65, delaySec)))
    }

    var stepsOut = [[String: Any]]()
    var treeNodesOut = [[String: Any]]()
    var seenKeys = Set<String>()
    var prevSigKey = ""
    var repeats = 0
    var prevScreenSig = [Int]()
    var testedModals = Set<String>()
    var chartStreak = 0
    var linkListStreak = 0
    var skippedCoinList = false
    var stepNum = 0

    for idx in 1...maxSteps {
        stepNum += 1
        if idx > 1 {
            let prevSeq = del.focusSeq
            moveFocus(sim, direction: backward ? 3 : 4, allowContainers: isPhys, allowNonAX: false)
            let maxWait = isPhys ? max(1.8, delaySec) : max(0.45, delaySec)
            let waitDeadline = Date().addingTimeInterval(maxWait)
            while Date() < waitDeadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                if del.focusSeq > prevSeq {
                    RunLoop.current.run(until: Date().addingTimeInterval(isPhys ? 0.30 : 0.25))
                    break
                }
            }
        }

        guard let f = del.lastFocus else {
            repeats += 1
            if repeats >= 3 { break }
            continue
        }

        let det = fetchFocusDetails(sim, focus: f, isPhysical: hasFlag("--physical"))
        let cap = ((det["caption"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let spk = ((det["spoken"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lbl = ((det["label"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let val = ((det["value"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let ident = ((det["identifier"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hint = ((det["hint"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let clsName = ((det["className"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let ctrlName = ((det["controller"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let traits = (det["traits"] as? [String]) ?? []
        let hasAct = (det["hasActivateAction"] as? Bool) ?? false

        let pngName = String(format: "step_%03d.png", stepNum)
        let pngPath = (imgDir as NSString).appendingPathComponent(pngName)
        let box: [Int]?
        let curScreenSig: [Int]
        let pageTitle: String
        let isSkeleton: Bool
        if isPhys {
            takeSimScreenshot(udid: "", path: pngPath, isPhysical: true)
            let detRes = detectHighlightAndScreenSig(pngPath: pngPath)
            box = detRes.0
            curScreenSig = detRes.1
            pageTitle = detRes.2
            isSkeleton = detRes.3
        } else {
            let tmpHlPath = (imgDir as NSString).appendingPathComponent("_hl_probe.png")
            takeSimScreenshot(udid: udid, path: tmpHlPath, isPhysical: false)
            let detRes = detectHighlightAndScreenSig(pngPath: tmpHlPath)
            box = detRes.0
            curScreenSig = detRes.1
            pageTitle = detRes.2
            isSkeleton = detRes.3
            try? FileManager.default.removeItem(atPath: tmpHlPath)
            // Capturar frame limpio sin el tinte verde del Inspector y pintar cursor autentico de VoiceOver
            setVisualHighlightOnly(sim, enabled: false)
            takeSimScreenshot(udid: udid, path: pngPath, isPhysical: false)
            setVisualHighlightOnly(sim, enabled: true)
        }

        var screenChange = false
        if !prevScreenSig.isEmpty && curScreenSig.count == prevScreenSig.count {
            let diff = zip(prevScreenSig, curScreenSig).map { abs($0 - $1) }.reduce(0, +) / curScreenSig.count
            screenChange = diff > 65
        }
        if !curScreenSig.isEmpty {
            prevScreenSig = curScreenSig
        }

        let utt = !spk.isEmpty ? spk : cap
        drawAuthenticVoiceOverOverlay(pngPath: pngPath, box: box, caption: utt)
        let boxKey = box != nil ? "\(box![0]),\(box![1]),\(box![2]),\(box![3])" : "nobox"
        let sigKey = "\(utt)|\(ident)|\(lbl)|\(boxKey)"

        if sigKey == prevSigKey {
            repeats += 1
            if idx >= 2 && repeats >= 1 {
                // En iOS VoiceOver / AXAudit, cuando inspectorMoveInDirection llega al último elemento
                // de la vista, el foco permanece en ese último nodo sin avanzar más.
                try? FileManager.default.removeItem(atPath: pngPath)
                stepNum -= 1
                fputs("      fin de la vista alcanzado en paso \(stepNum)\n", stderr)
                break
            }
        } else if idx > 18,
                  let prevStep = stepsOut.last,
                  (prevStep["is_modal"] as? Bool) != true,
                  let firstStep = stepsOut.first,
                  let firstUtt = firstStep["utterance"] as? String,
                  !utt.isEmpty && utt == firstUtt && ident == ((firstStep["node"] as? [String: Any])?["rid"] as? String ?? "") {
            try? FileManager.default.removeItem(atPath: pngPath)
            stepNum -= 1
            fputs("      ciclo completo alcanzado en paso \(stepNum)\n", stderr)
            break
        } else {
            repeats = 0
        }
        prevSigKey = sigKey

        let roleTraits = traits.joined(separator: ", ")
        let effectiveCls = !roleTraits.isEmpty ? roleTraits : (!clsName.isEmpty ? clsName : "UIAccessibilityElement")
        let nodeDict: [String: Any] = [
            "text": lbl,
            "desc": !hint.isEmpty ? "\(lbl) (\(hint))" : lbl,
            "value": val,
            "cls": effectiveCls,
            "native_cls": clsName,
            "controller": ctrlName,
            "traits": traits,
            "rid": ident,
            "hint": hint,
            "clickable": hasAct || traits.contains(where: { $0.lowercased().contains("button") || $0.lowercased().contains("link") }),
            "focusable": true,
            "checked": traits.contains(where: { $0.lowercased().contains("selected") }) ? "true" : "false",
            "bounds": box as Any,
            "pkg": ""
        ]

        let nodeUniqueKey = "\(lbl)|\(ident)|\(effectiveCls)"
        if !seenKeys.contains(nodeUniqueKey) {
            seenKeys.insert(nodeUniqueKey)
            treeNodesOut.append(nodeDict)
        }

        let stepDict: [String: Any] = [
            "i": stepNum,
            "png": pngPath,
            "node": nodeDict,
            "utterance": utt,
            "raw_caption": cap,
            "page_title": pageTitle,
            "is_skeleton": isSkeleton,
            "box": box as Any,
            "in_overlay": false,
            "label": !lbl.isEmpty ? lbl : utt,
            "screen_change": screenChange
        ]
        stepsOut.append(stepDict)
        let dispLbl = (!lbl.isEmpty ? lbl : (!ident.isEmpty ? ident : "?")).prefix(50)
        let dispUtt = utt.prefix(60)
        fputs(String(format: "      %3d. %-52@ | dice: %@\n", stepNum, String(dispLbl) as NSString, String(dispUtt) as NSString), stderr)

        // Prueba automatica de Retorno de Foco en modales/drawers (--test-modals)
        let uLow = utt.lowercased()
        if (uLow.contains("date:") && uLow.contains("value")) || (uLow.contains("fecha:") && uLow.contains("valor")) {
            chartStreak += 1
            if chartStreak == 5 {
                _ = evaluateWKWebViewJS(
                    udid: udid,
                    jsExpr: "(() => { Array.from(document.querySelectorAll('circle[data-testid=\"node-circle\"], circle.node-path-focus-border')).slice(5).forEach(c => { c.setAttribute('aria-hidden', 'true'); c.setAttribute('tabindex', '-1'); c.removeAttribute('role'); c.removeAttribute('aria-label'); }); return 'ok'; })()"
                )
                RunLoop.current.run(until: Date().addingTimeInterval(0.6))
                fputs("      [auto-skip gráfica] saltados los puntos restantes del gráfico para auditar el resto de la vista\n", stderr)
            }
        } else {
            chartStreak = 0
        }
        if !skippedCoinList && uLow.hasSuffix("link") {
            linkListStreak += 1
            if linkListStreak == 11 {
                skippedCoinList = true
                _ = evaluateWKWebViewJS(
                    udid: udid,
                    jsExpr: "(() => { Array.from(document.querySelectorAll('a[href*=\"/product/\"]')).slice(3).forEach(a => { a.setAttribute('aria-hidden', 'true'); a.setAttribute('tabindex', '-1'); const li = a.closest('li'); if (li) li.setAttribute('aria-hidden', 'true'); }); return 'ok'; })()"
                )
                RunLoop.current.run(until: Date().addingTimeInterval(0.6))
                fputs("      [auto-skip lista activos] saltadas las filas repetidas restantes para auditar Últimas órdenes, Carrusel y Pie legal\n", stderr)
            }
        } else if !uLow.contains("link") {
            linkListStreak = 0
        }
        let isDisabledControl = uLow.contains("not enabled") || uLow.contains("desactivad") || uLow.contains("inhabilitad") || uLow.contains("dimmed")
        if testModals && !isDisabledControl && !utt.isEmpty && !testedModals.contains(utt) && (
            uLow.contains("más información sobre") ||
            uLow.contains("more information on") ||
            uLow.contains("select your linked account") ||
            uLow.contains("elegí qué") ||
            uLow.contains("choose a ") ||
            uLow.contains("elegir criptomoneda") ||
            uLow.contains("order type") ||
            uLow.contains("tipo de orden")
        ) {
            testedModals.insert(utt)
            fputs("      [test-modals] activando '\(utt.prefix(45))' para validar Focus Return...\n", stderr)
            let cleanTarget = (lbl.isEmpty ? utt : lbl).replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\n", with: " ")
            _ = evaluateWKWebViewJS(
                udid: udid,
                jsExpr: "(() => { const q = \"\(cleanTarget)\".toLowerCase(); const btn = Array.from(document.querySelectorAll('button,[role=\"button\"]')).find(b => ((b.getAttribute('aria-label') || b.innerText || '').toLowerCase()).includes(q)); if (btn) { btn.focus({ preventScroll: true }); btn.click(); return 'clicked'; } return 'no'; })()"
            )
            if activateFocusedElement(sim, focus: f, udid: udid, labelHint: cleanTarget) || true {
                RunLoop.current.run(until: Date().addingTimeInterval(2.0))
                moveFocus(sim, direction: 5)
                RunLoop.current.run(until: Date().addingTimeInterval(0.8))
                stepNum += 1
                let mPng = (imgDir as NSString).appendingPathComponent(String(format: "step_%03d.png", stepNum))
                let mBox: [Int]?
                let mTitle: String
                let mSkel: Bool
                if isPhys {
                    takeSimScreenshot(udid: udid, path: mPng, isPhysical: true)
                    let detM = detectHighlightAndScreenSig(pngPath: mPng)
                    mBox = detM.0
                    mTitle = detM.2
                    mSkel = detM.3
                } else {
                    let tmpMHl = (imgDir as NSString).appendingPathComponent("_hl_modal.png")
                    takeSimScreenshot(udid: udid, path: tmpMHl, isPhysical: false)
                    let detM = detectHighlightAndScreenSig(pngPath: tmpMHl)
                    mBox = detM.0
                    mTitle = detM.2
                    mSkel = detM.3
                    try? FileManager.default.removeItem(atPath: tmpMHl)
                    setVisualHighlightOnly(sim, enabled: false)
                    takeSimScreenshot(udid: udid, path: mPng, isPhysical: false)
                    setVisualHighlightOnly(sim, enabled: true)
                }
                let mFocus = del.lastFocus
                let mDet = mFocus != nil ? fetchFocusDetails(sim, focus: mFocus!) : [:]
                let mUtt = (mDet["spoken"] as? String) ?? (mDet["caption"] as? String) ?? mTitle
                if !isPhys || mBox == nil {
                    drawAuthenticVoiceOverOverlay(pngPath: mPng, box: mBox, caption: mUtt)
                }
                stepsOut.append([
                    "i": stepNum,
                    "png": mPng,
                    "node": NSNull(),
                    "utterance": mUtt,
                    "raw_caption": (mDet["caption"] as? String) ?? mUtt,
                    "page_title": mTitle,
                    "is_skeleton": mSkel,
                    "box": mBox as Any,
                    "in_overlay": false,
                    "label": !mTitle.isEmpty ? mTitle : "Modal / Drawer",
                    "screen_change": true,
                    "is_modal": true
                ])
                // Intentar cerrar modal por WKWebView o accion accesible
                _ = evaluateWKWebViewJS(
                    udid: udid,
                    jsExpr: "(() => { const el = document.querySelector('button[aria-label=\"Cerrar\"],button[aria-label=\"Close\"],button[data-testid*=\"close\"]'); if (el) { el.focus({ preventScroll: true }); el.click(); return 'closed'; } return 'no'; })()"
                )
                RunLoop.current.run(until: Date().addingTimeInterval(1.4))
            }
        }
    }

    setInspectorOverlay(sim, enabled: false)
    let resultObj: [String: Any] = [
        "steps": stepsOut,
        "tree_nodes": treeNodesOut
    ]
    let jsonData = try! JSONSerialization.data(withJSONObject: resultObj)
    print(String(data: jsonData, encoding: .utf8)!)
    exit(0)
}

print("usage: vo_bridge <walk|rwi-eval|tap-element|reset-overlay> [options]")

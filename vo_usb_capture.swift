// vo_usb_capture.swift - Captura nativa de pantalla (.png) y video (.mp4) de un iPhone fisico conectado por USB
// usando CoreMediaIO (kCMIOHardwarePropertyAllowScreenCaptureDevices) + AVFoundation, sin dependencias externas.
import Foundation
import AVFoundation
import CoreMediaIO
import CoreMedia
import CoreVideo
import AppKit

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
    // Dar margen al daemon CoreMediaIO para publicar el feed USB del iPhone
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

class MovieStopDelegate: NSObject, AVCaptureFileOutputRecordingDelegate {
    var finished = false
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        finished = true
    }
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

if cmd == "record" {
    let out = argVal("--out", default: args.count > 1 ? args[1] : "")
    guard !out.isEmpty else {
        fputs("usage: vo_usb_capture record --out <file.mp4> [--udid <udid>]\n", stderr)
        exit(1)
    }
    guard let dev = findIOSCaptureDevices(udid: udid).first,
          let input = try? AVCaptureDeviceInput(device: dev) else {
        fputs("no USB iOS capture device found\n", stderr)
        exit(2)
    }
    try? FileManager.default.removeItem(atPath: out)
    let session = AVCaptureSession()
    session.sessionPreset = .high
    guard session.canAddInput(input) else { exit(3) }
    session.addInput(input)

    let movieOut = AVCaptureMovieFileOutput()
    guard session.canAddOutput(movieOut) else { exit(4) }
    session.addOutput(movieOut)

    let stopDel = MovieStopDelegate()
    var shouldStop = false
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let sigIntSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    sigIntSrc.setEventHandler { shouldStop = true }
    sigIntSrc.resume()
    let sigTermSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    sigTermSrc.setEventHandler { shouldStop = true }
    sigTermSrc.resume()

    session.startRunning()
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    movieOut.startRecording(to: URL(fileURLWithPath: out), recordingDelegate: stopDel)

    while !shouldStop {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    movieOut.stopRecording()
    let finDeadline = Date().addingTimeInterval(4.0)
    while !stopDel.finished && Date() < finDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
    }
    session.stopRunning()
    exit(0)
}

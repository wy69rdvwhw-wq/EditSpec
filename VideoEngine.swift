import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct VideoStats {
    let url: URL
    let name: String
    let exactFPS: String
    let rawFPS: Float
    let totalFrames: Int
    let duration: String
    let resolution: String
    let codec: String
    let bitrate: String
    let mode: String
    let tiktokSafe: Bool
    let tiktokNote: String
}

enum TargetFPS: String, CaseIterable, Identifiable {
    case fps24 = "24 fps"
    case fps23976 = "23.976 fps"
    case fps30 = "30 fps"
    case fps60 = "60 fps"
    var id: String { rawValue }
    var frameDuration: CMTime {
        switch self {
        case .fps24: return CMTime(value: 1, timescale: 24)
        case .fps23976: return CMTime(value: 1001, timescale: 24000)
        case .fps30: return CMTime(value: 1, timescale: 30)
        case .fps60: return CMTime(value: 1, timescale: 60)
        }
    }
    var fileTag: String {
        switch self {
        case .fps24: return "24fps"
        case .fps23976: return "23976fps"
        case .fps30: return "30fps"
        case .fps60: return "60fps"
        }
    }
}

enum VideoEngine {
    static func inspect(url: URL, isSecurityScoped: Bool) async throws -> VideoStats {
        let access = isSecurityScoped ? url.startAccessingSecurityScopedResource() : false
        defer { if access { url.stopAccessingSecurityScopedResource() } }

        let tempCopy = FileManager.default.temporaryDirectory.appendingPathComponent("inspect_" + url.lastPathComponent)
        try? FileManager.default.removeItem(at: tempCopy)
        try? FileManager.default.copyItem(at: url, to: tempCopy)
        let targetURL = FileManager.default.fileExists(atPath: tempCopy.path) ? tempCopy : url

        let asset = AVURLAsset(url: targetURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "EditSpec", code: 1, userInfo: [NSLocalizedDescriptionKey: "No video track found."])
        }
        let fps = try await track.load(.nominalFrameRate)
        let minDur = try await track.load(.minFrameDuration)
        let size = try await track.load(.naturalSize)
        let rate = try await track.load(.estimatedDataRate)
        let dur = try await asset.load(.duration)
        let formats = try await track.load(.formatDescriptions)

        var codecStr = "Unknown"
        if let desc = formats.first {
            let subType = CMFormatDescriptionGetMediaSubType(desc)
            let chars = [
                Character(UnicodeScalar((subType >> 24) & 0xff)!),
                Character(UnicodeScalar((subType >> 16) & 0xff)!),
                Character(UnicodeScalar((subType >> 8) & 0xff)!),
                Character(UnicodeScalar(subType & 0xff)!)
            ]
            codecStr = String(chars).uppercased()
        }

        let seconds = CMTimeGetSeconds(dur)
        let minFPS = minDur.seconds > 0 ? Float(1.0 / minDur.seconds) : fps
        let isVFR = abs(minFPS - fps) > 0.5
        let mbps = rate / 1_000_000
        let isCleanFPS = abs(fps - 24.0) < 0.05 || abs(fps - 23.976) < 0.05 || abs(fps - 30.0) < 0.05 || abs(fps - 60.0) < 0.05
        let safe = !isVFR && isCleanFPS && mbps <= 25.0

        let note: String
        if isVFR { note = "Variable Frame Rate detected — TikTok may desync or re-encode." }
        else if mbps > 25.0 { note = String(format: "High bitrate (%.1f Mbps) — TikTok will heavily compress this.", mbps) }
        else if !isCleanFPS { note = String(format: "Non-standard FPS (%.2f) — may trigger 30 fps conversion.", fps) }
        else { note = "Clean CFR stream — ready for TikTok Upload HD." }

        return VideoStats(
            url: targetURL, name: url.lastPathComponent,
            exactFPS: String(format: "%.3f fps", fps), rawFPS: fps,
            totalFrames: Int(round(seconds * Double(fps))),
            duration: String(format: "%.2f sec", seconds),
            resolution: String(Int(abs(size.width))) + " × " + String(Int(abs(size.height))),
            codec: codecStr, bitrate: String(format: "%.2f Mbps", mbps),
            mode: isVFR ? "Variable (VFR)" : "Constant (CFR)",
            tiktokSafe: safe, tiktokNote: note
        )
    }

    static func convert(sourceURL: URL, target: TargetFPS) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "EditSpec", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing video track."])
        }
        let duration = try await asset.load(.duration)
        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)

        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw NSError(domain: "EditSpec", code: 3, userInfo: [NSLocalizedDescriptionKey: "Composition error."])
        }
        try compVideo.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: videoTrack, at: .zero)

        if let audioTrack = try await asset.loadTracks(withMediaType: .audio).first,
           let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try compAudio.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: audioTrack, at: .zero)
        }

        let transformedSize = naturalSize.applying(preferredTransform)
        let videoComp = AVMutableVideoComposition()
        videoComp.frameDuration = target.frameDuration
        videoComp.renderSize = CGSize(width: abs(transformedSize.width), height: abs(transformedSize.height))

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compVideo)
        layerInstruction.setTransform(preferredTransform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        videoComp.instructions = [instruction]

        let fileName = sourceURL.deletingPathExtension().lastPathComponent + "_" + target.fileTag + ".mp4"
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: outURL)

        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw NSError(domain: "EditSpec", code: 4, userInfo: [NSLocalizedDescriptionKey: "Exporter failed."])
        }
        exporter.outputURL = outURL
        exporter.outputFileType = .mp4
        exporter.videoComposition = videoComp
        exporter.shouldOptimizeForNetworkUse = false
        await exporter.export()
        return outURL
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct VideoFileTransferable: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in SentTransferredFile(movie.url) }
        importing: { received in
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(received.file.lastPathComponent)
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return Self(url: copy)
        }
    }
}

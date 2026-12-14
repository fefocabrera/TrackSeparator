import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

private final class AudioMeterOutput: NSObject, SCStreamOutput {
    private let lock = NSLock()
    private var currentRMS = 0.0
    private var sampleTime = Date.distantPast
    private var audioBlockCount = 0
    private var currentFormat = "sin muestras"
    private var diagnostic = ""

    func snapshot() -> (rms: Double, lastSampleAt: Date, blocks: Int, format: String, diagnostic: String) {
        lock.lock()
        defer { lock.unlock() }
        return (currentRMS, sampleTime, audioBlockCount, currentFormat, diagnostic)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        lock.lock()
        audioBlockCount += 1
        lock.unlock()
        guard CMSampleBufferIsValid(sampleBuffer),
              let format = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(format) else {
            setDiagnostic("el sample buffer no tiene formato de audio válido")
            return
        }
        let asbd = asbdPointer.pointee
        let formatLabel = String(format: "id=%08x, %d-bit, %d ch, %.0f Hz, flags=%08x", asbd.mFormatID, asbd.mBitsPerChannel, asbd.mChannelsPerFrame, asbd.mSampleRate, asbd.mFormatFlags)
        guard let audioFormat = AVAudioFormat(streamDescription: asbdPointer) else {
            setDiagnostic("formato no reconocido (\(formatLabel))")
            return
        }

        var needed = 0
        let sizingStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: &needed, bufferListOut: nil, bufferListSize: 0,
            blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0, blockBufferOut: nil)
        guard sizingStatus == noErr || sizingStatus == kCMSampleBufferError_ArrayTooSmall, needed > 0 else {
            setDiagnostic("consulta del AudioBufferList falló (OSStatus \(sizingStatus))")
            return
        }

        let raw = UnsafeMutableRawPointer.allocate(byteCount: needed, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var blockBuffer: CMBlockBuffer?
        let result = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: needed,
            blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0, blockBufferOut: &blockBuffer)
        guard result == noErr, let blockBuffer else {
            setDiagnostic("lectura del AudioBufferList falló (OSStatus \(result))")
            return
        }
        _ = blockBuffer

        let buffers = UnsafeMutableAudioBufferListPointer(list)
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard !buffers.isEmpty, frames > 0 else {
            setDiagnostic("el bloque llegó vacío")
            return
        }
        var sum = 0.0
        var count = 0
        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            let channels = max(1, Int(buffer.mNumberChannels))
            let sampleCount = Int(frames) * (audioFormat.isInterleaved ? channels : 1)
            if audioFormat.commonFormat == .pcmFormatFloat32 {
                let samples = data.assumingMemoryBound(to: Float.self)
                for index in 0..<sampleCount { let value = Double(samples[index]); sum += value * value }
                count += sampleCount
            } else if audioFormat.commonFormat == .pcmFormatInt16 {
                let samples = data.assumingMemoryBound(to: Int16.self)
                for index in 0..<sampleCount { let value = Double(samples[index]) / 32768.0; sum += value * value }
                count += sampleCount
            } else if audioFormat.commonFormat == .pcmFormatInt32 {
                let samples = data.assumingMemoryBound(to: Int32.self)
                for index in 0..<sampleCount { let value = Double(samples[index]) / 2_147_483_648.0; sum += value * value }
                count += sampleCount
            }
        }
        guard count > 0 else {
            setDiagnostic("formato PCM no soportado (\(formatLabel), común=\(audioFormat.commonFormat.rawValue))")
            return
        }
        lock.lock()
        currentRMS = min(1, max(0, sqrt(sum / Double(count))))
        sampleTime = Date()
        currentFormat = formatLabel
        diagnostic = ""
        lock.unlock()
    }

    private func setDiagnostic(_ message: String) {
        lock.lock()
        diagnostic = message
        lock.unlock()
    }
}

@main
struct CaptureProbeMain {
    static func main() async {
        do {
            if let index = CommandLine.arguments.firstIndex(of: "--infer-once") {
                guard CommandLine.arguments.indices.contains(index + 1),
                      let seconds = Double(CommandLine.arguments[index + 1]),
                      (0.5...3.0).contains(seconds) else {
                    throw ProbeError.invalidWindow
                }
                try await captureAndInfer(seconds: seconds, gains: try parseGains(), listen: false)
            } else if let index = CommandLine.arguments.firstIndex(of: "--infer-listen") {
                guard CommandLine.arguments.indices.contains(index + 1),
                      let seconds = Double(CommandLine.arguments[index + 1]),
                      (1.0...3.0).contains(seconds) else {
                    throw ProbeError.invalidListenWindow
                }
                try await captureAndInfer(seconds: seconds, gains: try parseGains(), listen: true, compare: false)
            } else if let index = CommandLine.arguments.firstIndex(of: "--infer-compare") {
                guard CommandLine.arguments.indices.contains(index + 1),
                      let seconds = Double(CommandLine.arguments[index + 1]),
                      (1.0...3.0).contains(seconds) else {
                    throw ProbeError.invalidListenWindow
                }
                try await captureAndInfer(seconds: seconds, gains: try parseGains(), listen: false, compare: true)
            } else {
                try await captureSpotify()
            }
        }
        catch { fputs("No se pudo capturar Spotify: \(error.localizedDescription)\n", stderr); exit(1) }
    }

    private static func captureSpotify() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard let spotify = content.applications.first(where: { $0.bundleIdentifier == "com.spotify.client" }) else {
            throw ProbeError.spotifyNotRunning
        }
        guard let display = content.displays.first else { throw ProbeError.noDisplay }

        let filter = SCContentFilter(display: display, including: [spotify], exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2

        let meter = AudioMeterOutput()
        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
        try stream.addStreamOutput(meter, type: .audio, sampleHandlerQueue: DispatchQueue(label: "trackseparator.capture", qos: .userInitiated))
        try await stream.startCapture()
        fputs("Capturando Spotify (com.spotify.client) solamente. No se guarda audio. Presioná Ctrl+C para detener.\n", stderr)

        while true {
            try await Task.sleep(for: .milliseconds(250))
            let sample = meter.snapshot()
            let rms = Date().timeIntervalSince(sample.lastSampleAt) > 1 ? 0 : sample.rms
            let dbFS = rms > 0 ? 20 * log10(rms) : -120
            let detail = sample.diagnostic.isEmpty ? sample.format : sample.diagnostic
            print(String(format: "Spotify  RMS %5.1f%%   %6.1f dBFS   bloques=%d   %@", rms * 100, dbFS, sample.blocks, detail))
            fflush(stdout)
        }
    }

    private static func captureAndInfer(seconds: Double, gains: [Double], listen: Bool, compare: Bool = false) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard let spotify = content.applications.first(where: { $0.bundleIdentifier == "com.spotify.client" }) else {
            throw ProbeError.spotifyNotRunning
        }
        guard let display = content.displays.first else { throw ProbeError.noDisplay }
        fputs("Cargando xumx-SliCQ y ONNX Runtime (la primera carga puede llevar decenas de segundos).\n", stderr)
        let modelWorker = try startModelWorker(seconds: seconds, gains: gains, emitPCM: listen, emitComparison: compare)
        fputs("Modelo listo; ahora capturo \(seconds) s de Spotify en RAM. La salida normal sigue activa.\n", stderr)
        let frameCount = Int((seconds * 48_000).rounded())
        let output = AudioWindowOutput(targetFrames: frameCount)
        let filter = SCContentFilter(display: display, including: [spotify], exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
        try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: DispatchQueue(label: "trackseparator.window-capture", qos: .userInitiated))
        do { try await stream.startCapture() }
        catch { modelWorker.cancel(); throw error }

        let deadline = Date().addingTimeInterval(30)
        while !output.isComplete {
            if Date() >= deadline {
                try? await stream.stopCapture()
                modelWorker.cancel()
                throw ProbeError.captureTimedOut(output.diagnostic)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await stream.stopCapture()
        let pcm = output.interleavedPCM()
        let willPlay = listen || compare
        fputs(willPlay ? "Bloque capturado; ejecutando inferencia en CPU. El resultado queda en RAM para la escucha.\n" : "Bloque capturado; ejecutando inferencia en CPU. No se reproducen ni guardan los stems.\n", stderr)
        let result = try modelWorker.process(pcm: pcm, seconds: seconds, expectsPCM: willPlay, expectsComparison: compare)
        FileHandle.standardOutput.write(result.report)
        if !result.report.isEmpty && result.report.last != 0x0A { FileHandle.standardOutput.write(Data([0x0A])) }
        if listen, let outputPCM = result.audio.first {
            fputs("Pausá Spotify ahora. La muestra filtrada se reproducirá automáticamente en 5 segundos por la salida actual.\n", stderr)
            try await Task.sleep(for: .seconds(5))
            try await playProcessedWindow(outputPCM, seconds: seconds)
            fputs("Muestra terminada. Podés reanudar Spotify.\n", stderr)
        }
        if compare {
            let labels = ["Mezcla completa", "Sin batería", "Sin bajo", "Sin voz"]
            guard result.audio.count == labels.count else { throw ProbeError.invalidPlaybackData(result.audio.count) }
            fputs("Pausá Spotify ahora. Las cuatro versiones del mismo fragmento se reproducirán en orden tras 5 segundos.\n", stderr)
            try await Task.sleep(for: .seconds(5))
            for (label, audio) in zip(labels, result.audio) {
                fputs("▶ \(label)\n", stderr)
                try await playProcessedWindow(audio, seconds: seconds)
                try await Task.sleep(for: .milliseconds(700))
            }
            fputs("Comparación terminada. Podés reanudar Spotify.\n", stderr)
        }
    }

    private static func startModelWorker(seconds: Double, gains: [Double], emitPCM: Bool, emitComparison: Bool = false) throws -> ModelWorker {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let python = root.appendingPathComponent("stemgenrt/.venv-benchmark/bin/python")
        let worker = root.appendingPathComponent("streaming-prototype/separate_captured_window.py")
        guard FileManager.default.isExecutableFile(atPath: python.path) else { throw ProbeError.workerPythonMissing(python.path) }
        guard FileManager.default.fileExists(atPath: worker.path) else { throw ProbeError.workerMissing(worker.path) }

        let process = Process()
        process.executableURL = python
        var workerArguments = [worker.path, "--seconds", String(seconds), "--threads", "2", "--gains"]
            + gains.map { String($0) }
        if emitPCM { workerArguments.append("--emit-pcm") }
        if emitComparison { workerArguments.append("--emit-compare") }
        process.arguments = workerArguments
        process.currentDirectoryURL = root
        var environment = ProcessInfo.processInfo.environment
        environment["DYLD_FRAMEWORK_PATH"] = root.appendingPathComponent("stemgenrt/.runtime").path
        process.environment = environment
        let input = Pipe()
        let standardOutput = Pipe()
        let standardError = Pipe()
        process.standardInput = input
        process.standardOutput = standardOutput
        process.standardError = standardError
        try process.run()

        var line = Data()
        let outputHandle = standardOutput.fileHandleForReading
        while true {
            let byte = outputHandle.readData(ofLength: 1)
            guard !byte.isEmpty else {
                let errors = standardError.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let message = String(data: errors, encoding: .utf8) ?? "error desconocido"
                throw ProbeError.modelFailed(message.isEmpty ? "el worker terminó antes de quedar listo" : message)
            }
            if byte[byte.startIndex] == 0x0A {
                let text = String(data: line, encoding: .utf8) ?? ""
                if text.hasPrefix("MODEL_READY\t") { break }
                if !text.isEmpty { fputs("[worker] \(text)\n", stderr) }
                line.removeAll(keepingCapacity: true)
            } else {
                line.append(byte)
            }
        }
        return ModelWorker(process: process, input: input.fileHandleForWriting,
                           output: outputHandle, errors: standardError.fileHandleForReading)
    }

    private static func playProcessedWindow(_ pcm: Data, seconds: Double) async throws {
        let frames = Int((seconds * 48_000).rounded())
        guard pcm.count == frames * 2 * MemoryLayout<Float>.size else {
            throw ProbeError.invalidPlaybackData(pcm.count)
        }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                   channels: 2, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        let source = pcm.withUnsafeBytes { $0.bindMemory(to: Float.self) }
        guard let channels = buffer.floatChannelData else { throw ProbeError.outputFormatUnavailable }
        for frame in 0..<frames {
            channels[0][frame] = source[frame * 2]
            channels[1][frame] = source[frame * 2 + 1]
        }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try engine.start()
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in }
        player.play()
        try await Task.sleep(for: .milliseconds(Int((seconds + 0.35) * 1000)))
        player.stop()
        engine.stop()
    }

    private static func parseGains() throws -> [Double] {
        guard let index = CommandLine.arguments.firstIndex(of: "--gains") else { return [1, 1, 1, 1] }
        guard CommandLine.arguments.count >= index + 5 else { throw ProbeError.invalidGains }
        let values = (1...4).compactMap { Double(CommandLine.arguments[index + $0]) }
        guard values.count == 4, values.allSatisfy({ (0...1).contains($0) }) else {
            throw ProbeError.invalidGains
        }
        return values
    }
}

private final class ModelWorker {
    private let process: Process
    private let input: FileHandle
    private let output: FileHandle
    private let errors: FileHandle

    init(process: Process, input: FileHandle, output: FileHandle, errors: FileHandle) {
        self.process = process
        self.input = input
        self.output = output
        self.errors = errors
    }

    func process(pcm: Data, seconds: Double, expectsPCM: Bool, expectsComparison: Bool) throws -> (report: Data, audio: [Data]) {
        try input.write(contentsOf: pcm)
        try input.close()
        let completeOutput = output.readDataToEndOfFile()
        let errorText = String(data: errors.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ProbeError.modelFailed(errorText.isEmpty ? "el worker devolvió estado \(process.terminationStatus)" : errorText)
        }
        guard expectsPCM else { return (completeOutput, []) }
        let expectedBytes = Int((seconds * 48_000).rounded()) * 2 * MemoryLayout<Float>.size
        if expectsComparison {
            let trailerBytes = 8 + 4 * (8 + expectedBytes)
            guard completeOutput.count >= trailerBytes else {
                throw ProbeError.invalidPlaybackData(completeOutput.count)
            }
            let trailerStart = completeOutput.count - trailerBytes
            let declaredCount = readUInt64(completeOutput, at: trailerStart)
            guard declaredCount == 4 else { throw ProbeError.invalidPlaybackData(Int(declaredCount)) }
            var cursor = trailerStart + 8
            var clips: [Data] = []
            clips.reserveCapacity(4)
            for _ in 0..<4 {
                let length = readUInt64(completeOutput, at: cursor)
                cursor += 8
                guard length == UInt64(expectedBytes), cursor + expectedBytes <= completeOutput.count else {
                    throw ProbeError.invalidPlaybackData(Int(length))
                }
                clips.append(completeOutput.subdata(in: cursor..<(cursor + expectedBytes)))
                cursor += expectedBytes
            }
            return (completeOutput.subdata(in: 0..<trailerStart), clips)
        }
        guard completeOutput.count >= expectedBytes + 8 else {
            throw ProbeError.invalidPlaybackData(completeOutput.count)
        }
        let markerStart = completeOutput.count - expectedBytes - 8
        let declaredLength = readUInt64(completeOutput, at: markerStart)
        guard declaredLength == UInt64(expectedBytes) else {
            throw ProbeError.invalidPlaybackData(Int(declaredLength))
        }
        let report = completeOutput.subdata(in: 0..<markerStart)
        let processedPCM = completeOutput.subdata(in: (markerStart + 8)..<completeOutput.count)
        return (report, [processedPCM])
    }

    private func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
        data[offset..<(offset + 8)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }

    func cancel() {
        try? input.close()
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }
}

private final class AudioWindowOutput: NSObject, SCStreamOutput {
    private let lock = NSLock()
    private let targetFrames: Int
    private var left: [Float] = []
    private var right: [Float] = []
    private var errorMessage = ""

    init(targetFrames: Int) {
        self.targetFrames = targetFrames
        super.init()
        left.reserveCapacity(targetFrames)
        right.reserveCapacity(targetFrames)
    }

    var isComplete: Bool {
        lock.lock()
        defer { lock.unlock() }
        return left.count >= targetFrames
    }

    var diagnostic: String {
        lock.lock()
        defer { lock.unlock() }
        return errorMessage
    }

    func interleavedPCM() -> Data {
        lock.lock()
        defer { lock.unlock() }
        let count = min(targetFrames, left.count, right.count)
        var data = Data(count: count * 2 * MemoryLayout<Float>.size)
        data.withUnsafeMutableBytes { raw in
            let samples = raw.bindMemory(to: Float.self)
            for frame in 0..<count {
                samples[frame * 2] = left[frame]
                samples[frame * 2 + 1] = right[frame]
            }
        }
        return data
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, CMSampleBufferIsValid(sampleBuffer),
              let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: asbd),
              format.commonFormat == .pcmFormatFloat32 else {
            setError("Spotify no entregó PCM Float32 reconocible.")
            return
        }

        var needed = 0
        let sizing = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: &needed, bufferListOut: nil, bufferListSize: 0,
            blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0, blockBufferOut: nil)
        guard (sizing == noErr || sizing == kCMSampleBufferError_ArrayTooSmall), needed > 0 else {
            setError("No se pudo consultar el tamaño PCM (OSStatus \(sizing)).")
            return
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: needed, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var blockBuffer: CMBlockBuffer?
        let result = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: needed,
            blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0, blockBufferOut: &blockBuffer)
        guard result == noErr, let blockBuffer else {
            setError("No se pudo leer PCM (OSStatus \(result)).")
            return
        }
        _ = blockBuffer

        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        var frameLeft: [Float] = []
        var frameRight: [Float] = []
        frameLeft.reserveCapacity(Int(frames))
        frameRight.reserveCapacity(Int(frames))

        if format.isInterleaved, let buffer = buffers.first, let data = buffer.mData {
            let available = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / 2
            let count = min(Int(frames), available)
            let samples = data.assumingMemoryBound(to: Float.self)
            for index in 0..<count {
                frameLeft.append(samples[index * 2])
                frameRight.append(samples[index * 2 + 1])
            }
        } else if buffers.count >= 2 {
            for channel in 0..<2 {
                guard let data = buffers[channel].mData else { return }
                let count = min(Int(frames), Int(buffers[channel].mDataByteSize) / MemoryLayout<Float>.size)
                let samples = data.assumingMemoryBound(to: Float.self)
                if channel == 0 { frameLeft.append(contentsOf: UnsafeBufferPointer(start: samples, count: count)) }
                else { frameRight.append(contentsOf: UnsafeBufferPointer(start: samples, count: count)) }
            }
        } else {
            setError("El audio de Spotify no contiene dos canales PCM.")
            return
        }

        let count = min(frameLeft.count, frameRight.count)
        lock.lock()
        let remaining = targetFrames - left.count
        let appendCount = min(count, max(0, remaining))
        if appendCount > 0 {
            left.append(contentsOf: frameLeft.prefix(appendCount))
            right.append(contentsOf: frameRight.prefix(appendCount))
        }
        lock.unlock()
    }

    private func setError(_ message: String) {
        lock.lock()
        errorMessage = message
        lock.unlock()
    }
}

private enum ProbeError: LocalizedError {
    case spotifyNotRunning
    case noDisplay
    case invalidWindow
    case invalidListenWindow
    case invalidGains
    case captureTimedOut(String)
    case workerPythonMissing(String)
    case workerMissing(String)
    case modelFailed(String)
    case invalidPlaybackData(Int)
    case outputFormatUnavailable

    var errorDescription: String? {
        switch self {
        case .spotifyNotRunning: return "Spotify no está abierto. Abrilo y volvé a iniciar la prueba."
        case .noDisplay: return "macOS no informó una pantalla para crear la captura por aplicación."
        case .invalidWindow: return "Indicá --infer-once y una ventana entre 0.5 y 3 segundos."
        case .invalidListenWindow: return "Indicá --infer-listen y una ventana entre 1 y 3 segundos."
        case .invalidGains: return "Indicá cuatro ganancias entre 0 y 1 en orden: bajo, voz, otros, batería."
        case .captureTimedOut(let detail): return "La captura no reunió el bloque solicitado en 30 segundos. \(detail)"
        case .workerPythonMissing(let path): return "No encuentro el Python local del worker en \(path)."
        case .workerMissing(let path): return "No encuentro el script local de separación en \(path)."
        case .modelFailed(let detail): return "Falló la separación local: \(detail)"
        case .invalidPlaybackData(let count): return "El audio procesado llegó incompleto o con longitud inválida (\(count) bytes)."
        case .outputFormatUnavailable: return "No se pudo preparar audio estéreo Float32 para la salida actual."
        }
    }
}

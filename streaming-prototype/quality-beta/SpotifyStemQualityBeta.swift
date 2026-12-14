import UniformTypeIdentifiers
import AppKit
import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

private struct SeparationMode: Decodable {
    let id: String
    let title: String
    let window: Double
    let hop: Double
    let gap: Double?
    let blend: Float?
    let refine: Bool
}

private let separationModes: [SeparationMode] = {
    guard let url = Bundle.main.url(forResource: "separation_modes", withExtension: "json"),
          let data = try? Data(contentsOf: url),
          let modes = try? JSONDecoder().decode([SeparationMode].self, from: data),
          Array(modes.prefix(4)).map(\.id) == ["fluid", "intermediate", "hybrid", "refined"] else {
        preconditionFailure("El paquete no incluye el catálogo de modos de separación válido.")
    }
    return modes
}()

private final class FilterDiagnostics {
    static let shared = FilterDiagnostics()
    private let queue = DispatchQueue(label: "com.trackseparator.filter-diagnostics", qos: .utility)
    private let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/SpotifyStemFilter", isDirectory: true)
    private var fileURL: URL { directory.appendingPathComponent("SpotifyStemFilter.log") }

    func write(_ message: String) {
        queue.async { [directory, fileURL] in
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
                   let size = attributes[.size] as? NSNumber, size.intValue > 1_000_000 {
                    let previous = directory.appendingPathComponent("SpotifyStemFilter.previous.log")
                    try? FileManager.default.removeItem(at: previous)
                    try? FileManager.default.moveItem(at: fileURL, to: previous)
                }
                if !FileManager.default.fileExists(atPath: fileURL.path) {
                    FileManager.default.createFile(atPath: fileURL.path, contents: nil)
                }
                let handle = try FileHandle(forWritingTo: fileURL)
                try handle.seekToEnd()
                let timestamp = ISO8601DateFormatter().string(from: Date())
                let line = "\(timestamp) \(message.replacingOccurrences(of: "\n", with: " "))\n"
                try handle.write(contentsOf: Data(line.utf8))
                try handle.close()
            } catch {
                // Diagnostics must never interrupt audio processing.
            }
        }
    }
}

@_silgen_name("ts_tap_create") private func tapCreate() -> UnsafeMutableRawPointer?
@_silgen_name("ts_tap_start") private func tapStart(_ handle: UnsafeMutableRawPointer?, _ error: UnsafeMutablePointer<CChar>?, _ capacity: Int) -> Int32
@_silgen_name("ts_tap_stop") private func tapStop(_ handle: UnsafeMutableRawPointer?)
@_silgen_name("ts_tap_destroy") private func tapDestroy(_ handle: UnsafeMutableRawPointer?)
@_silgen_name("ts_tap_available") private func tapAvailable(_ handle: UnsafeMutableRawPointer?) -> Int
@_silgen_name("ts_tap_read") private func tapRead(_ handle: UnsafeMutableRawPointer?, _ output: UnsafeMutablePointer<Float>, _ frames: Int) -> Int
@_silgen_name("ts_tap_dropped") private func tapDropped(_ handle: UnsafeMutableRawPointer?) -> UInt64
@_silgen_name("ts_tap_included_processes") private func tapIncludedProcesses(_ handle: UnsafeMutableRawPointer?) -> UnsafePointer<CChar>?
@_silgen_name("ts_audio_output_device_count") private func outputDeviceCount() -> Int
@_silgen_name("ts_audio_output_device_id") private func outputDeviceID(_ index: Int) -> UInt32
@_silgen_name("ts_audio_output_device_name") private func outputDeviceName(_ id: UInt32, _ name: UnsafeMutablePointer<CChar>?, _ capacity: Int) -> Int32
@_silgen_name("ts_audio_default_output") private func defaultOutputDeviceID() -> UInt32

private enum BetaError: LocalizedError {
    case tapUnavailable
    case aggregateUnavailable
    case runtimeMissing(String)
    case modelWorker(String)
    case invalidPCM
    case outputDevice

    var errorDescription: String? {
        switch self {
        case .tapUnavailable: return "No se pudo crear la captura selectiva de Spotify."
        case .aggregateUnavailable: return "No se pudo iniciar el dispositivo privado de captura."
        case .runtimeMissing(let path): return "Falta el entorno local de IA: \(path)"
        case .modelWorker(let message): return message
        case .invalidPCM: return "La salida procesada llegó incompleta."
        case .outputDevice: return "No se pudo abrir la salida de audio seleccionada."
        }
    }
}

private final class SpotifyProcessCapture {
    private let handle = tapCreate()
    deinit { stop(); tapDestroy(handle) }
    func start() throws {
        var error = [CChar](repeating: 0, count: 512)
        let result = error.withUnsafeMutableBufferPointer { tapStart(handle, $0.baseAddress, $0.count) }
        guard result == 0 else {
            let message = String(cString: error)
            throw BetaError.modelWorker(message.isEmpty ? "No se pudo iniciar la captura selectiva." : message)
        }
    }
    func stop() { tapStop(handle) }
    func availableFrames() -> Int { tapAvailable(handle) }
    func droppedFrames() -> UInt64 { tapDropped(handle) }
    func includedProcesses() -> String {
        guard let value = tapIncludedProcesses(handle) else { return "unknown" }
        return String(cString: value)
    }
    func pop(into samples: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        tapRead(handle, samples, frames)
    }
}

private final class FastCycleResult {
    private let lock = NSLock()
    private var hqSamples: [Float]?
    private var gapSamples: [Float]?
    private var errorMessage: String?

    func store(hq: [Float]?, gap: [Float]?, error: String?) {
        lock.lock(); defer { lock.unlock() }
        hqSamples = hq
        gapSamples = gap
        errorMessage = error
    }

    func read() -> ([Float]?, [Float]?, String?) {
        lock.lock(); defer { lock.unlock() }
        return (hqSamples, gapSamples, errorMessage)
    }
}

private final class SpotifyFilterEngine {
    private let controlLock = NSLock()
    private let resourceLock = NSRecursiveLock()
    private var gains: [Float] = [1, 1, 1, 1] // bass, vocals, other, drums
    private var stopRequested = false
    private var worker: Process?
    private var workerInput: FileHandle?
    private var workerOutput: FileHandle?
    private var fastWorker: Process?
    private var fastWorkerInput: FileHandle?
    private var fastWorkerOutput: FileHandle?
    private var blendWeight: Float = separationModes[2].blend ?? 0
    private var previousTail = [Float](repeating: 0, count: 48000 * 2)
    private var firstAudio = true
    private var smoothedOverlapCorrelation: Float = 0
    private var scheduledOutputBlocks = 0
    private var lastOutputSchedule: Date?
    private var capture: SpotifyProcessCapture?
    private var audioEngine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var window = [Float](repeating: 0, count: 192000 * 2)
    private var windowFrames = 192000
    private var hopFrames = 48000
    let guide = SongGuide()
    private let clockLock = NSLock()
    private weak var clockPlayer: AVAudioPlayerNode?
    private var guideLead = 0.0
    private var playbackScheduled = false
    private var queuedOutputFrames = 0
    private var guideFrame = 0
    func playbackSeconds() -> Double {
        clockLock.lock(); let node = clockPlayer; clockLock.unlock()
        guard let p = node, p.isPlaying, let t = p.lastRenderTime, let clock = p.playerTime(forNodeTime:t) else { return -1 }
        guard clock.sampleTime >= 0 else { return -1 }
        return Double(clock.sampleTime)/clock.sampleRate
    }
    private var gapFrames = 0
    private var cycleFrames = 192000
    private var transitionFrames = 48000
    private let callback: (String, Bool) -> Void

    init(status: @escaping (String, Bool) -> Void) { callback = status }

    func setGains(_ values: [Float]) {
        controlLock.lock(); gains = values.map { min(1, max(0, $0)) }; controlLock.unlock()
    }

    func setBlend(_ value: Float) {
        controlLock.lock(); blendWeight = min(1, max(0, value)); controlLock.unlock()
    }

    private func currentBlend() -> Float {
        controlLock.lock(); defer { controlLock.unlock() }; return blendWeight
    }

    private func modeName(_ mode: Int) -> String { separationModes[mode].id }

    func start(outputDevice: UInt32, mode: Int, lead:Double) {
        guideLead = lead
        playbackScheduled = false
        queuedOutputFrames = 0
        controlLock.lock(); stopRequested = false; controlLock.unlock()
        let configuration = separationModes[mode]
        let useHybrid = configuration.gap != nil
        // With a longer playback buffer, amortize worker overhead over a two-second hop.
        let timing = !useHybrid && lead >= 10 ? separationModes[1] : configuration
        let windowDuration = timing.window
        windowFrames = Int(windowDuration * 48000)
        hopFrames = Int(timing.hop * 48000)
        gapFrames = Int((timing.gap ?? 0) * 48000)
        cycleFrames = windowFrames + gapFrames
        transitionFrames = useHybrid ? 48000 : hopFrames
        window = [Float](repeating: 0, count: windowFrames * 2)
        previousTail = [Float](repeating: 0, count: hopFrames * 2)
        guideFrame = 0
        firstAudio = true
        smoothedOverlapCorrelation = 0
        scheduledOutputBlocks = 0
        lastOutputSchedule = nil
        let startupPrebufferBlocks = (mode == 0 || mode == 3) ? 1 : 2
        FilterDiagnostics.shared.write("start mode=\(modeName(mode)) window_seconds=\(windowDuration) hop_ms=\(hopFrames / 48) capture=CoreAudio_muted_process_tap_Spotify_and_Safari_WebKit_helpers output_device=\(outputDevice) prebuffer_blocks=\(startupPrebufferBlocks) audio_saved=false")
        let preparingMessage = useHybrid ? "Preparando el modo HT híbrido…" :
            (mode == 3 ? "Preparando el modo refinado…" : mode == 1 ? "Preparando el modo intermedio…" : "Preparando el modo fluido…")
        callback(preparingMessage, false)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                if useHybrid { try self.startWorker() }
                if self.fastWorker?.isRunning != true { try self.startFastWorker(seconds: windowDuration, refined: configuration.refine) }
                try self.startOutput(device: outputDevice)
                if #available(macOS 15.0, *) {
                    let tap = SpotifyProcessCapture()
                    try tap.start()
                    self.capture = tap
                    let includedProcesses = tap.includedProcesses()
                    FilterDiagnostics.shared.write("tap_started included_processes=\(includedProcesses) excluded=all_other_processes mute=CATapMuted sample_rate=48000 channels=2")
                } else {
                    throw BetaError.tapUnavailable
                }
                let includedProcesses = self.capture?.includedProcesses() ?? "unknown"
                let sources: String
                if includedProcesses.contains("Safari/WebKit(pid=") {
                    sources = includedProcesses.hasPrefix("Spotify") ? "Filtrando Spotify y Safari." : "Filtrando Safari."
                } else if includedProcesses.contains("Safari/WebKit candidates=") {
                    sources = "Filtrando Spotify. Veo procesos Safari/WebKit, pero Core Audio no ofrece ninguno como fuente de audio; Safari queda intacto y sin duplicarse."
                } else {
                    sources = "Filtrando Spotify. No veo procesos de audio de Safari/WebKit; Safari queda intacto y sin duplicarse."
                }
                let activeMessage = useHybrid ? "Modo HT activo. \(sources)" :
                    (mode == 3 ? "Modo refinado activo. \(sources)" : mode == 1 ? "Modo intermedio activo. \(sources)" :
                                 "Modo fluido activo. \(sources)")
                self.callback(activeMessage, true)
                if useHybrid { try self.processingLoop() } else { try self.processingFastLoop() }
            } catch {
                let wasStopped = self.shouldStop()
                self.stopResources()
                if !wasStopped {
                    FilterDiagnostics.shared.write("filter_stopped by_error=true message=\(error.localizedDescription)")
                    self.callback("El filtro se detuvo para proteger el audio: \(error.localizedDescription)", false)
                    return
                }
                self.callback("Detenido. Spotify vuelve a sonar normalmente.", false)
                return
            }
            self.stopResources()
            self.callback("Detenido. Spotify vuelve a sonar normalmente.", false)
        }
    }

    func stop() {
        FilterDiagnostics.shared.write("stop requested")
        controlLock.lock(); stopRequested = true; controlLock.unlock()
    }

    private func shouldStop() -> Bool {
        controlLock.lock(); defer { controlLock.unlock() }; return stopRequested
    }

    private func currentGains() -> [Float] {
        controlLock.lock(); defer { controlLock.unlock() }; return gains
    }

    private func startWorker() throws {
        guard let resources = Bundle.main.resourceURL else {
            throw BetaError.runtimeMissing("recursos de la aplicación")
        }
        let model = resources.appendingPathComponent("models/htdemucs-42M-v1.0-F16.gguf")
        let library = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/libstems.dylib")
        let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/htdemucs_sample_worker")
        guard FileManager.default.isExecutableFile(atPath: executable.path),
              FileManager.default.fileExists(atPath: model.path),
              FileManager.default.fileExists(atPath: library.path) else {
            throw BetaError.runtimeMissing("modelo HTDemucs o motor C++")
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = [model.path, library.path, "\(windowFrames)"]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        worker = process
        workerInput = input.fileHandleForWriting
        workerOutput = output.fileHandleForReading
        guard let workerOutput else { throw BetaError.modelWorker("No se abrió el canal del modelo.") }
        let loadStart = DispatchTime.now().uptimeNanoseconds
        var line = Data()
        while !shouldStop() {
            let byte = workerOutput.readData(ofLength: 1)
            guard !byte.isEmpty else { throw BetaError.modelWorker("HTDemucs terminó durante la carga.") }
            if byte[byte.startIndex] == 10 {
                let text = String(data: line, encoding: .utf8) ?? ""
                if text == "MODEL_READY" {
                    let ms = Int(Double(DispatchTime.now().uptimeNanoseconds - loadStart) / 1_000_000)
                    FilterDiagnostics.shared.write("htdemucs_ready load_ms=\(ms)")
                    return
                }
                line.removeAll(keepingCapacity: true)
            } else {
                line.append(byte)
            }
        }
        throw BetaError.modelWorker("Inicio cancelado.")
    }

    private func startFastWorker(seconds: Double, refined: Bool) throws {
        guard let resources = Bundle.main.resourceURL else {
            throw BetaError.runtimeMissing("recursos de la aplicación")
        }
        let runtime = WorkerRuntime(resources: resources)
        let python = runtime.python
        let script = resources.appendingPathComponent("separate_hybrid_xumx.py")
        let modelDir = resources.appendingPathComponent("models")
        guard FileManager.default.isExecutableFile(atPath: python.path),
              FileManager.default.fileExists(atPath: script.path),
              FileManager.default.fileExists(atPath: modelDir.appendingPathComponent("xumx_slicq_v2.onnx").path) else {
            throw BetaError.runtimeMissing("entorno local XUMX-SliCQ")
        }
        let process = Process()
        process.executableURL = python
        process.arguments = [script.path, "--model-dir", modelDir.path,
                             "--seconds", "\(seconds)", "--threads", "2", "--stream"] + (refined ? ["--refine"] : [])
        process.currentDirectoryURL = resources
        var environment = runtime.environment
        environment["OMP_NUM_THREADS"] = "2"
        environment["MKL_NUM_THREADS"] = "2"
        environment["OPENBLAS_NUM_THREADS"] = "1"
        process.environment = environment
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        fastWorker = process
        fastWorkerInput = input.fileHandleForWriting
        fastWorkerOutput = output.fileHandleForReading
        guard let fastWorkerOutput else { throw BetaError.modelWorker("No se abrió el canal XUMX-SliCQ.") }
        let loadStart = DispatchTime.now().uptimeNanoseconds
        var line = Data()
        while !shouldStop() {
            let byte = fastWorkerOutput.readData(ofLength: 1)
            guard !byte.isEmpty else { throw BetaError.modelWorker("XUMX-SliCQ terminó durante la carga.") }
            if byte[byte.startIndex] == 10 {
                let text = String(data: line, encoding: .utf8) ?? ""
                if text.hasPrefix("MODEL_READY\t") {
                    let ms = Int(Double(DispatchTime.now().uptimeNanoseconds - loadStart) / 1_000_000)
                    FilterDiagnostics.shared.write("xumx_ready load_ms=\(ms) details=\(text.replacingOccurrences(of: "\t", with: " "))")
                    return
                }
                line.removeAll(keepingCapacity: true)
            } else {
                line.append(byte)
            }
        }
        throw BetaError.modelWorker("Inicio cancelado.")
    }

    private func startOutput(device: UInt32) throws {
        let engine = AVAudioEngine()
        guard let audioUnit = engine.outputNode.audioUnit else { throw BetaError.outputDevice }
        var selectedDevice = device
        let status = AudioUnitSetProperty(audioUnit, kAudioOutputUnitProperty_CurrentDevice,
                                          kAudioUnitScope_Global, 0, &selectedDevice,
                                          UInt32(MemoryLayout<UInt32>.size))
        guard status == noErr else { throw BetaError.outputDevice }
        let player = AVAudioPlayerNode()
        engine.attach(player)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000,
                                   channels: 2, interleaved: false)!
        engine.connect(player, to: engine.mainMixerNode, format: format)
        try engine.start()
        clockLock.lock(); clockPlayer=player; clockLock.unlock()
        self.player = player
        self.audioEngine = engine
    }

    private func processingLoop() throws {
        guard let capture, let workerInput, let workerOutput, let fastWorkerInput, let fastWorkerOutput else { throw BetaError.aggregateUnavailable }
        let hqByteCount = windowFrames * 2 * MemoryLayout<Float>.size
        while !shouldStop() {
            let cycleStart = DispatchTime.now().uptimeNanoseconds
            while capture.availableFrames() < windowFrames && !shouldStop() {
                Thread.sleep(forTimeInterval: 0.01)
            }
            if shouldStop() { break }
            if capture.droppedFrames() > 0 { throw BetaError.modelWorker("La captura acumuló retraso; detuve el filtro para evitar audio entrecortado.") }

            let popped = window.withUnsafeMutableBufferPointer { buffer in
                capture.pop(into: buffer.baseAddress!, frames: windowFrames)
            }
            guard popped == windowFrames else { throw BetaError.invalidPCM }
            let current = currentGains()
            let gainData = current.map { $0.bitPattern.littleEndian }.withUnsafeBytes { Data($0) }
            let hqStart = guideFrame
            let gapStart = guideFrame + windowFrames
            guideFrame += cycleFrames
            let pcmData = window.withUnsafeBytes { Data($0) }

            let fastResult = FastCycleResult()
            let fastDone = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { fastDone.signal(); return }
                defer { fastDone.signal() }
                do {
                    let hqVoice = self.guide.active
                    try fastWorkerInput.write(contentsOf: self.frameHeader(self.windowFrames, voice:hqVoice))
                    try fastWorkerInput.write(contentsOf: gainData)
                    try fastWorkerInput.write(contentsOf: pcmData)
                    guard let fastHQData = self.readExactly(fastWorkerOutput, count: hqByteCount) else {
                        throw BetaError.invalidPCM
                    }
                    if hqVoice {
                        guard let bytes = self.readExactly(fastWorkerOutput, count:self.windowFrames * 4) else { throw BetaError.invalidPCM }
                        self.guide.submit(self.window, voice:bytes.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }, at:hqStart, count:self.windowFrames)
                    }
                    let fastHQ = fastHQData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                    guard fastHQ.count == self.windowFrames * 2, fastHQ.allSatisfy(\.isFinite) else {
                        throw BetaError.invalidPCM
                    }
                    while capture.availableFrames() < self.gapFrames && !self.shouldStop() {
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                    if self.shouldStop() { throw BetaError.modelWorker("Proceso detenido.") }
                    var gap = [Float](repeating: 0, count: self.gapFrames * 2)
                    let gapCount = gap.withUnsafeMutableBufferPointer { buffer in
                        capture.pop(into: buffer.baseAddress!, frames: self.gapFrames)
                    }
                    guard gapCount == self.gapFrames else { throw BetaError.invalidPCM }

                    let gapVoice = self.guide.active
                    try fastWorkerInput.write(contentsOf: self.frameHeader(self.gapFrames, voice:gapVoice))
                    try fastWorkerInput.write(contentsOf: gainData)
                    try fastWorkerInput.write(contentsOf: gap.withUnsafeBytes { Data($0) })
                    let gapByteCount = self.gapFrames * 2 * MemoryLayout<Float>.size
                    guard let gapData = self.readExactly(fastWorkerOutput, count: gapByteCount) else {
                        throw BetaError.invalidPCM
                    }
                    if gapVoice {
                        guard let bytes = self.readExactly(fastWorkerOutput, count:self.gapFrames * 4) else { throw BetaError.invalidPCM }
                        self.guide.submit(gap, voice:bytes.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }, at:gapStart, count:self.gapFrames)
                    }
                    let fastGap = gapData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                    guard fastGap.count == self.gapFrames * 2, fastGap.allSatisfy(\.isFinite) else {
                        throw BetaError.invalidPCM
                    }
                    fastResult.store(hq: fastHQ, gap: fastGap, error: nil)
                } catch {
                    fastResult.store(hq: nil, gap: nil, error: error.localizedDescription)
                }
            }

            try workerInput.write(contentsOf: gainData)
            try workerInput.write(contentsOf: pcmData)
            let hqData = readExactly(workerOutput, count: hqByteCount)
            fastDone.wait()
            if shouldStop() { break }
            guard let hqData else { throw BetaError.invalidPCM }
            let hqSamples = hqData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            guard hqSamples.count == windowFrames * 2, hqSamples.allSatisfy(\.isFinite) else { throw BetaError.invalidPCM }
            let (fastHQ, fastGap, fastError) = fastResult.read()
            if let fastError { throw BetaError.modelWorker(fastError) }
            guard let fastHQ, let fastGap else { throw BetaError.invalidPCM }

            let weight = currentBlend()
            var blendedHQ = [Float](repeating: 0, count: windowFrames * 2)
            for sample in blendedHQ.indices {
                let frame = sample / 2
                let fadeIn = min(1.0, Float(frame + 1) / Float(transitionFrames))
                let fadeOut = min(1.0, Float(windowFrames - frame) / Float(transitionFrames))
                let localWeight = weight * min(fadeIn, fadeOut)
                blendedHQ[sample] = fastHQ[sample] * (1 - localWeight) + hqSamples[sample] * localWeight
            }
            try scheduleCycle(blendedHQ, fastGap)
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - cycleStart) / 1_000_000
            FilterDiagnostics.shared.write("ht_cycle processing_ms=\(Int(elapsedMs)) capture_queue_ms=\(capture.availableFrames() / 48) dropped_frames=\(capture.droppedFrames())")
            if capture.droppedFrames() > 0 {
                throw BetaError.modelWorker("La Mac no alcanzó a procesar este ciclo a tiempo real.")
            }
        }
    }

    private func frameHeader(_ frames: Int, voice: Bool = false) -> Data {
        var count = (UInt32(frames) | (voice ? 0x80000000 : 0)).littleEndian
        return withUnsafeBytes(of: &count) { Data($0) }
    }

    private func processingFastLoop() throws {
        guard let capture, let fastWorkerInput, let fastWorkerOutput else { throw BetaError.aggregateUnavailable }
        var firstWindow = true
        let byteCount = windowFrames * 2 * MemoryLayout<Float>.size
        while !shouldStop() {
            let needed = firstWindow ? windowFrames : hopFrames
            while capture.availableFrames() < needed && !shouldStop() {
                Thread.sleep(forTimeInterval: 0.005)
            }
            if shouldStop() { break }
            let queuedAtStart = capture.availableFrames()
            if firstWindow {
                let popped = window.withUnsafeMutableBufferPointer { buffer in
                    capture.pop(into: buffer.baseAddress!, frames: windowFrames)
                }
                guard popped == windowFrames else { throw BetaError.invalidPCM }
                firstWindow = false
            } else {
                let retainedFrames = windowFrames - hopFrames
                let retainedSamples = retainedFrames * 2
                window.replaceSubrange(0..<retainedSamples,
                                       with: window[(hopFrames * 2)..<(windowFrames * 2)])
                guard window.count == windowFrames * 2 else { throw BetaError.invalidPCM }
                let popped = window.withUnsafeMutableBufferPointer { buffer in
                    capture.pop(into: buffer.baseAddress!.advanced(by: retainedSamples), frames: hopFrames)
                }
                guard popped == hopFrames else { throw BetaError.invalidPCM }
            }
            guard window.count == windowFrames * 2 else { throw BetaError.invalidPCM }
            let current = currentGains()
            let gainData = current.map { $0.bitPattern.littleEndian }.withUnsafeBytes { Data($0) }
            let inferenceStart = DispatchTime.now().uptimeNanoseconds
            let windowVoice = guide.active
            try fastWorkerInput.write(contentsOf: frameHeader(windowFrames, voice:windowVoice))
            try fastWorkerInput.write(contentsOf: gainData)
            try fastWorkerInput.write(contentsOf: window.withUnsafeBytes { Data($0) })
            guard let result = readExactly(fastWorkerOutput, count: byteCount) else { throw BetaError.invalidPCM }
            if windowVoice {
                guard let bytes = readExactly(fastWorkerOutput, count:windowFrames * 4) else { throw BetaError.invalidPCM }
                guide.submit(window, voice:bytes.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }, at:guideFrame, count:hopFrames)
            }
            let samples = result.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            guard samples.count == windowFrames * 2, samples.allSatisfy(\.isFinite) else { throw BetaError.invalidPCM }
            let inferenceMs = Double(DispatchTime.now().uptimeNanoseconds - inferenceStart) / 1_000_000
            var sumSquares = 0.0
            var peak: Float = 0
            for sample in samples {
                sumSquares += Double(sample * sample)
                peak = max(peak, abs(sample))
            }
            let rms = sqrt(sumSquares / Double(max(1, samples.count)))
            guideFrame += hopFrames
            try scheduleOverlap(samples)
            let windowRTF = inferenceMs / 1000.0 / (Double(windowFrames) / 48000.0)
            let newAudioRTF = inferenceMs / 1000.0 / (Double(hopFrames) / 48000.0)
            FilterDiagnostics.shared.write("xumx_block inference_ms=\(Int(inferenceMs)) window_rtf=\(String(format: "%.3f", windowRTF)) new_audio_rtf=\(String(format: "%.3f", newAudioRTF)) input_queue_ms=\(queuedAtStart / 48) queue_after_ms=\(capture.availableFrames() / 48) input_rms=\(String(format: "%.5f", rms)) peak=\(String(format: "%.5f", peak)) dropped_frames=\(capture.droppedFrames())")
            if capture.droppedFrames() > 0 {
                throw BetaError.modelWorker("Se perdió audio de Spotify; detuve el filtro y restauré su salida normal.")
            }
        }
    }

    private func readExactly(_ handle: FileHandle, count: Int) -> Data? {
        var data = Data(); data.reserveCapacity(count)
        while data.count < count && !shouldStop() {
            let part = handle.readData(ofLength: count - data.count)
            if part.isEmpty { return nil }
            data.append(part)
        }
        return data.count == count ? data : nil
    }

    private func queuePlayback(_ buffer: AVAudioPCMBuffer, minimumFrames: Int) {
        guard let player else { return }
        player.scheduleBuffer(buffer)
        queuedOutputFrames += Int(buffer.frameLength)
        if !playbackScheduled && queuedOutputFrames >= minimumFrames {
            playbackScheduled = true
            if guideLead > 0 && guideLead < 10 {
                player.play(at: AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: guideLead)))
            } else {
                player.play()
            }
            FilterDiagnostics.shared.write("playback_started queued_audio_ms=\(queuedOutputFrames / 48)")
        }
    }

    private func scheduleCycle(_ hqSamples: [Float], _ gapSamples: [Float]) throws {
        guard hqSamples.count == windowFrames * 2, gapSamples.count == gapFrames * 2 else {
            throw BetaError.invalidPCM
        }
        var samples = hqSamples
        samples.append(contentsOf: gapSamples)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000,
                                   channels: 2, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(cycleFrames))!
        buffer.frameLength = AVAudioFrameCount(cycleFrames)
        guard let channels = buffer.floatChannelData else { throw BetaError.outputDevice }
        for frame in 0..<cycleFrames {
            channels[0][frame] = samples[frame * 2]
            channels[1][frame] = samples[frame * 2 + 1]
        }
        queuePlayback(buffer, minimumFrames:cycleFrames)
    }

    private func scheduleOverlap(_ samples: [Float]) throws {
        var output = [Float](repeating: 0, count: hopFrames * 2)
        if firstAudio {
            output.replaceSubrange(0..<output.count, with: samples[0..<output.count])
            previousTail.replaceSubrange(0..<previousTail.count,
                                         with: samples[output.count..<(output.count * 2)])
            firstAudio = false
        } else {
            var correlation: Float = 0
            if hopFrames == 48000 {
                // Adjacent fluid XUMX windows estimate the same source interval.
                // Equal-power fades can add level when these estimates correlate.
                var crossProduct = 0.0
                var oldEnergy = 0.0
                var newEnergy = 0.0
                for sample in 0..<output.count {
                    let old = Double(previousTail[sample])
                    let new = Double(samples[sample])
                    crossProduct += old * new
                    oldEnergy += old * old
                    newEnergy += new * new
                }
                let denominator = sqrt(oldEnergy * newEnergy)
                let measuredCorrelation = denominator > 1e-12
                    ? Float(min(1.0, max(0.0, crossProduct / denominator))) : 0
                correlation = scheduledOutputBlocks == 1
                    ? measuredCorrelation
                    : (0.7 * smoothedOverlapCorrelation + 0.3 * measuredCorrelation)
                smoothedOverlapCorrelation = correlation
            }
            for frame in 0..<hopFrames {
                let phase = Float(frame) / Float(max(1, hopFrames - 1))
                let oldGain: Float
                let newGain: Float
                if hopFrames == 48000 {
                    let angle = Double(phase) * .pi / 2
                    let baseOld = cos(angle)
                    let baseNew = sin(angle)
                    let overlapPower = baseOld * baseOld + baseNew * baseNew
                        + 2.0 * Double(correlation) * baseOld * baseNew
                    let correction = 1.0 / sqrt(max(0.5, overlapPower))
                    oldGain = Float(baseOld * correction)
                    newGain = Float(baseNew * correction)
                } else {
                    oldGain = 1 - phase
                    newGain = phase
                }
                output[frame * 2] = previousTail[frame * 2] * oldGain + samples[frame * 2] * newGain
                output[frame * 2 + 1] = previousTail[frame * 2 + 1] * oldGain + samples[frame * 2 + 1] * newGain
            }
            if hopFrames == 48000 {
                FilterDiagnostics.shared.write("overlap_crossfade correlation=\(String(format: "%.3f", correlation))")
            }
            previousTail.replaceSubrange(0..<previousTail.count,
                                         with: samples[output.count..<(output.count * 2)])
        }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000,
                                   channels: 2, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(hopFrames))!
        buffer.frameLength = AVAudioFrameCount(hopFrames)
        guard let channels = buffer.floatChannelData else { throw BetaError.outputDevice }
        for frame in 0..<hopFrames {
            channels[0][frame] = output[frame * 2]
            channels[1][frame] = output[frame * 2 + 1]
        }
        var outputSumSquares = 0.0
        var outputPeak: Float = 0
        for sample in output {
            outputSumSquares += Double(sample * sample)
            outputPeak = max(outputPeak, abs(sample))
        }
        let outputRMS = sqrt(outputSumSquares / Double(max(1, output.count)))
        let baseFrames = hopFrames <= 48000 ? hopFrames : 2 * hopFrames
        queuePlayback(buffer, minimumFrames:guideLead >= 10 ? Int(guideLead * 48000) : baseFrames)
        scheduledOutputBlocks += 1
        if let lastOutputSchedule {
            let intervalMs = Date().timeIntervalSince(lastOutputSchedule) * 1000
            let expectedMs = Double(hopFrames) / 48.0
            let lateMs = max(0, intervalMs - expectedMs)
            FilterDiagnostics.shared.write("output_schedule interval_ms=\(Int(intervalMs)) late_ms=\(Int(lateMs)) total_blocks=\(scheduledOutputBlocks) rms=\(String(format: "%.5f", outputRMS)) peak=\(String(format: "%.5f", outputPeak))")
        } else {
            FilterDiagnostics.shared.write("output_schedule first_block rms=\(String(format: "%.5f", outputRMS)) peak=\(String(format: "%.5f", outputPeak))")
        }
        lastOutputSchedule = Date()

    }

    private func stopCaptureAndOutput() {
        clockLock.lock(); clockPlayer=nil; clockLock.unlock()
        capture?.stop(); capture = nil
        player?.stop(); player = nil
        audioEngine?.stop(); audioEngine = nil
    }

    private func stopResources() {
        resourceLock.lock(); defer { resourceLock.unlock() }
        stopCaptureAndOutput()
        if let worker {
            try? workerInput?.close()
            if worker.isRunning { worker.terminate() }
            workerInput = nil; workerOutput = nil
            self.worker = nil
        }
        if let fastWorker {
            try? fastWorkerInput?.close()
            if fastWorker.isRunning { fastWorker.terminate() }
            fastWorkerInput = nil; fastWorkerOutput = nil
            self.fastWorker = nil
        }
    }
}

private final class GuideScrollView: NSScrollView {
    var onManualScroll: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        if event.scrollingDeltaY != 0 { onManualScroll?() }
        super.scrollWheel(with:event)
    }
}

@available(macOS 15.0, *)
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var sessionActive = false
    private var quitting = false
    private var outputListener: AudioObjectPropertyListenerBlock?
    private var selectedOutputUID: String?
    private var activeOutputUID: String?
    private var deviceListAddress = AudioObjectPropertyAddress(
        mSelector:kAudioHardwarePropertyDevices,
        mScope:kAudioObjectPropertyScopeGlobal,
        mElement:kAudioObjectPropertyElementMain)
    private lazy var engine = SpotifyFilterEngine { [weak self] text, running in
        DispatchQueue.main.async { self?.updateStatus(text, running:running) }
    }

    private func updateStatus(_ text:String, running:Bool) {
        status.stringValue = text
        startButton.title = running ? "Detener" : "Iniciar filtro continuo"
        let preparing = text.hasPrefix("Preparando")
        if !running && !preparing {
            sessionActive = false
            activeOutputUID = nil
            engine.guide.configure(false, language:"es")
            loadDevices()
            if quitting { NSApp.reply(toApplicationShouldTerminate:true) }
        }
        startButton.isEnabled = !preparing && !quitting
        modePicker.isEnabled = !preparing && !running
        devicePicker.isEnabled = !sessionActive
        lead.isEnabled = guideSwitch.state == .off
    }
    private let status = NSTextField(labelWithString: "Elegí qué fuentes bajar y activá el filtro continuo.")
    private let startButton = NSButton(title: "Iniciar filtro continuo", target: nil, action: nil)
    private let guideSwitch = NSButton(checkboxWithTitle:"Letra y acordes", target:nil, action:nil)
    private let language = NSPopUpButton()
    private let guideText = NSTextView()
    private let scroll = GuideScrollView()
    private let lead = NSPopUpButton()
    private var guideAnticipation:Double { lead.indexOfSelectedItem == 5 ? 10 : Double(max(0,lead.indexOfSelectedItem)) }
    private var activeGuideAnticipation = 0.0
    private var follow = true
    private var archived = false
    private var lastRange:NSRange?
    @objc private func guideChanged() {
        lead.isEnabled = guideSwitch.state == .off
        archived=false
        follow=true
        engine.guide.configure(guideSwitch.state == .on && startButton.title == "Detener", language:language.indexOfSelectedItem == 1 ? "en-US" : "es-ES", extended:activeGuideAnticipation == 10)
    }
    @objc private func resumeGuide() { archived=false; follow=true; lastRange=nil; refreshGuide() }
    @objc private func history() {
        let panel=NSOpenPanel()
        panel.directoryURL=engine.guide.folder
        panel.allowedContentTypes=[.json]
        guard panel.runModal() == .OK, let url=panel.url else { return }
        do { guideText.string=try engine.guide.openChart(url); archived=true; guideText.scrollToBeginningOfDocument(nil) }
        catch { status.stringValue="No se pudo abrir la guía: "+error.localizedDescription }
    }
    private func refreshGuide() {
        guard !archived else { return }
        let (text,range)=engine.guide.display(engine.playbackSeconds())
        if guideText.string == text && range == lastRange { return }
        let viewport = scroll.contentView
        let oldOrigin = viewport.bounds.origin
        if guideText.string != text { guideText.string=text }
        guideText.textStorage?.removeAttribute(.backgroundColor,range:NSRange(location:0,length:(text as NSString).length))
        if let range {
            guideText.textStorage?.addAttribute(.backgroundColor,value:NSColor.selectedTextBackgroundColor,range:range)
            if follow, let layout = guideText.layoutManager, let container = guideText.textContainer {
                layout.ensureLayout(for: container)
                let height = layout.usedRect(for:container).maxY + 2 * guideText.textContainerInset.height
                guideText.setFrameSize(NSSize(width:viewport.bounds.width,height:max(viewport.bounds.height,height)))
                let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let line = layout.boundingRect(forGlyphRange: glyphs, in: container)
                viewport.scroll(to:NSPoint(x:0, y:max(0, line.midY + guideText.textContainerOrigin.y - viewport.bounds.height*0.38)))
                scroll.reflectScrolledClipView(viewport)
            }
        }
        if !follow {
            viewport.scroll(to:oldOrigin)
            scroll.reflectScrolledClipView(viewport)
        }
        lastRange=range
    }
    private let devicePicker = NSPopUpButton()
    private let modePicker = NSPopUpButton()
    private struct OutputDevice {
        let id: UInt32
        let name: String
        let uid: String
    }
    private var outputDevices: [OutputDevice] = []
    private var sliders: [NSSlider] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle:"Salir de Spotify Stem Filter", action:#selector(NSApplication.terminate(_:)), keyEquivalent:"q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        NSApp.mainMenu = menu
        buildWindow()
        loadDevices()
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.loadDevices()
            if let uid = self.activeOutputUID, !self.outputDevices.contains(where: { $0.uid == uid }) {
                self.startButton.isEnabled = false
                self.status.stringValue = "La salida se desconectó. Deteniendo el filtro…"
                self.engine.stop()
            }
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &deviceListAddress, .main, listener) == noErr {
            outputListener = listener
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard sessionActive else { return .terminateNow }
        quitting = true
        engine.stop()
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let outputListener {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &deviceListAddress, .main, outputListener)
        }
    }

    private func outputUID(_ id: UInt32) -> String? {
        var address = AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyDeviceUID,
            mScope:kAudioObjectPropertyScopeGlobal, mElement:kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue:value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    @objc private func outputChanged() {
        let index = devicePicker.indexOfSelectedItem
        if outputDevices.indices.contains(index) { selectedOutputUID = outputDevices[index].uid }
    }

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 745),
                          styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "Spotify Stem Filter 3.2.10 Beta"
        window.center()
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 22, right: 24)
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            root.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
            root.bottomAnchor.constraint(lessThanOrEqualTo: window.contentView!.bottomAnchor),
        ])
        let title = NSTextField(labelWithString: "Prueba de mezcla de separadores")
        title.font = .boldSystemFont(ofSize: 22)
        root.addArrangedSubview(title)
        let help = NSTextField(wrappingLabelWithString: "Fluido usa ventanas XUMX de 2 s, entrega cada 1 s y ajusta el fundido según la similitud entre ventanas para estabilizar el nivel. Intermedio usa ventanas de 4 s y entrega cada 2 s. Captura y silencia Spotify y procesos de Safari/WebKit; Ableton queda fuera.")
        help.maximumNumberOfLines = 4
        root.addArrangedSubview(help)
        devicePicker.target = self
        devicePicker.action = #selector(outputChanged)
        let deviceRow = NSStackView(views: [NSTextField(labelWithString: "Salida"), devicePicker])
        deviceRow.orientation = .horizontal
        deviceRow.spacing = 10
        root.addArrangedSubview(deviceRow)
        let modeLabel = NSTextField(labelWithString: "Modo")
        modeLabel.widthAnchor.constraint(equalToConstant: 82).isActive = true
        modePicker.addItems(withTitles: separationModes.map(\.title))
        modePicker.selectItem(at: 3)
        modePicker.target = self
        modePicker.action = #selector(modeChanged)
        let modeRow = NSStackView(views: [modeLabel, modePicker])
        modeRow.orientation = .horizontal
        modeRow.spacing = 8
        root.addArrangedSubview(modeRow)
        let names = ["Bajo", "Voz", "Otros", "Batería", "Mezcla v1.0 ↔ HTDemucs"]
        for (index, name) in names.enumerated() {
            let label = NSTextField(labelWithString: name)
            label.widthAnchor.constraint(equalToConstant: index == 4 ? 155 : 82).isActive = true
            let initialValue = index == 4 ? Double(separationModes[2].blend ?? 0) : 1.0
            let slider = NSSlider(value: initialValue, minValue: 0, maxValue: 1, target: self, action: #selector(gainChanged(_:)))
            slider.isContinuous = true
            slider.tag = index
            slider.numberOfTickMarks = 0
            slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
            sliders.append(slider)
            let value = NSTextField(labelWithString: index == 4 ? "25%" : "100%")
            value.widthAnchor.constraint(equalToConstant: 48).isActive = true
            let row = NSStackView(views: [label, slider, value])
            row.orientation = .horizontal
            row.spacing = 8
            root.addArrangedSubview(row)
        }
        sliders[4].isEnabled = false
        status.maximumNumberOfLines = 4
        status.lineBreakMode = .byWordWrapping
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        root.addArrangedSubview(status)
        startButton.target = self
        startButton.action = #selector(toggleFilter)
        startButton.bezelStyle = .rounded
        root.addArrangedSubview(startButton)
        language.addItems(withTitles:["Español","English"])
        for control in [guideSwitch as NSControl, language as NSControl] { control.target=self; control.action = #selector(guideChanged) }
        lead.addItems(withTitles:["Sin espera extra","Anticipo 1 s","Anticipo 2 s","Anticipo 3 s","Anticipo 4 s","Anticipo 10 s · análisis ampliado"])
        lead.selectItem(at:4)
        lead.toolTip="Desmarcá Letra y acordes para cambiar el anticipo del próximo inicio."
        lead.isEnabled = guideSwitch.state == .off
        root.addArrangedSubview(NSStackView(views:[guideSwitch,language,lead]))
        root.addArrangedSubview(NSStackView(views:[
            NSButton(title:"Guías guardadas…",target:self,action:#selector(history)),
            NSButton(title:"Volver al momento actual",target:self,action:#selector(resumeGuide))]))
        guideText.isEditable=false
        guideText.font = .monospacedSystemFont(ofSize:14,weight:.regular)
        guideText.isVerticallyResizable=true
        guideText.isHorizontallyResizable=false
        guideText.textContainer?.widthTracksTextView=true
        guideText.textContainer?.heightTracksTextView=false
        guideText.textContainerInset = NSSize(width:8,height:75)
        guideText.autoresizingMask=[.width]
        scroll.documentView=guideText
        scroll.hasVerticalScroller=true
        root.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo:root.widthAnchor,constant:-48).isActive=true
        scroll.heightAnchor.constraint(equalToConstant:150).isActive=true
        scroll.onManualScroll = { [weak self] in self?.follow=false }
        Timer.scheduledTimer(withTimeInterval:0.25,repeats:true) { [weak self] _ in self?.refreshGuide() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func loadDevices() {
        outputDevices.removeAll()
        devicePicker.removeAllItems()
        let count = outputDeviceCount()
        let defaultID = defaultOutputDeviceID()
        for index in 0..<count {
            let id = outputDeviceID(index)
            guard let uid = outputUID(id) else { continue }
            var nameBuffer = [CChar](repeating: 0, count: 256)
            _ = nameBuffer.withUnsafeMutableBufferPointer {
                outputDeviceName(id, $0.baseAddress, $0.count)
            }
            let name = String(cString: nameBuffer)
            outputDevices.append(OutputDevice(id: id, name: name, uid: uid))
            devicePicker.addItem(withTitle: id == defaultID ? "\(name) (actual)" : name)
        }
        if let remembered = outputDevices.firstIndex(where: { $0.uid == selectedOutputUID }) {
            devicePicker.selectItem(at:remembered)
        } else if let preferred = outputDevices.firstIndex(where: {
            $0.name.localizedCaseInsensitiveContains("Focusrite") ||
            $0.name.localizedCaseInsensitiveContains("Scarlett")
        }) { devicePicker.selectItem(at: preferred) }
        else if let defaultIndex = outputDevices.firstIndex(where: { $0.id == defaultID }) { devicePicker.selectItem(at: defaultIndex) }
        if outputDevices.isEmpty { status.stringValue = "macOS no encontró una salida de audio disponible." }
    }

    @objc private func gainChanged(_ sender: NSSlider) {
        let values = Array(sliders.prefix(4).map { Float($0.doubleValue) })
        engine.setGains(values)
        if sender.tag == 4 { engine.setBlend(Float(sender.doubleValue)) }
        if let row = sender.superview as? NSStackView, let value = row.views.last as? NSTextField {
            value.stringValue = "\(Int(sender.doubleValue * 100))%"
        }
    }

    @objc private func modeChanged() {
        let index = modePicker.indexOfSelectedItem
        if sliders.count > 4 {
            sliders[4].isEnabled = separationModes.indices.contains(index) && separationModes[index].gap != nil
        }
    }

    @objc private func toggleFilter() {
        if startButton.title == "Detener" {
            startButton.isEnabled = false
            engine.guide.configure(false, language:"es-ES")
            engine.stop()
            return
        }
        loadDevices()
        guard outputDevices.indices.contains(devicePicker.indexOfSelectedItem) else {
            status.stringValue = "Elegí una salida de audio disponible."
            return
        }
        outputChanged()
        activeOutputUID = selectedOutputUID
        sessionActive = true
        devicePicker.isEnabled = false
        startButton.isEnabled = false
        engine.setGains(Array(sliders.prefix(4).map { Float($0.doubleValue) }))
        if sliders.count > 4 { engine.setBlend(Float(sliders[4].doubleValue)) }
        archived=false; follow=true
        activeGuideAnticipation = guideSwitch.state == .on ? guideAnticipation : 0
        engine.guide.configure(guideSwitch.state == .on, language:language.indexOfSelectedItem == 1 ? "en":"es", extended:activeGuideAnticipation == 10)
        engine.start(outputDevice: outputDevices[devicePicker.indexOfSelectedItem].id,
                     mode: modePicker.indexOfSelectedItem, lead: activeGuideAnticipation)
    }
}

@available(macOS 15.0, *)
@main
struct SpotifyStemQualityBetaMain {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

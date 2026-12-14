import AppKit
import AVFoundation
import AudioToolbox
import Foundation

@_silgen_name("ts_tap_create") private func tapCreate() -> UnsafeMutableRawPointer?
@_silgen_name("ts_tap_start") private func tapStart(_ handle: UnsafeMutableRawPointer?, _ error: UnsafeMutablePointer<CChar>?, _ capacity: Int) -> Int32
@_silgen_name("ts_tap_stop") private func tapStop(_ handle: UnsafeMutableRawPointer?)
@_silgen_name("ts_tap_destroy") private func tapDestroy(_ handle: UnsafeMutableRawPointer?)
@_silgen_name("ts_tap_available") private func tapAvailable(_ handle: UnsafeMutableRawPointer?) -> Int
@_silgen_name("ts_tap_read") private func tapRead(_ handle: UnsafeMutableRawPointer?, _ output: UnsafeMutablePointer<Float>, _ frames: Int) -> Int
@_silgen_name("ts_tap_dropped") private func tapDropped(_ handle: UnsafeMutableRawPointer?) -> UInt64
@_silgen_name("ts_audio_output_device_count") private func outputDeviceCount() -> Int
@_silgen_name("ts_audio_output_device_id") private func outputDeviceID(_ index: Int) -> UInt32
@_silgen_name("ts_audio_output_device_name") private func outputDeviceName(_ id: UInt32, _ name: UnsafeMutablePointer<CChar>?, _ capacity: Int) -> Int32
@_silgen_name("ts_audio_default_output") private func defaultOutputDeviceID() -> UInt32

private enum BetaError: LocalizedError {
    case spotifyNotRunning
    case tapUnavailable
    case aggregateUnavailable
    case runtimeMissing(String)
    case modelWorker(String)
    case invalidPCM
    case outputDevice

    var errorDescription: String? {
        switch self {
        case .spotifyNotRunning: return "Abrí Spotify antes de iniciar el filtro."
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
        let result = error.withUnsafeMutableBufferPointer {
            tapStart(handle, $0.baseAddress, $0.count)
        }
        guard result == 0 else {
            let message = String(cString: error)
            throw BetaError.modelWorker(message.isEmpty ? "No se pudo iniciar la captura selectiva." : message)
        }
    }

    func stop() { tapStop(handle) }

    func availableFrames() -> Int { tapAvailable(handle) }
    func droppedFrames() -> UInt64 { tapDropped(handle) }

    func pop(into samples: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        tapRead(handle, samples, frames)
    }
}

private final class SpotifyFilterEngine {
    private let repo = ProcessInfo.processInfo.environment["TRACKSEPARATOR_ROOT"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Projects/TrackSeparator")
    private let controlLock = NSLock()
    private let resourceLock = NSRecursiveLock()
    private var gains: [Float] = [1, 1, 1, 1] // bass, vocals, other, drums
    private var stopRequested = false
    private var worker: Process?
    private var workerInput: FileHandle?
    private var workerOutput: FileHandle?
    private var capture: SpotifyProcessCapture?
    private var audioEngine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var firstAudio = true
    private var previousTail = [Float](repeating: 0, count: 48000 * 2)
    private var window = [Float](repeating: 0, count: 96000 * 2)
    private let windowFrames = 96000
    private let hopFrames = 48000
    private let callback: (String, Bool) -> Void

    init(status: @escaping (String, Bool) -> Void) { callback = status }

    func setGains(_ values: [Float]) {
        controlLock.lock(); gains = values.map { min(1, max(0, $0)) }; controlLock.unlock()
    }

    func start(outputDevice: UInt32) {
        controlLock.lock(); stopRequested = false; controlLock.unlock()
        callback("Cargando el separador xumx-SliCQ; Spotify sigue sonando normal…", false)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty else {
                    throw BetaError.spotifyNotRunning
                }
                try self.startWorker()
                try self.startOutput(device: outputDevice)
                if #available(macOS 15.0, *) {
                    let tap = SpotifyProcessCapture()
                    try tap.start()
                    self.capture = tap
                } else {
                    throw BetaError.tapUnavailable
                }
                self.callback("Capturando Spotify y filtrando en ventanas cortas. Presioná Detener para restaurar su audio.", true)
                try self.processingLoop()
            } catch {
                self.stopResources()
                if self.shouldStop() {
                    self.callback("Detenido. Spotify vuelve a sonar normalmente.", false)
                } else {
                    self.callback("No se pudo iniciar: \(error.localizedDescription)", false)
                }
            }
        }
    }

    func stop() {
        controlLock.lock(); stopRequested = true; controlLock.unlock()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.stopResources()
            self?.callback("Detenido. Spotify vuelve a sonar normalmente.", false)
        }
    }

    private func shouldStop() -> Bool {
        controlLock.lock(); defer { controlLock.unlock() }; return stopRequested
    }

    private func currentGains() -> [Float] {
        controlLock.lock(); defer { controlLock.unlock() }; return gains
    }

    private func startWorker() throws {
        let python = repo.appendingPathComponent("stemgenrt/.venv-benchmark/bin/python")
        let script = repo.appendingPathComponent("streaming-prototype/separate_captured_window.py")
        guard let resources = Bundle.main.resourceURL else {
            throw BetaError.runtimeMissing("recursos de la aplicación")
        }
        let modelDir = resources.appendingPathComponent("models")
        let model = modelDir.appendingPathComponent("xumx_slicq_v2.onnx")
        guard FileManager.default.isExecutableFile(atPath: python.path),
              FileManager.default.fileExists(atPath: script.path),
              FileManager.default.fileExists(atPath: model.path) else {
            throw BetaError.runtimeMissing("\(python.path) o modelo xumx-SliCQ")
        }
        let process = Process()
        process.executableURL = python
        process.arguments = [script.path, "--model-dir", modelDir.path,
                             "--seconds", "2.0", "--threads", "2", "--stream"]
        process.currentDirectoryURL = repo
        var environment = ProcessInfo.processInfo.environment
        environment["DYLD_FRAMEWORK_PATH"] = repo.appendingPathComponent("stemgenrt/.runtime").path
        environment["PYTHONHOME"] = repo.appendingPathComponent("stemgenrt/.runtime/Python.framework/Versions/3.12").path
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
        worker = process
        workerInput = input.fileHandleForWriting
        workerOutput = output.fileHandleForReading
        guard let workerOutput else { throw BetaError.modelWorker("No se abrió el canal de salida del modelo.") }
        var line = Data()
        while !shouldStop() {
            let byte = workerOutput.readData(ofLength: 1)
            guard !byte.isEmpty else { throw BetaError.modelWorker("El separador terminó durante la carga.") }
            if byte[byte.startIndex] == 10 {
                let text = String(data: line, encoding: .utf8) ?? ""
                if text.hasPrefix("MODEL_READY\t") { return }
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
        self.player = player
        self.audioEngine = engine
    }

    private func processingLoop() throws {
        guard let capture, let workerInput, let workerOutput else { throw BetaError.aggregateUnavailable }
        var firstWindow = true
        while !shouldStop() {
            let needed = firstWindow ? windowFrames : hopFrames
            while capture.availableFrames() < needed && !shouldStop() {
                Thread.sleep(forTimeInterval: 0.01)
            }
            if shouldStop() { break }
            if firstWindow {
                window.withUnsafeMutableBufferPointer { buffer in
                    _ = capture.pop(into: buffer.baseAddress!, frames: windowFrames)
                }
                firstWindow = false
            } else {
                window.replaceSubrange(0..<(hopFrames * 2), with: window[(hopFrames * 2)..<(windowFrames * 2)])
                window.withUnsafeMutableBufferPointer { buffer in
                    _ = capture.pop(into: buffer.baseAddress!.advanced(by: hopFrames * 2), frames: hopFrames)
                }
            }

            let current = currentGains()
            let littleEndianGains = current.map { $0.bitPattern.littleEndian }
            let gainData = littleEndianGains.withUnsafeBytes { Data($0) }
            try workerInput.write(contentsOf: gainData)
            let pcmData = window.withUnsafeBytes { Data($0) }
            try workerInput.write(contentsOf: pcmData)
            let expectedBytes = windowFrames * 2 * MemoryLayout<Float>.size
            guard let result = readExactly(workerOutput, count: expectedBytes) else { throw BetaError.invalidPCM }
            let samples = result.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            guard samples.count == windowFrames * 2, samples.allSatisfy(\.isFinite) else { throw BetaError.invalidPCM }
            try scheduleOverlap(samples)
            if capture.droppedFrames() > 0 {
                callback("La captura perdió audio; deteniendo y restaurando Spotify.", true)
                throw BetaError.modelWorker("El buffer de captura se llenó.")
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

    private func scheduleOverlap(_ samples: [Float]) throws {
        var output = [Float](repeating: 0, count: hopFrames * 2)
        if firstAudio {
            output.replaceSubrange(0..<output.count, with: samples[0..<output.count])
            previousTail.replaceSubrange(0..<previousTail.count,
                                         with: samples[output.count..<(output.count * 2)])
            firstAudio = false
        } else {
            for frame in 0..<hopFrames {
                let phase = Double(frame) / Double(max(1, hopFrames - 1)) * .pi / 2
                let oldGain = Float(cos(phase))
                let newGain = Float(sin(phase))
                output[frame * 2] = previousTail[frame * 2] * oldGain + samples[frame * 2] * newGain
                output[frame * 2 + 1] = previousTail[frame * 2 + 1] * oldGain + samples[frame * 2 + 1] * newGain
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
        player?.scheduleBuffer(buffer)
        if player?.isPlaying != true { player?.play() }
    }

    private func stopResources() {
        resourceLock.lock(); defer { resourceLock.unlock() }
        capture?.stop(); capture = nil
        player?.stop(); player = nil
        audioEngine?.stop(); audioEngine = nil
        if let worker {
            try? workerInput?.close()
            if worker.isRunning { worker.terminate() }
            workerInput = nil; workerOutput = nil
            self.worker = nil
        }
        firstAudio = true
    }
}

@available(macOS 15.0, *)
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private let engine = SpotifyFilterEngine { text, running in
        DispatchQueue.main.async {
            AppDelegate.shared?.status.stringValue = text
            AppDelegate.shared?.startButton.title = running ? "Detener" : "Iniciar filtro"
            AppDelegate.shared?.startButton.isEnabled = !text.hasPrefix("Cargando el separador")
        }
    }
    private static weak var shared: AppDelegate?
    private let status = NSTextField(labelWithString: "Spotify sigue sin cambios hasta que inicies el filtro.")
    private let startButton = NSButton(title: "Iniciar filtro", target: nil, action: nil)
    private let devicePicker = NSPopUpButton()
    private struct OutputDevice {
        let id: UInt32
        let name: String
    }
    private var outputDevices: [OutputDevice] = []
    private var sliders: [NSSlider] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        buildWindow()
        loadDevices()
    }

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 390),
                          styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "Spotify Stem Filter Beta"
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
        let title = NSTextField(labelWithString: "Filtro de Spotify")
        title.font = .boldSystemFont(ofSize: 22)
        root.addArrangedSubview(title)
        let help = NSTextField(wrappingLabelWithString: "La app filtra Spotify y reproduce el resultado por la salida elegida. Ableton y sus entradas quedan fuera del procesamiento.")
        help.maximumNumberOfLines = 2
        root.addArrangedSubview(help)
        let deviceRow = NSStackView(views: [NSTextField(labelWithString: "Salida"), devicePicker])
        deviceRow.orientation = .horizontal
        deviceRow.spacing = 10
        root.addArrangedSubview(deviceRow)
        let names = ["Bajo", "Voz", "Otros", "Batería"]
        for (index, name) in names.enumerated() {
            let label = NSTextField(labelWithString: name)
            label.widthAnchor.constraint(equalToConstant: 82).isActive = true
            let slider = NSSlider(value: 1, minValue: 0, maxValue: 1, target: self, action: #selector(gainChanged(_:)))
            slider.isContinuous = true
            slider.tag = index
            slider.numberOfTickMarks = 0
            slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
            sliders.append(slider)
            let value = NSTextField(labelWithString: "100%")
            value.widthAnchor.constraint(equalToConstant: 48).isActive = true
            let row = NSStackView(views: [label, slider, value])
            row.orientation = .horizontal
            row.spacing = 8
            root.addArrangedSubview(row)
        }
        status.maximumNumberOfLines = 3
        status.lineBreakMode = .byWordWrapping
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        root.addArrangedSubview(status)
        startButton.target = self
        startButton.action = #selector(toggleFilter)
        startButton.bezelStyle = .rounded
        root.addArrangedSubview(startButton)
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
            var nameBuffer = [CChar](repeating: 0, count: 256)
            _ = nameBuffer.withUnsafeMutableBufferPointer {
                outputDeviceName(id, $0.baseAddress, $0.count)
            }
            let name = String(cString: nameBuffer)
            outputDevices.append(OutputDevice(id: id, name: name))
            devicePicker.addItem(withTitle: id == defaultID ? "\(name) (actual)" : name)
        }
        if let preferred = outputDevices.firstIndex(where: {
            $0.name.localizedCaseInsensitiveContains("Focusrite") ||
            $0.name.localizedCaseInsensitiveContains("Scarlett")
        }) { devicePicker.selectItem(at: preferred) }
        else if let defaultIndex = outputDevices.firstIndex(where: { $0.id == defaultID }) { devicePicker.selectItem(at: defaultIndex) }
        if outputDevices.isEmpty { status.stringValue = "macOS no encontró una salida de audio disponible." }
    }

    @objc private func gainChanged(_ sender: NSSlider) {
        let values = sliders.map { Float($0.doubleValue) }
        engine.setGains(values)
        if let row = sender.superview as? NSStackView, let value = row.views.last as? NSTextField {
            value.stringValue = "\(Int(sender.doubleValue * 100))%"
        }
    }

    @objc private func toggleFilter() {
        if startButton.title == "Detener" {
            startButton.isEnabled = false
            engine.stop()
            return
        }
        guard outputDevices.indices.contains(devicePicker.indexOfSelectedItem) else {
            status.stringValue = "Elegí una salida de audio disponible."
            return
        }
        startButton.isEnabled = false
        engine.setGains(sliders.map { Float($0.doubleValue) })
        engine.start(outputDevice: outputDevices[devicePicker.indexOfSelectedItem].id)
    }
}

@available(macOS 15.0, *)
@main
struct SpotifyStemBetaMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

import SwiftUI
import ScreenCaptureKit
import CoreMedia
import AudioToolbox
import AVFoundation
import OSLog

private let trialLog = Logger(subsystem: "com.trackseparator.captureprobe", category: "AudioTrial")

@main
struct CaptureProbe: App {
    @State private var webTrial = false
    @StateObject private var probe = Probe()
    var body: some Scene {
        WindowGroup {
            ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("TRACK SEPARATOR").font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(Color.orange)
                Text("Audio del dispositivo").font(.largeTitle.bold())
                Text("Prueba 0.12 · iOS 27").foregroundStyle(.secondary)
                Button("Probar audio web en vivo") { webTrial = true }
                    .buttonStyle(.bordered)
                    .disabled(probe.active || probe.requesting || probe.monitoring)
                    .sheet(isPresented: $webTrial) {
                        NavigationStack {
                            WebAudioTrial()
                                .navigationTitle("Audio web")
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar { Button("Cerrar") { webTrial = false } }
                        }
                    }
                ProgressView(value: probe.level).tint(.orange)
                    .accessibilityLabel("Nivel de audio recibido")
                Text(probe.status).font(.callout)
                    .accessibilityIdentifier("captureStatus")
                Button(probe.active ? "Detener" : "Iniciar captura") {
                    probe.active ? probe.stop() : probe.start()
                }.buttonStyle(.borderedProminent).tint(.orange)
                    .foregroundStyle(.black)
                Picker("Modo", selection: $probe.mode) {
                    ForEach(Trial.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.menu).disabled(probe.monitoring || probe.requesting || probe.active && probe.mode == .bluetoothFirst)
                Text(probe.mode.help).font(.footnote)
                if !probe.routeReport.isEmpty {
                    Text(probe.routeReport).font(.caption.monospacedDigit()).textSelection(.enabled)
                    ShareLink(item: probe.routeReport + "\n" + probe.measurement) {
                        Label("Compartir diagnóstico", systemImage: "square.and.arrow.up")
                    }
                }
                if probe.mode.usesVoice || probe.mode.musicCopy {
                    Picker("Retardo agregado", selection: $probe.addDelay) {
                        Text("Mínimo").tag(false)
                        Text("Con eco").tag(true)
                    }.pickerStyle(.segmented).disabled(probe.monitoring)
                    Toggle("Reducir el centro estéreo", isOn: $probe.reduceCenter)
                        .disabled(probe.monitoring)
                    Text("Probá primero con volumen de copia en cero para oír el original residual. Después subilo y compará los dos retardos. El filtro reduce también otros sonidos centrados.")
                        .font(.footnote)
                    Slider(value: $probe.copyVolume, in: 0...1) {
                        Text("Volumen de la copia")
                    }
                    Text("Volumen de la copia · \(Int(probe.copyVolume * 100)) %")
                        .font(.caption)
                }
                Text(probe.measurement).font(.caption.monospacedDigit())
                if probe.mode != .bluetoothFirst {
                Button(probe.monitoring ? "Apagar copia de prueba" : (probe.mode.usesBluetooth || probe.mode == .stereoTest ? "Probar tono Bluetooth" : "Escuchar copia de prueba")) {
                    probe.toggleMonitor()
                }.buttonStyle(.bordered).disabled(!probe.captureReady || probe.requesting)
                }
                if !probe.monitorStatus.isEmpty {
                    Text(probe.monitorStatus).font(.callout)
                }
                Text("Mínimo conserva la latencia de captura y reproducción. Con eco agrega 0,7 s o 1,2 s con dos motores.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("Las pruebas duran 8 s, o 45 s si Bluetooth se activa antes de la captura. El medidor indica la captura, no el volumen del parlante. No se guarda audio ni video.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(24)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(white: 0.07)).preferredColorScheme(.dark)
        }
    }
}

private enum Trial: String, CaseIterable {
    case stereoTest = "Bluetooth musical · izquierda y derecha"
    case music = "Bluetooth musical · copia"
    case musicDuck = "Bluetooth musical · original atenuado"
    case normal = "Normal"
    case duck = "Atenuación estándar"
    case voice = "Atenuación máxima"
    case split = "Máxima · dos motores"
    case bluetooth = "Bluetooth · sin atenuación"
    case bluetoothFirst = "Bluetooth · ruta antes de captura"
    case bluetoothDuck = "Bluetooth · con atenuación"
    case exclusive = "Exclusiva"

    var usesBluetooth: Bool { self == .bluetooth || self == .bluetoothDuck || self == .bluetoothFirst }
    var musicCopy: Bool { self == .music || self == .musicDuck }
    var musical: Bool { musicCopy || self == .stereoTest }
    var usesVoice: Bool { self == .voice || self == .split }

    var help: String {
        switch self {
        case .stereoTest: return "Elegí Bluetooth en el Centro de control. El tono alterna izquierda y derecha cada segundo. Comprobá dónde suena el original."
        case .music, .musicDuck: return "Usa la salida musical del sistema durante 8 s. Probá la copia en cero y luego al 50 %. Si el perfil cambia a manos libres o mono se interrumpe la prueba."
        case .normal: return "Referencia con la música original y la copia."
        case .duck: return "iOS baja las otras apps temporalmente."
        case .voice: return "Requiere permiso de micrófono para el modo de voz. La entrada se silencia y no se mezcla. Puede cambiar la salida de audio."
        case .split: return "Usa un motor para atenuar el original y otro para reproducir la copia. Requiere permiso de micrófono."
        case .bluetoothFirst: return "Elegí este modo antes de iniciar captura. El tono debe empezar antes de elegir qué compartir."
        case .bluetooth, .bluetoothDuck: return "Conectá auriculares Bluetooth con micrófono. Escuchá dónde suenan el tono y la canción."
        case .exclusive: return "Puede pausar Spotify o YouTube. Si pasa, reanudá la música al terminar."
        }
    }
}

@MainActor
private final class Probe: NSObject, ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var level = 0.0
    @Published private(set) var status = "Sin captura"
    @Published private(set) var captureReady = false
    @Published private(set) var monitoring = false
    @Published private(set) var monitorStatus = ""
    @Published var addDelay = false
    @Published var reduceCenter = false
    @Published var copyVolume = 0.5 {
        didSet {
            guard monitoring, mode.usesVoice || mode.musicCopy, let meter else { return }
            let volume = 0.35 * Float(copyVolume)
            meter.queue.async { meter.setVolume(volume) }
        }
    }
    @Published var mode = Trial.stereoTest
    @Published var routeReport = ""
    @Published var requesting = false
    @Published var measurement = ""
    private var bluetoothPlayer: AVAudioPlayer?
    private var timeout: Timer?
    private var trialID = UUID()
    private var lastPeak = "—"
    private var baseline = "—"
    private let picker = SCContentSharingPicker.shared
    private var stream: SCStream?
    private var meter: Meter?
    private var timer: Timer?
    private var pickerRegistered = false

    func start() {
        guard !active else { return }
        measurement = ""
        routeReport = "Antes de capturar · " + routeDescription()
        if mode == .bluetoothFirst {
            beginTrial()
            guard monitoring else { return }
        }
        active = true
        status = "Esperando autorización de iOS…"
        var configuration = SCContentSharingPickerConfiguration()
        configuration.showsMicrophoneControl = false
        picker.defaultConfiguration = configuration
        picker.add(self)
        pickerRegistered = true
        picker.isActive = true
        picker.present()
    }

    func toggleMonitor() {
        guard meter != nil, captureReady else { return }
        if monitoring {
            stopMonitor()
            return
        }
        if mode.usesVoice {
            requesting = true
            let id = trialID
            AVAudioApplication.requestRecordPermission { [weak self] granted in
                Task { @MainActor in
                    guard let self, self.trialID == id else { return }
                    self.requesting = false
                    guard granted else {
                        self.monitorStatus = "Sin permiso de micrófono. Podés probar los otros modos."
                        return
                    }
                    self.beginTrial()
                }
            }
        } else { beginTrial() }
    }

    private func routeDescription() -> String {
        let session = AVAudioSession.sharedInstance()
        let ports = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ", ")
        return "\(ports) · \(session.outputNumberOfChannels) canales · \(Int(session.sampleRate)) Hz"
    }

    private func musicalRoute() -> Bool {
        let session = AVAudioSession.sharedInstance()
        let ports = session.currentRoute.outputs
        return ports.count == 1 && [.bluetoothA2DP, .bluetoothLE].contains(ports[0].portType)
            && session.outputNumberOfChannels == 2
    }

    private func beginTrial() {
        guard !monitoring, mode == .bluetoothFirst || captureReady else { return }
        let beforePlayback = routeDescription()
        baseline = lastPeak
        trialLog.notice("Start mode=\(self.mode.rawValue, privacy: .public) baseline=\(self.baseline, privacy: .public)")
        do {
            let session = AVAudioSession.sharedInstance()
            var requestedDucking = false
            switch mode {
            case .normal, .music, .stereoTest: try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            case .duck, .musicDuck: try session.setCategory(.playback, mode: .default, options: [.duckOthers])
            case .voice, .split: try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.mixWithOthers, .defaultToSpeaker])
            case .bluetooth, .bluetoothFirst:
                try session.setCategory(.multiRoute, mode: .dualRoute, options: [.allowBluetoothHFP, .mixWithOthers])
            case .bluetoothDuck:
                let options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP, .mixWithOthers]
                do {
                    try session.setCategory(.multiRoute, mode: .dualRoute, options: options.union(.duckOthers))
                    try session.setActive(true)
                    requestedDucking = true
                } catch {
                    trialLog.notice("Bluetooth dual route ducking rejected code=\((error as NSError).code)")
                    try session.setCategory(.multiRoute, mode: .dualRoute, options: options)
                }
            case .exclusive: try session.setCategory(.playback, mode: .default, options: [])
            }
            if !requestedDucking { try session.setActive(true) }
            monitoring = true
            routeReport = mode.rawValue + "\nCaptura · " + beforePlayback + "\nReproducción · " + routeDescription()
            if mode.musical && !musicalRoute() {
                stopMonitor()
                monitorStatus = "Se requiere una salida Bluetooth estéreo A2DP o LE. Revisá el Centro de control."
                return
            }
            let route = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
            trialLog.notice("Session active route=\(route, privacy: .public) rate=\(session.sampleRate)")
            let voice = mode.usesVoice
            let volume = (voice || mode.musicCopy) ? 0.35 * Float(copyVolume) : 0.65
            let split = mode == .split
            if mode == .stereoTest {
                try startStereoTest()
            } else if mode.usesBluetooth {
                try startBluetoothTone(session, requestedDucking: requestedDucking)
            } else if let meter {
                let continuous = voice || mode.musicCopy
                let delayed = !continuous || addDelay
                let filterCenter = continuous && reduceCenter
                try meter.queue.sync {
                    try meter.enableMonitor(voice: voice, continuous: continuous, split: split, volume: volume,
                                            delayed: delayed, reduceCenter: filterCenter)
                }
                monitorStatus = "Preparando copia…"
            }
            let id = trialID
            timeout = Timer.scheduledTimer(withTimeInterval: mode == .bluetoothFirst ? 45 : 8, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.trialID == id else { return }
                    if self.mode == .bluetoothFirst { self.stop("Prueba Bluetooth terminada") }
                    else { self.stopMonitor() }
                }
            }
        } catch {
            trialLog.error("Setup failed code=\((error as NSError).code) domain=\((error as NSError).domain, privacy: .public)")
            stopMonitor()
            monitorStatus = "No se pudo activar la salida: " + error.localizedDescription
        }
    }

    private var stereoEngine: AVAudioEngine?
    private var stereoPlayer: AVAudioPlayerNode?

    private func startStereoTest() throws {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let rate = 48000
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * 2))!
        buffer.frameLength = buffer.frameCapacity
        for frame in 0..<(rate * 2) {
            let tick = frame % rate
            let ramp = Double(max(0, min(480, tick, rate / 3 - tick))) / 480
            let tone = Float(0.08 * ramp * sin(2 * Double.pi * 550 * Double(tick) / Double(rate)))
            buffer.floatChannelData![0][frame] = frame < rate ? tone : 0
            buffer.floatChannelData![1][frame] = frame >= rate ? tone : 0
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        try engine.start()
        stereoEngine = engine
        stereoPlayer = player
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
        monitorStatus = "Tono alternado · primero izquierda, después derecha"
    }

    private func startBluetoothTone(_ session: AVAudioSession, requestedDucking: Bool) throws {
        let outputs = session.currentRoute.outputs
        guard let port = outputs.first(where: { [.bluetoothLE, .bluetoothHFP].contains($0.portType) }),
              let channel = port.channels?.first else {
            throw NSError(domain: "AudioTrial", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "iOS no expuso un canal Bluetooth compatible. Ruta: " +
                    outputs.map { $0.portType.rawValue }.joined(separator: ", ")
            ])
        }
        let rate = 24000
        var wav = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { wav.append(contentsOf: $0) }
        }
        let frames = rate
        wav.append(contentsOf: "RIFF".utf8)
        append(UInt32(36 + frames * 2))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(rate))
        append(UInt32(rate * 2))
        append(UInt16(2))
        append(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        append(UInt32(frames * 2))
        for frame in 0..<frames {
            let envelope = max(0, min(1, Double(min(frame, rate / 4 - frame)) / 240))
            let sample = sin(2 * Double.pi * 660 * Double(frame) / Double(rate))
            append(Int16(3276 * envelope * sample))
        }
        let player = try AVAudioPlayer(data: wav)
        player.channelAssignments = [channel]
        player.numberOfLoops = -1
        guard player.play() else {
            throw NSError(domain: "AudioTrial", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "El reproductor del tono Bluetooth no arrancó."
            ])
        }
        bluetoothPlayer = player
        if mode == .bluetooth || mode == .bluetoothFirst {
            monitorStatus = "Tono Bluetooth · mezcla sin atenuación"
        } else {
            monitorStatus = requestedDucking ? "Tono Bluetooth · atenuación solicitada" :
                "Tono Bluetooth · iOS rechazó la atenuación en esta ruta"
        }
        trialLog.notice("Bluetooth tone port=\(port.portType.rawValue, privacy: .public) channel=\(channel.channelNumber) duckRequested=\(requestedDucking)")
    }

    private func stopMonitor() {
        stereoPlayer?.stop()
        stereoEngine?.stop()
        stereoPlayer = nil
        stereoEngine = nil
        bluetoothPlayer?.stop()
        bluetoothPlayer = nil
        timeout?.invalidate()
        timeout = nil
        requesting = false
        trialID = UUID()
        if let meter { meter.queue.sync { meter.disableMonitor() } }
        if monitoring {
            trialLog.notice("Stop mode=\(self.mode.rawValue, privacy: .public)")
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
        monitoring = false
        monitorStatus = ""
    }

    func stop(_ reason: String = "Captura detenida") {
        stopMonitor()
        captureReady = false
        active = false
        timer?.invalidate()
        timer = nil
        if pickerRegistered {
            picker.remove(self)
            picker.isActive = false
            pickerRegistered = false
        }
        let oldStream = stream
        stream = nil
        meter = nil
        level = 0
        status = reason
        if let oldStream {
            Task { try? await oldStream.stopCapture() }
        }
    }

    private func accept(_ filter: SCContentFilter) async {
        guard active, stream == nil else { return }
        // Do not accept a capture if the picker returns a microphone-enabled filter.
        guard !filter.isMicrophoneEnabled else {
            stop("El micrófono debe quedar desactivado.")
            return
        }
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.width = 64
        configuration.height = 64
        let output = Meter()
        let capture = SCStream(filter: filter, configuration: configuration, delegate: self)
        stream = capture
        meter = output
        do {
            try capture.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            try capture.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue)
            try await capture.startCapture()
            guard stream === capture else {
                try? await capture.stopCapture()
                return
            }
            captureReady = true
            status = "Esperando muestras de audio…"
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        } catch {
            if stream === capture { stop("No se pudo iniciar la captura de iOS.") }
        }
    }

    private func refresh() {
        guard let meter else { return }
        let sample = meter.read()
        if monitoring && mode.musical && !musicalRoute() {
            routeReport += "\nCambio de salida · " + routeDescription()
            stopMonitor()
            monitorStatus = "Prueba detenida por cambio de salida."
            return
        }
        if monitoring && !mode.usesBluetooth && mode != .stereoTest { monitorStatus = sample.2 }
        lastPeak = sample.3 == 0 ? "sin bloques" : String(format: "%.1f dBFS", 20 * log10(max(0.000001, sample.0)))
        if monitoring {
            trialLog.notice("Capture blocks=\(sample.3) peak=\(self.lastPeak, privacy: .public) playback=\(sample.2, privacy: .public)")
            measurement = "\(mode.rawValue) · Pico previo \(baseline) · Ahora \(lastPeak)"
        }
        level = min(1, 3 * sample.0)
        status = sample.3 == 0 ? "Sin bloques de audio" : sample.1 ? "Audio detectado · " + lastPeak : "Sin señal audible · verificá la fuente"
    }
}

extension Probe: SCContentSharingPickerObserver, SCStreamDelegate {
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in await accept(filter) }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in if self.stream == nil { stop("Permiso cancelado") } }
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in stop("No se pudo abrir el selector de iOS.") }
    }
    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor in if self.stream === stream { stop("iOS terminó la captura.") } }
    }
}

private final class Meter: NSObject, SCStreamOutput {
    let queue = DispatchQueue(label: "trackseparator.capture.meter")
    private var peak = 0.0

    private var monitor: PlaybackMonitor?

    private var blocks = 0
    func setVolume(_ volume: Float) {
        monitor?.setVolume(volume)
    }

    func enableMonitor(voice: Bool, continuous: Bool, split: Bool, volume: Float, delayed: Bool, reduceCenter: Bool) throws {
        let output = PlaybackMonitor(queue: queue, continuous: continuous, split: split, volume: volume, delayed: delayed, reduceCenter: reduceCenter)
        if voice { try output.configureVoice(split: split) }
        monitor = output
    }

    func disableMonitor() {
        monitor?.shutdown()
        monitor = nil
    }

    func read() -> (Double, Bool, String, Int) {
        queue.sync {
            defer { peak = 0; blocks = 0 }
            return (peak, peak > 0.001, monitor?.status ?? "", blocks)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, let format = buffer.formatDescription,
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              description.mFormatID == kAudioFormatLinearPCM else { return }
        let isFloat = description.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let isSigned = description.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0
        _ = try? buffer.withAudioBufferList { list, _ in
            blocks += 1
            monitor?.submit(list, description: description, frames: buffer.numSamples)
            for entry in list {
                guard let bytes = entry.mData else { continue }
                let size = Int(entry.mDataByteSize)
                if isFloat && description.mBitsPerChannel == 32 {
                    for x in UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: Float.self), count: size / 4) where x.isFinite {
                        peak = max(peak, Double(abs(x)))
                    }
                } else if isSigned && description.mBitsPerChannel == 16 {
                    for x in UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: Int16.self), count: size / 2) {
                        peak = max(peak, abs(Double(x)) / 32768)
                    }
                }
            }
        }
    }
}


// All playback state is owned by the sample-handler queue.
private final class PlaybackMonitor {
    private let queue: DispatchQueue
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let delay = AVAudioUnitDelay()
    private var sampleRate = 0.0
    private var channelCount = 0
    private var queuedFrames = 0
    private var testFrame = 0
    private var generation = 0
    private(set) var status = "Esperando audio para la copia…"

    private let continuous: Bool
    private var attenuationEngine: AVAudioEngine?

    private let delayed: Bool
    private let reduceCenter: Bool

    init(queue: DispatchQueue, continuous: Bool, split: Bool, volume: Float,
         delayed: Bool, reduceCenter: Bool) {
        self.delayed = delayed
        self.reduceCenter = reduceCenter
        self.queue = queue
        self.continuous = continuous
        engine.attach(player)
        engine.attach(delay)
        delay.delayTime = split ? 1.2 : 0.7
        delay.feedback = 0
        delay.wetDryMix = 100
        setVolume(volume)
    }

    func setVolume(_ volume: Float) {
        player.volume = volume
    }

    func configureVoice(split: Bool) throws {
        let voiceEngine = split ? AVAudioEngine() : engine
        let input = voiceEngine.inputNode
        try input.setVoiceProcessingEnabled(true)
        input.isVoiceProcessingInputMuted = true
        input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .max)
        if split {
            let silence = AVAudioSourceNode { isSilence, _, _, buffers in
                isSilence.pointee = true
                for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
                    if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
                }
                return noErr
            }
            voiceEngine.attach(silence)
            voiceEngine.connect(silence, to: voiceEngine.mainMixerNode, format: nil)
            try voiceEngine.start()
            attenuationEngine = voiceEngine
            trialLog.notice("Separate attenuation engine started")
        }
    }

    func shutdown() {
        stop()
        attenuationEngine?.stop()
        attenuationEngine = nil
    }

    func stop() {
        generation += 1
        player.stop()
        engine.stop()
        engine.reset()
        queuedFrames = 0
        testFrame = 0
        sampleRate = 0
    }

    func submit(_ list: UnsafeMutableAudioBufferListPointer,
                description: AudioStreamBasicDescription, frames: Int) {
        let rate = description.mSampleRate
        let channels = Int(description.mChannelsPerFrame)
        guard rate > 0, frames > 0, frames <= Int(rate / 2), channels > 0 else { return }
        let float = description.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let signed = description.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0
        guard (float && description.mBitsPerChannel == 32) ||
              (signed && description.mBitsPerChannel == 16) else {
            status = "Formato de audio incompatible con la copia."
            return
        }
        let outputChannels = continuous ? min(2, channels) : 1
        let bytesPerSample = Int(description.mBitsPerChannel / 8)
        var sources: [(bytes: UnsafeMutableRawPointer, stride: Int, channel: Int)] = []
        for entry in list {
            let stride = Int(entry.mNumberChannels)
            guard let bytes = entry.mData, stride > 0,
                  Int(entry.mDataByteSize) >= frames * stride * bytesPerSample else { return }
            for channel in 0..<min(stride, outputChannels - sources.count) {
                sources.append((bytes, stride, channel))
            }
            if sources.count == outputChannels { break }
        }
        guard sources.count == outputChannels,
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(outputChannels)),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let output = buffer.floatChannelData else { return }
        if sampleRate != rate || channelCount != outputChannels || !engine.isRunning {
            stop()
            engine.disconnectNodeOutput(player)
            engine.disconnectNodeOutput(delay)
            if delayed {
                engine.connect(player, to: delay, format: format)
                engine.connect(delay, to: engine.mainMixerNode, format: format)
            } else {
                engine.connect(player, to: engine.mainMixerNode, format: format)
            }
            do {
                try engine.start()
                trialLog.notice("Playback engine started inputRate=\(rate) channels=\(outputChannels) routeRate=\(self.engine.outputNode.outputFormat(forBus: 0).sampleRate)")
                player.play()
                sampleRate = rate
                channelCount = outputChannels
            } catch {
                trialLog.error("Playback engine failed code=\((error as NSError).code) domain=\((error as NSError).domain, privacy: .public)")
                status = "No se pudo reproducir la copia: " + error.localizedDescription
                return
            }
        }
        guard queuedFrames + frames <= Int(rate / 2) else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        let pulse = max(1, Int(rate * 0.6))
        let fade = max(1, Int(rate * 0.02))
        var peak: Float = 0
        for frame in 0..<frames {
            let phase = (testFrame + frame) % (2 * pulse)
            let gain: Float = continuous ? 1 : phase < pulse ? min(1, Float(min(phase, pulse - phase)) / Float(fade)) : 0
            for (channel, source) in sources.enumerated() {
                let index = frame * source.stride + source.channel
                let value = float ? source.bytes.assumingMemoryBound(to: Float.self)[index] :
                    Float(source.bytes.assumingMemoryBound(to: Int16.self)[index]) / 32768
                let sample = value.isFinite ? value : 0
                peak = max(peak, abs(sample))
                output[channel][frame] = sample * gain
            }
            if reduceCenter && outputChannels == 2 {
                let center = (output[0][frame] + output[1][frame]) * 0.4
                output[0][frame] -= center
                output[1][frame] -= center
            }
        }
        testFrame = (testFrame + frames) % (2 * pulse)
        queuedFrames += frames
        let currentGeneration = generation
        player.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.queuedFrames -= frames
            }
        }
        if reduceCenter && outputChannels == 1 {
            status = "Entrada mono. La copia se escucha sin reducción del centro."
            return
        }
        status = peak > 0.001 ? (continuous ? "Copia continua activa" : "Copia activa · pulsos de prueba") : "Copia activa · sin señal en el canal de prueba"
    }
}

import SwiftUI
import ScreenCaptureKit
import CoreMedia
import AudioToolbox

@main
struct CaptureProbe: App {
    @StateObject private var probe = Probe()
    var body: some Scene {
        WindowGroup {
            VStack(alignment: .leading, spacing: 20) {
                Text("TRACK SEPARATOR").font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(Color.orange)
                Text("Audio del dispositivo").font(.largeTitle.bold())
                Text("Prueba de captura · iOS 27").foregroundStyle(.secondary)
                ProgressView(value: probe.level).tint(.orange)
                    .accessibilityLabel("Nivel de audio recibido")
                Text(probe.status).font(.callout)
                    .accessibilityIdentifier("captureStatus")
                Button(probe.active ? "Detener" : "Iniciar captura") {
                    probe.active ? probe.stop() : probe.start()
                }.buttonStyle(.borderedProminent).tint(.orange)
                    .foregroundStyle(.black)
                Text("Se usa el selector de pantalla de iOS. No guardamos video ni audio, no usamos el micrófono y no modificamos el sonido original.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(white: 0.07)).preferredColorScheme(.dark)
        }
    }
}

@MainActor
private final class Probe: NSObject, ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var level = 0.0
    @Published private(set) var status = "Sin captura"
    private let picker = SCContentSharingPicker.shared
    private var stream: SCStream?
    private var meter: Meter?
    private var timer: Timer?
    private var pickerRegistered = false

    func start() {
        guard !active else { return }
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

    func stop(_ reason: String = "Captura detenida") {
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
        level = sample.0
        status = sample.1 ? "Audio detectado" : "Sin señal audible · verificá la fuente"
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

    func read() -> (Double, Bool) {
        queue.sync {
            defer { peak = 0 }
            return (min(1, 3 * peak), peak > 0.001)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, let format = buffer.formatDescription,
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              description.mFormatID == kAudioFormatLinearPCM else { return }
        let isFloat = description.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let isSigned = description.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0
        _ = try? buffer.withAudioBufferList { list, _ in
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

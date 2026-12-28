import AppKit
import AVFoundation
import ShazamKit

private final class GuideShazam: NSObject, SHSessionDelegate {
    let resultURL: URL
    private let session = SHSession()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!

    init(folder: URL) {
        resultURL = folder.appendingPathComponent(".shazam-\(UUID().uuidString).json")
        super.init()
        session.delegate = self
    }

    func submit(_ samples: [Float], count: Int) {
        guard FileManager.default.fileExists(atPath: resultURL.path + ".needed"),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let mono = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        for i in 0..<count { mono[i] = samples[i * 2] }
        session.matchStreamingBuffer(buffer, at: nil)
    }

    func session(_ session: SHSession, didFind match: SHMatch) {
        guard let item = match.mediaItems.first, let title = item.title, let artist = item.artist else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: [
            "title": title, "artist": artist, "time": Date().timeIntervalSince1970
        ]) else { return }
        try? data.write(to: resultURL, options: .atomic)
    }

    func session(_ session: SHSession, didNotFindMatchFor signature: SHSignature, error: Error?) {}

    deinit {
        try? FileManager.default.removeItem(at: resultURL)
        try? FileManager.default.removeItem(atPath: resultURL.path + ".needed")
    }
}

struct WorkerRuntime {
    let python: URL
    let environment: [String: String]
    let guideCache: URL

    init(resources: URL) {
        let bundle = Bundle.main.bundleURL
        let frameworks = bundle.appendingPathComponent("Contents/Frameworks")
        let localRoot = ProcessInfo.processInfo.environment["TRACKSEPARATOR_ROOT"]
            .map { URL(fileURLWithPath: $0) } ??
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Projects/TrackSeparator")
        let bundledHome = frameworks.appendingPathComponent("Python.framework/Versions/3.12")
        let bundledPython = bundledHome.appendingPathComponent("bin/python3.12")
        let portable = FileManager.default.isExecutableFile(atPath: bundledPython.path)
        let localFrameworks = localRoot.appendingPathComponent("stemgenrt/.runtime")
        let pythonHome = portable ? bundledHome : localFrameworks.appendingPathComponent("Python.framework/Versions/3.12")
        python = portable ? bundledPython : localRoot.appendingPathComponent("stemgenrt/.venv-benchmark/bin/python")
        guideCache = (portable ? resources : localRoot.appendingPathComponent("streaming-prototype/models"))
            .appendingPathComponent("guide-cache")

        var env = ProcessInfo.processInfo.environment
        env["PYTHONHOME"] = pythonHome.path
        env["DYLD_FRAMEWORK_PATH"] = (portable ? frameworks : localFrameworks).path
        env["PYTHONPATH"] = portable ? resources.path + ":" + resources.appendingPathComponent("python-packages").path : resources.path
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["PYTHONNOUSERSITE"] = "1"
        environment = env
    }
}

private struct Mark: Codable {
    let time: Double
    let text: String
}

private struct Chart: Codable {
    var chords: [Mark] = []
    var words: [Mark] = []

    var coverage: [[Double]] = []
    var songs: [SongSpan]?
    var lyricLineStarts: [Double]?

    struct SongSpan: Codable {
        let start: Double
        let end: Double
        let title: String
        let songTime: Double?
    }

    func song(at seconds: Double) -> SongSpan? {
        songs?.last(where: { $0.start <= seconds && seconds < $0.end })
    }

    func timeLabel(at seconds: Double) -> String {
        if let song = song(at: seconds) {
            guard let offset = song.songTime else { return "--:--" }
            let time = Int(max(0, offset + seconds - song.start))
            return String(format: "%02d:%02d", time / 60, time % 60)
        }
        let time = Int(max(0, seconds))
        return String(format: "%02d:%02d", time / 60, time % 60)
    }

    func render(at seconds: Double) -> (String, NSRange?) {
        var starts = Set(lyricLineStarts ?? [])
        for mark in words + chords { starts.insert(floor(mark.time / 4) * 4) }
        for span in coverage where span.count == 2 && span[1] > span[0] {
            for row in Int(span[0]/4)...Int(span[1].nextDown/4) { starts.insert(Double(row) * 4) }
        }
        let boundaries = starts.sorted()
        var rows = [Double: [Mark]](), wordRow = 0
        for word in words {
            while wordRow + 1 < boundaries.count && boundaries[wordRow + 1] <= word.time { wordRow += 1 }
            if wordRow < boundaries.count { rows[boundaries[wordRow], default: []].append(word) }
        }
        let playingAnalyzedAudio = coverage.contains { $0.count == 2 && $0[0] <= seconds && seconds < $0[1] }
        var text = "", focus: NSRange?
        var chordIndex = 0
        for (row, start) in boundaries.enumerated() {
            let end = row + 1 < boundaries.count ? boundaries[row + 1] : start + 4
            let clock = timeLabel(at: start) + "  "
            var upper = clock, lower = String(repeating:" ", count:clock.count)
            var cells = rows[start] ?? []
            while chordIndex < chords.count && chords[chordIndex].time < start { chordIndex += 1 }
            let before = chordIndex
            while chordIndex < chords.count && chords[chordIndex].time < end {
                let chord = chords[chordIndex]
                if !cells.contains(where:{ $0.time == chord.time }) { cells.append(Mark(time:chord.time,text:"")) }
                chordIndex += 1
            }
            if cells.isEmpty { cells.append(Mark(time:start,text:"")) }
            var activeWord:NSRange?
            var index = max(0,before-1), last = ""
            for cell in cells.sorted(by:{ $0.time < $1.time }) {
                while index+1 < chords.count && chords[index+1].time <= cell.time { index += 1 }
                let label = index < chords.count && chords[index].time <= cell.time ? chords[index].text : ""
                let top = label == last ? "" : label
                let width = max(top.count,cell.text.count)+1
                upper += top + String(repeating:" ",count:width-top.count)
                if !cell.text.isEmpty && cell.time <= seconds {
                    activeWord=NSRange(location:(lower as NSString).length,length:(cell.text as NSString).length)
                }
                lower += cell.text + String(repeating:" ",count:width-cell.text.count)
                last = label
            }
            let row = upper+"\n"+lower+"\n\n"
            if playingAnalyzedAudio && seconds >= start && seconds < end {
                if let word=activeWord {
                    focus=NSRange(location:(text as NSString).length+(upper as NSString).length+1+word.location,length:word.length)
                } else { focus=NSRange(location:(text as NSString).length,length:(upper as NSString).length) }
            }
            text += row
        }
        return (text,focus)
    }
}

private final class GuideSession {
    let queue = DispatchQueue(label:"guide.feed",qos:.utility)
    let slots = DispatchSemaphore(value:6)
    let input = Pipe(), output = Pipe(), process = Process()
    var chart = Chart()
    var message = "Preparando letra y acordes…"
    var detectedTitle = ""
    var revision = 0
    let url: URL
    private var shazam: GuideShazam?

    init(language:String, folder:URL, extended:Bool, reference:URL?, catalog:Bool) throws {
        url = folder.appendingPathComponent("Guía "+ISO8601DateFormatter().string(from:Date()).replacingOccurrences(of:":",with:"-")+" "+UUID().uuidString.prefix(4)+".json")
        let resources = Bundle.main.resourceURL!
        let runtime = WorkerRuntime(resources: resources)
        process.executableURL = runtime.python
        process.arguments = [resources.appendingPathComponent("guide_worker.py").path,language] + (extended ? ["extended"] : [])
        var env = runtime.environment
        env["TRACKSEPARATOR_CAPTURE_CLOCK"] = "1"
        if catalog && env["TRACKSEPARATOR_LYRICS_URL"] == nil {
            env["TRACKSEPARATOR_LYRICS_URL"] = "https://lrclib.net/api/search"
        }
        let enabled = (catalog || env["TRACKSEPARATOR_SHAZAM"] == "1") && env["TRACKSEPARATOR_LYRICS_URL"] != nil
        let recognition = enabled && reference == nil ? GuideShazam(folder: folder) : nil
        shazam = recognition
        if let recognition { env["TRACKSEPARATOR_SHAZAM_RESULT"] = recognition.resultURL.path }
        env["XDG_CACHE_HOME"] = runtime.guideCache.path
        if let reference { env["TRACKSEPARATOR_REFERENCE_LRC"] = reference.path }
        for key in ["OMP_NUM_THREADS","OPENBLAS_NUM_THREADS","VECLIB_MAXIMUM_THREADS"] { env[key]="1" }
        process.environment=env
        process.standardInput=input
        process.standardOutput=output
        process.qualityOfService = .utility
        try process.run()
        DispatchQueue.global(qos:.utility).async { self.readResults() }
    }

    private func readResults() {
        var pending=Data()
        let reader=output.fileHandleForReading
        while true {
            let data=reader.availableData
            if data.isEmpty { break }
            pending.append(data)
            while let end=pending.firstIndex(of:10) {
                let line=pending.prefix(upTo:end)
                if let event=(try? JSONSerialization.jsonObject(with:line)) as? [String:Any] {
                    DispatchQueue.main.async { self.apply(event) }
                }
                pending.removeSubrange(...end)
            }
        }
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            DispatchQueue.main.async { if !self.message.hasPrefix("Error") { self.message="El analizador local se cerró. Revisá el registro de la app."; self.revision += 1 } }
        }
    }

    private func apply(_ event:[String:Any]) {
        revision += 1
        if event.keys.contains("detected_track") {
            detectedTitle = (event["detected_track"] as? [String] ?? []).joined(separator: " — ")
            return
        }
        if let error=event["error"] as? String { message="Error de análisis: "+error; return }
        guard let start=event["start"] as? Double, let end=event["end"] as? Double else { return }
        guard end > start, start >= (chart.coverage.last?.last ?? 0) else { return }
        if let track = event["track"] as? [String], track.count == 2 {
            if chart.songs == nil { chart.songs = [] }
            chart.songs?.append(Chart.SongSpan(start: start, end: end, title: track.joined(separator: " — "),
                                               songTime: event["song_time"] as? Double))
        }
        if let index=chart.coverage.indices.last, start <= chart.coverage[index][1] {
            chart.coverage[index][1]=max(end,chart.coverage[index][1])
        } else { chart.coverage.append([start,end]) }
        func marks(_ key:String)->[Mark] {
            ((event[key] as? [[Any]]) ?? []).compactMap { pair in
                guard pair.count==2, let t=pair[0] as? Double, let s=pair[1] as? String else { return nil }
                return Mark(time:t,text:s)
            }
        }
        let incomingWords = marks("words")
        chart.words += incomingWords
        if event["lyric_lines"] as? Bool == true {
            if chart.lyricLineStarts == nil { chart.lyricLineStarts = [] }
            chart.lyricLineStarts?.append(contentsOf: incomingWords.map(\.time))
        }
        for mark in marks("chords") where chart.chords.last?.text != mark.text { chart.chords.append(mark) }
        message=event["source"] as? String ?? ""
        do { try JSONEncoder().encode(chart).write(to:url,options:.atomic) }
        catch { message="No se pudo guardar la guía: "+error.localizedDescription }
    }

    func submit(_ pcm:[Float], _ voice:[Float], _ frame:Int, _ count:Int, _ captureEpoch:Double) {
        guard slots.wait(timeout:.now()) == .success else {
            DispatchQueue.main.async { self.message="Guía parcial: el análisis quedó atrás."; self.revision += 1 }
            return
        }
        queue.async {
            defer { self.slots.signal() }
            guard self.process.isRunning else { return }
            var start = UInt64(frame).littleEndian, size=UInt32(count).littleEndian
            var block=Data(bytes:&start,count:8)
            block.append(Data(bytes:&size,count:4))
            var epoch = captureEpoch.bitPattern.littleEndian
            block.append(Data(bytes:&epoch,count:8))
            var samples=[Float](repeating:0,count:count*2)
            for i in 0..<count { samples[2*i]=(pcm[2*i]+pcm[2*i+1])*0.5; samples[2*i+1]=voice[i] }
            self.shazam?.submit(samples, count: count)
            samples.withUnsafeBytes { block.append(contentsOf:$0) }
            try? self.input.fileHandleForWriting.write(contentsOf:block)
        }
    }
    func finish() { queue.async { try? self.input.fileHandleForWriting.close() } }
}

final class SongGuide {
    private let lock=NSLock()
    private var session:GuideSession?, previous:GuideSession?
    private var captureEpoch: Double = 0
    private var notice=""
    var folder:URL { FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("TrackSeparator/Guías") }
    var active:Bool { lock.lock(); defer { lock.unlock() }; return session != nil }
    func configure(_ on:Bool,language:String, extended:Bool = false, reference:URL? = nil,
                   catalog:Bool = false) {
        lock.lock(); let old=session; session=nil; lock.unlock()
        if let old { previous=old; old.finish() }
        notice=""
        if on {
            do {
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                let next=try GuideSession(language:language.hasPrefix("en") ? "en":"es",folder:folder, extended:extended, reference:reference, catalog:catalog)
                lock.lock(); session=next; lock.unlock()
            } catch { notice=error.localizedDescription }
        }
    }
    func submit(_ pcm:[Float],voice:[Float],at frame:Int,count:Int) {
        lock.lock(); let current=session; let epoch=captureEpoch; lock.unlock()
        current?.submit(pcm,voice,frame,count,epoch)
    }
    func markCaptureStart() {
        lock.lock()
        captureEpoch = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
        lock.unlock()
    }
    func heading(at seconds: Double) -> String {
        guard let current = session ?? previous else { return "" }
        if let song = current.chart.song(at: seconds) {
            return song.title + "  ·  " + current.chart.timeLabel(at: seconds)
        }
        return current.detectedTitle
    }
    func display(_ seconds:Double)->(String,NSRange?) {
        guard let current=session ?? previous else { return (notice,nil) }
        let (text,range)=current.chart.render(at:seconds)
        return (text+(notice.isEmpty ? current.message:notice),range)
    }
    func openChart(_ url:URL)throws->String { try JSONDecoder().decode(Chart.self,from:Data(contentsOf:url)).render(at:-1).0 }
}

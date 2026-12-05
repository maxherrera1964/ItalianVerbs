// speak-helper — used by render-audio.sh to speak many pieces with one voice
// without reloading the voice for every piece (which is what starting `say`
// once per piece does).
//
//   speak-helper "Paola (Enhanced)" < jobs
//
// Each line of jobs is "<text file><TAB><output .aiff>". The text may hold the
// same embedded commands `say` understands ([[slnc 500]], [[rate -40]] …).
// For every job it prints "ok<TAB><output>" or "fail<TAB><output>"; a job that
// fails leaves no file, and render-audio.sh redoes it with `say`.
// Exits 2 if the voice isn't installed.
//
// render-audio.sh compiles this itself (swiftc -O) and checks its output
// against `say` before using it; you never need to run it by hand.

import AppKit

final class Speaker: NSObject, NSSpeechSynthesizerDelegate {
    private let synth: NSSpeechSynthesizer
    private var done = false
    private var finished = false

    init?(voiceName: String) {
        guard let id = Speaker.findVoice(voiceName),
              let s = NSSpeechSynthesizer(voice: id) else { return nil }
        synth = s
        super.init()
        synth.delegate = self
    }

    // `say -v '?'` lists names like "Paola (Enhanced)". Match that name
    // exactly first; otherwise the base name ("Paola") with the quality
    // ("enhanced", "premium") found in the voice identifier.
    static func findVoice(_ name: String) -> NSSpeechSynthesizer.VoiceName? {
        let voices = NSSpeechSynthesizer.availableVoices
        func voiceName(_ v: NSSpeechSynthesizer.VoiceName) -> String {
            (NSSpeechSynthesizer.attributes(forVoice: v)[.name] as? String) ?? ""
        }
        if let v = voices.first(where: { voiceName($0) == name }) { return v }
        if name.hasSuffix(")"), let open = name.range(of: " (", options: .backwards) {
            let base = String(name[..<open.lowerBound])
            let quality = name[open.upperBound..<name.index(before: name.endIndex)].lowercased()
            if let v = voices.first(where: {
                voiceName($0) == base && $0.rawValue.lowercased().contains(quality)
            }) { return v }
        }
        return nil
    }

    func speechSynthesizer(_ sender: NSSpeechSynthesizer, didFinishSpeaking finishedSpeaking: Bool) {
        finished = finishedSpeaking
        done = true
    }

    func speak(_ text: String, to url: URL) -> Bool {
        done = false
        finished = false
        try? FileManager.default.removeItem(at: url)
        guard synth.startSpeaking(text, to: url) else { return false }
        // Generous time limit so one stuck piece can't hang the whole run.
        let limit = Date().addingTimeInterval(max(90, Double(text.count) / 2))
        while !done && Date() < limit {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        if !done {
            synth.stopSpeaking()
            try? FileManager.default.removeItem(at: url)
            return false
        }
        return finished
    }
}

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(code)
}

let args = CommandLine.arguments
guard args.count == 2 else {
    fail("usage: speak-helper <voice>   (jobs on stdin: textfile<TAB>output.aiff)", code: 64)
}
guard let speaker = Speaker(voiceName: args[1]) else {
    fail("speak-helper: voice not found: \(args[1])", code: 2)
}

while let line = readLine() {
    let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
    guard parts.count >= 2 else { continue }
    let textPath = String(parts[0])
    let outPath = String(parts[1])
    var ok = false
    if let text = try? String(contentsOfFile: textPath, encoding: .utf8) {
        ok = speaker.speak(text, to: URL(fileURLWithPath: outPath))
    }
    print((ok ? "ok\t" : "fail\t") + outPath)
    fflush(stdout)
}

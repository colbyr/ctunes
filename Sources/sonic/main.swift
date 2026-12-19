import Foundation
import SonicKit

// swift run -c release sonic [--profile krumhansl|temperley|shaath] <file>...
//
// One JSON object per line: the file, the seconds the analysis took, and the
// features (or the error). Files are analysed in parallel, printed in order.

var arguments = Array(CommandLine.arguments.dropFirst())
var profile = KeyProfile.krumhansl
if let flag = arguments.firstIndex(of: "--profile"), flag + 1 < arguments.count {
    guard let named = KeyProfile(rawValue: arguments[flag + 1]) else {
        FileHandle.standardError.write(Data("unknown profile \(arguments[flag + 1])\n".utf8))
        exit(2)
    }
    profile = named
    arguments.removeSubrange(flag...(flag + 1))
}
guard !arguments.isEmpty else {
    FileHandle.standardError.write(Data("usage: sonic [--profile name] <file>...\n".utf8))
    exit(2)
}

struct Line: Encodable {
    var file: String
    var seconds: Double
    var features: TrackFeatures?
    var error: String?
}

let files = arguments
let chosen = profile
let lines = await withTaskGroup(of: (Int, Line).self) { group in
    var results = [Line?](repeating: nil, count: files.count)
    var next = 0
    let width = max(1, ProcessInfo.processInfo.activeProcessorCount - 2)
    func add(_ index: Int) {
        let path = files[index]
        group.addTask {
            let began = Date()
            do {
                let features = try SonicAnalyzer.analyze(URL(fileURLWithPath: path), profile: chosen)
                return (index, Line(file: path, seconds: Date().timeIntervalSince(began), features: features))
            } catch {
                return (index, Line(file: path, seconds: Date().timeIntervalSince(began), error: "\(error)"))
            }
        }
    }
    while next < min(width, files.count) {
        add(next)
        next += 1
    }
    for await (index, line) in group {
        results[index] = line
        if next < files.count {
            add(next)
            next += 1
        }
    }
    return results.compactMap { $0 }
}

let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
for line in lines {
    print(String(decoding: try encoder.encode(line), as: UTF8.self))
}

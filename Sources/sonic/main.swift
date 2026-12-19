import Foundation
import SonicKit

// swift run -c release sonic <file>...
// swift run -c release sonic tags <file>...
//
// One JSON object per line: the file, the seconds the analysis took, and the
// features (or the error). Files are analysed in parallel, printed in order.
// `tags` prints Apple's sound classifier's labels for each file instead.

let files = Array(CommandLine.arguments.dropFirst())
guard !files.isEmpty else {
    FileHandle.standardError.write(Data("usage: sonic [tags] <file>...\n".utf8))
    exit(2)
}

if files[0] == "tags" {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    for path in files.dropFirst() {
        do {
            let tags = try SoundTags.classify(URL(fileURLWithPath: path))
            print(String(decoding: try encoder.encode(tags), as: UTF8.self))
        } catch {
            FileHandle.standardError.write(Data("\(path): \(error)\n".utf8))
        }
    }
    exit(0)
}

struct Line: Encodable {
    var file: String
    var seconds: Double
    var features: TrackFeatures?
    var error: String?
}

let lines = await withTaskGroup(of: (Int, Line).self) { group in
    var results = [Line?](repeating: nil, count: files.count)
    var next = 0
    let width = max(1, ProcessInfo.processInfo.activeProcessorCount - 2)
    func add(_ index: Int) {
        let path = files[index]
        group.addTask {
            let began = Date()
            do {
                let features = try SonicAnalyzer.analyze(URL(fileURLWithPath: path))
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

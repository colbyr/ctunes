import Foundation
import SoundAnalysis

/// What Apple's built-in sound classifier hears in a file, for judging
/// whether its instrument labels are worth storing (step 4 of
/// notes/sonic-analysis.md). Not part of SonicKit until they are.
struct SoundTags: Encodable {
    struct Tag: Encodable {
        var label: String
        /// Mean confidence over every window of the file.
        var mean: Double
        /// Share of windows where the label was over 0.5.
        var present: Double
    }

    var file: String
    var seconds: Double
    var windows: Int
    var tags: [Tag]

    static func classify(_ url: URL, overlap: Double = 0) throws -> SoundTags {
        let began = Date()
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.overlapFactor = overlap
        let observer = Observer()
        let analyzer = try SNAudioFileAnalyzer(url: url)
        try analyzer.add(request, withObserver: observer)
        analyzer.analyze()
        let windows = max(observer.windows, 1)
        let tags = observer.sums
            .map { label, sum in
                Tag(label: label, mean: sum / Double(windows),
                    present: Double(observer.hits[label] ?? 0) / Double(windows))
            }
            .filter { $0.mean >= 0.03 }
            .sorted { $0.mean > $1.mean }
        return SoundTags(
            file: url.path, seconds: Date().timeIntervalSince(began), windows: observer.windows, tags: tags
        )
    }

    private final class Observer: NSObject, SNResultsObserving {
        var windows = 0
        var sums: [String: Double] = [:]
        var hits: [String: Int] = [:]

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            windows += 1
            for classification in result.classifications where classification.confidence > 0.01 {
                sums[classification.identifier, default: 0] += classification.confidence
                if classification.confidence > 0.5 { hits[classification.identifier, default: 0] += 1 }
            }
        }
    }
}

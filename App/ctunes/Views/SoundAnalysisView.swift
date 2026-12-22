import Charts
import PlexKit
import SonicKit
import SwiftUI

/// Settings → Sound Analysis: how much of the open library has been
/// read, what the readings look like together, and where the app shows
/// them (`SonicLibrary`, `notes/sonic-analysis.md`). The open library's
/// tracks and no other's, the counts of what is waiting included.
///
/// It answers two questions in order. How far along is it, and is it
/// working: the Storage page's card, with the library for a whole. What
/// did it find: tempo, key, and how tracks start and end, each as one
/// takeaway over one small picture, with no explaining under it.
///
/// A color a section (the accent for how far along, then
/// `Color.analysisTempo`, `analysisKey` and `analysisShape`): one color
/// throughout read as drab. Within a section the color is full where
/// the tracks are, or for a hard edge, and fainter for what is fewer,
/// gentler or still to come.
struct SoundAnalysisList: View {
    let model: AppModel
    @State private var confirmingReset = false

    private var sonic: SonicLibrary { model.sonic }
    private static func mid(_ color: Color) -> Color { color.opacity(0.62) }
    private static func soft(_ color: Color) -> Color { color.opacity(0.32) }

    var body: some View {
        let overview = sonic.overview(server: model.library?.serverIdentifier, albums: model.downloads.albums)
        ScrollViewReader { proxy in
            List {
                coverageSection(overview)
                if overview.analysed == 0 {
                    if overview.waiting == 0, !overview.working { emptySection }
                } else {
                    if let middle = overview.tempoMiddle { tempoSection(overview, middle: middle) }
                    if let top = overview.topKeys.first { keySection(overview, top: top) }
                    shapeSection(overview)
                }
                if !sonic.features.isEmpty { resetSection }
            }
            .settingsBackground()
            .listSectionSpacing(.compact)
            .task {
                #if DEBUG
                // A section's name here (`tempo`, `key`, `shape`),
                // not an offset: a grouped list in a sheet doesn't
                // follow a `ScrollPosition`.
                if let section = ProcessInfo.processInfo.environment["CTUNES_DEV_SCROLL"] {
                    try? await Task.sleep(for: .seconds(1))
                    proxy.scrollTo(section, anchor: UnitPoint(x: 0.5, y: 0.08))
                }
                #endif
            }
        }
        .navigationTitle("Sound Analysis")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Reset sound analysis?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset Sound Analysis", role: .destructive) {
                Task { await sonic.reset() }
            }
        } message: {
            Text("This forgets the analysis of every library, on this device and your others. Tracks are analyzed again as they play. Your library isn't affected.")
        }
    }

    // MARK: - How far along

    /// The Storage page's card with the library as the whole: what has
    /// been read, what has a file and is waiting its turn, and the rest
    /// of the bar for tracks this device has never held. Where Storage
    /// has a legend this has one line, and only while there is work: a
    /// legend of one entry said the count twice.
    private func coverageSection(_ overview: SonicOverview) -> some View {
        let whole = Double(max(overview.total, overview.analysed + overview.waiting, 1))
        return Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Tracks Analyzed")
                        .font(.title2.weight(.semibold))
                    Spacer()
                    Text(overview.total > 0
                        ? "\(overview.analysed.formatted()) of \(overview.total.formatted())"
                        : DownloadText.count(overview.analysed, "track"))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                SegmentBar(height: 22, segments: [
                    (.accentText, Double(overview.analysed) / whole),
                    (Self.soft(.accentText), Double(overview.waiting) / whole),
                ])
                .accessibilityLabel("\(overview.analysed) of \(overview.total) tracks analyzed")
                status(overview)
            }
            .padding(.vertical, 6)
        } footer: {
            Text("Tracks are analyzed as they are played or downloaded.")
        }
    }

    /// What the analyser is doing with this library's tracks, under the
    /// bar whose soft stretch is what it has left of them. Nothing while
    /// it is busy with another library's.
    @ViewBuilder private func status(_ overview: SonicOverview) -> some View {
        let waiting = "\(overview.waiting.formatted()) waiting"
        switch sonic.activity {
        case .working where overview.working || overview.waiting > 0:
            statusLine("waveform", tint: .accentText, overview.waiting > 0 ? "Analyzing · \(waiting)" : "Analyzing")
                .symbolEffect(.variableColor.iterative)
        case .parked(.lowPower) where overview.waiting > 0:
            statusLine("battery.25percent", tint: .secondary, "Paused in Low Power Mode · \(waiting)")
                .foregroundStyle(.secondary)
        case .parked(.heat) where overview.waiting > 0:
            statusLine("thermometer.medium", tint: .secondary, "Paused while this device cools · \(waiting)")
                .foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    /// A stack, not a `Label`: in a list row a label's icon takes the
    /// row's icon column and the text stood off from the bar's edge.
    private func statusLine(_ symbol: String, tint: Color, _ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
            Text(text)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    private var emptySection: some View {
        Section {
            Text("Nothing in this library has been analyzed yet. Play an album or download one.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - What it found

    /// Half the library's tracks sit between the two quartiles, which is
    /// the one figure worth reading; the histogram shows it as the full
    /// solid bars with the tails soft either side.
    private func tempoSection(_ overview: SonicOverview, middle: ClosedRange<Int>) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Takeaway(title: "\(middle.lowerBound)–\(middle.upperBound) BPM")
                TempoChart(bins: overview.tempoBins, middle: middle, color: .analysisTempo, soft: Self.soft(.analysisTempo))
            }
            .padding(.vertical, 6)
            .id("tempo")
        } header: {
            Text("Tempo")
        }
    }

    private func keySection(_ overview: SonicOverview, top: MusicalKey) -> some View {
        let others = overview.topKeys.dropFirst().map(\.name)
        let detail = others.isEmpty
            ? "The most common key"
            : "The most common key, followed by \(others.joined(separator: " and "))"
        return Section {
            VStack(alignment: .leading, spacing: 12) {
                Takeaway(title: top.name.capitalizedFirst, detail: detail)
                KeyCircle(major: overview.major, minor: overview.minor)
                    .frame(maxWidth: .infinity)
            }
            .padding(.vertical, 6)
            .id("key")
        } header: {
            Text("Key")
        }
    }

    /// The harder the edge the fuller the color: straight in and a cold
    /// stop at full, a ring-out between, a build and a fade faint.
    private func shapeSection(_ overview: SonicOverview) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 18) {
                ShapeBar(title: "Starts", parts: [
                    ("Straight In", .analysisShape, overview.starts[.cold] ?? 0),
                    ("Builds In", Self.soft(.analysisShape), overview.starts[.gradual] ?? 0),
                ])
                ShapeBar(title: "Ends", parts: [
                    ("Stops Cold", .analysisShape, overview.ends[.cold] ?? 0),
                    ("Rings Out", Self.mid(.analysisShape), overview.ends[.ringOut] ?? 0),
                    ("Fades Out", Self.soft(.analysisShape), overview.ends[.fade] ?? 0),
                ])
            }
            .padding(.vertical, 6)
            .id("shape")
        } header: {
            Text("Starts and Endings")
        }
    }

    private var resetSection: some View {
        Section {
            Button(role: .destructive) {
                confirmingReset = true
            } label: {
                Label("Reset Sound Analysis", systemImage: "arrow.counterclockwise")
            }
            .foregroundStyle(.red)
        }
    }
}

/// A section's one finding, over its picture: the figure, then what the
/// figure is where it doesn't say so itself.
private struct Takeaway: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.title3.weight(.semibold))
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Fractions of a whole as one rounded bar, the rest of it empty: the
/// Storage bar's drawing, for counts.
private struct SegmentBar: View {
    let height: CGFloat
    let segments: [(Color, Double)]

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 1.5) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    // Anything at all shows at least a sliver.
                    let width = segment.1 > 0 ? max(geometry.size.width * segment.1, 3) : 0
                    if width > 0 {
                        Rectangle().fill(segment.0).frame(width: width)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: height)
        .background(Color.ink.opacity(0.08))
        .clipShape(.rect(cornerRadius: height > 16 ? 6 : 4))
    }
}

private struct LegendItem: View {
    let color: Color
    let label: String
    let value: String

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(label)
                .font(.subheadline)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// How a library's tracks start, or end: a thin bar of the kinds with
/// each one's share under it.
private struct ShapeBar: View {
    let title: String
    let parts: [(label: String, color: Color, count: Int)]

    var body: some View {
        let total = max(parts.reduce(0) { $0 + $1.count }, 1)
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            SegmentBar(height: 12, segments: parts.map { ($0.color, Double($0.count) / Double(total)) })
                .accessibilityHidden(true)
            WrappingHStack(spacing: 16, rowSpacing: 6) {
                ForEach(parts, id: \.label) { part in
                    LegendItem(
                        color: part.color, label: part.label,
                        value: (Double(part.count) / Double(total)).formatted(.percent.precision(.fractionLength(0)))
                    )
                }
            }
        }
    }
}

/// Tracks per 10 BPM. The bars that hold the middle half are the full
/// color and the tails soft, so the range in the takeaway is the shape
/// the eye lands on. No count axis: the shape is the point.
private struct TempoChart: View {
    let bins: [Int]
    let middle: ClosedRange<Int>
    let color: Color
    let soft: Color

    private struct Bar: Identifiable {
        let id: Int
        let low: Double
        let high: Double
        let count: Int
        let inMiddle: Bool
    }

    private var bars: [Bar] {
        bins.enumerated().map { index, count in
            let low = SonicOverview.tempoFloor + index * SonicOverview.tempoStep
            let high = low + SonicOverview.tempoStep
            return Bar(
                id: index, low: Double(low) + 0.8, high: Double(high) - 0.8, count: count,
                inMiddle: low < middle.upperBound && high > middle.lowerBound
            )
        }
    }

    private var domain: ClosedRange<Double> {
        let floor = Double(SonicOverview.tempoFloor)
        return floor...(floor + Double(bins.count * SonicOverview.tempoStep))
    }

    var body: some View {
        Chart(bars) { bar in
            RectangleMark(
                xStart: .value("BPM", bar.low),
                xEnd: .value("BPM", bar.high),
                yStart: .value("Tracks", 0),
                yEnd: .value("Tracks", bar.count)
            )
            .foregroundStyle(bar.inMiddle ? color : soft)
            .clipShape(.rect(topLeadingRadius: 3, topTrailingRadius: 3))
        }
        .chartXScale(domain: domain)
        .chartXAxis {
            AxisMarks(values: [60, 90, 120, 150, 180]) {
                AxisValueLabel()
            }
        }
        .chartYAxis(.hidden)
        .frame(height: 104)
        .accessibilityLabel("Tracks by tempo, most between \(middle.lowerBound) and \(middle.upperBound) beats per minute")
    }
}

/// The circle of fifths, each key lit by how many tracks are in it:
/// major keys round the outside, each one's relative minor inside it.
/// Keys that share notes sit together, so a library that lives in a few
/// related keys reads as one lit arc.
///
/// A fixed size, not the row's width: a row whose height follows its
/// width recurses in a `List` during a live resize on the Mac.
private struct KeyCircle: View {
    /// Tracks per key, by the tonic's pitch class.
    let major: [Int]
    let minor: [Int]

    private static let diameter: CGFloat = 236
    /// The outer ring, the inner ring, and the gap between any two
    /// wedges: one width everywhere, between the rings and between
    /// neighbours on a ring from its inner edge to its outer. A gap of so
    /// many degrees was a wedge itself, three times as wide at the rim
    /// as by the centre.
    private static let outer: ClosedRange<CGFloat> = 79...118
    private static let inner: ClosedRange<CGFloat> = 42...76
    private static let gap: CGFloat = 3

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let peak = Double(max(major.max() ?? 0, minor.max() ?? 0, 1))
        // Where a wedge is full enough to need the other ink: the color
        // is dark by day and bright by night, so it turns sooner at night.
        let turn = colorScheme == .dark ? 0.5 : 0.85
        Canvas { context, size in
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            for position in 0..<12 {
                // Clockwise from the top by fifths: C, G, D, A…
                let tonic = (position * 7) % 12
                let relative = (tonic + 9) % 12
                let angle = Angle.degrees(Double(position) * 30 - 90)
                draw(MusicalKey(tonic: tonic, mode: .major), level: Double(major[tonic]) / peak, turn: turn,
                     ring: Self.outer, at: angle, centre: centre, font: .subheadline.weight(.semibold), in: &context)
                draw(MusicalKey(tonic: relative, mode: .minor), level: Double(minor[relative]) / peak, turn: turn,
                     ring: Self.inner, at: angle, centre: centre, font: .caption.weight(.medium), in: &context)
            }
        }
        .frame(width: Self.diameter, height: Self.diameter)
        // The wedges don't grow with the type.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement()
        .accessibilityLabel(spoken)
    }

    /// A key's wedge, lit in proportion to its tracks against the
    /// commonest key's: a square root evened ten keys out into one tint
    /// and the commonest no longer stood out.
    private func draw(
        _ key: MusicalKey, level: Double, turn: Double, ring: ClosedRange<CGFloat>, at angle: Angle,
        centre: CGPoint, font: Font, in context: inout GraphicsContext
    ) {
        // Half the gap off each side, as an angle at each radius, so the
        // wedge's sides run parallel to its neighbours'.
        func inset(_ radius: CGFloat) -> Angle { .radians(asin(Self.gap / 2 / radius)) }
        let start = angle - .degrees(15), end = angle + .degrees(15)
        let (rim, hub) = (ring.upperBound, ring.lowerBound)
        var wedge = Path()
        wedge.addArc(center: centre, radius: rim, startAngle: start + inset(rim), endAngle: end - inset(rim), clockwise: false)
        wedge.addArc(center: centre, radius: hub, startAngle: end - inset(hub), endAngle: start + inset(hub), clockwise: true)
        wedge.closeSubpath()
        context.fill(wedge, with: .color(level == 0 ? Color.ink.opacity(0.06) : Color.analysisKey.opacity(0.1 + 0.9 * level)))

        let radius = (ring.lowerBound + ring.upperBound) / 2
        let point = CGPoint(x: centre.x + radius * cos(angle.radians), y: centre.y + radius * sin(angle.radians))
        // The page's own text on a faint wedge, fainter still on an
        // empty one; the pill's ink on one full enough to carry it.
        let ink: Color = level > turn ? .pillInk : .primary.opacity(level == 0 ? 0.35 : 0.85)
        let name = key.name.split(separator: " ").first.map(String.init) ?? ""
        context.draw(Text(key.mode == .major ? name : name + "m").font(font).foregroundStyle(ink), at: point)
    }

    private var spoken: String {
        let keys = (0..<12).flatMap { tonic in
            [(MusicalKey(tonic: tonic, mode: .major), major[tonic]), (MusicalKey(tonic: tonic, mode: .minor), minor[tonic])]
        }
        let top = keys.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(5)
        return "Tracks by key: " + top.map { "\($0.0.name) \($0.1)" }.joined(separator: ", ")
    }
}

private extension String {
    /// "G major" as a heading; the rest of the name stays as it is.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

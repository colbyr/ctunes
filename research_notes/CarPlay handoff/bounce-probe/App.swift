import AVFoundation
import NowPlaying
import SwiftUI
import os

// A desk probe for one question: when an app holds two Now Playing
// sessions and makes the other one its primary, what does mediaremoted do?
// It plays silence so the app is the system's now-playing client, then
// runs a fixed schedule and logs each step under category `Probe`.

let log = Logger(subsystem: "com.example.bounceprobe", category: "Probe")

@MainActor
final class Face: MediaSessionRepresentable {
    nonisolated let id: String
    init(id: String) { self.id = id }

    var content: (any MediaContentRepresentable)? {
        MusicContent(
            id: "song-1",
            songTitle: "Probe Song",
            artistName: "Probe Artist",
            albumName: "Probe Album",
            type: .audio,
            duration: MediaDuration.finite(300),
            artwork: nil
        )
    }

    var playbackSnapshot: MediaPlaybackSnapshot? {
        MediaPlaybackSnapshot(state: .playing(rate: 1), elapsedTime: 10, timestamp: .now)
    }

    var commands: [MediaCommand] {
        [
            MediaCommand.play { [id] in log.notice("command play on \(id, privacy: .public)") },
            MediaCommand.pause { [id] in log.notice("command pause on \(id, privacy: .public)") },
        ]
    }
}

@MainActor
final class Probe {
    static let shared = Probe()
    private var audio: AVAudioPlayer?
    private var first: MediaSession<Face>?
    private var second: MediaSession<Face>?

    func run() {
        Task {
            startSilence()
            try? await Task.sleep(for: .seconds(3))

            first = MediaSession(Face(id: "player"))
            log.notice("step 1: first session created")
            await ask(first, "first")
            try? await Task.sleep(for: .seconds(4))

            second = MediaSession(Face(id: "mirror"))
            log.notice("step 2: second session created, not asked for")
            try? await Task.sleep(for: .seconds(4))

            log.notice("step 3: bounce, waiting for the first to stop reading primary")
            await bounce()
            try? await Task.sleep(for: .seconds(4))

            log.notice("step 4: the same bounce again")
            await bounce()
            try? await Task.sleep(for: .seconds(4))

            log.notice("step 5: bounce with a fixed 50ms between the asks, no flag read")
            await ask(second, "second")
            try? await Task.sleep(for: .milliseconds(50))
            await ask(first, "first")
            try? await Task.sleep(for: .seconds(4))

            log.notice("step 6: bounce through a throwaway third session made for it")
            var third: MediaSession<Face>? = MediaSession(Face(id: "spare"))
            await ask(third, "third")
            let made = ContinuousClock.now
            while first?.isApplicationPrimary == true, ContinuousClock.now - made < .seconds(2) {
                try? await Task.sleep(for: .milliseconds(5))
            }
            await ask(first, "first")
            third = nil
            try? await Task.sleep(for: .seconds(4))

            log.notice("step 7: drop the second session")
            second = nil
            try? await Task.sleep(for: .seconds(4))
            log.notice("done")
        }
    }

    /// Second, then first once the framework has heard the first lost it.
    private func bounce() async {
        await ask(second, "second")
        let asked = ContinuousClock.now
        var polls = 0
        while first?.isApplicationPrimary == true, ContinuousClock.now - asked < .seconds(2) {
            try? await Task.sleep(for: .milliseconds(5))
            polls += 1
        }
        log.notice("first read primary for \(ContinuousClock.now - asked, privacy: .public) more (\(polls) polls)")
        await ask(first, "first")
    }

    private func ask(_ session: MediaSession<Face>?, _ name: String) async {
        guard let session else { return }
        let before = "primary=\(session.isApplicationPrimary) can=\(session.canBecomeApplicationPrimary)"
        do {
            try await session.requestToBecomeApplicationPrimary()
            log.notice("asked \(name, privacy: .public): \(before, privacy: .public) → primary=\(session.isApplicationPrimary)")
        } catch {
            log.notice("asked \(name, privacy: .public): \(before, privacy: .public) threw \(String(describing: error), privacy: .public)")
        }
    }

    /// A minute of 16-bit mono silence, looped.
    private func startSilence() {
        let rate = 8000, seconds = 60
        let bytes = rate * seconds * 2
        var wav = Data()
        func le<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(contentsOf: Array("RIFF".utf8)); le(UInt32(36 + bytes))
        wav.append(contentsOf: Array("WAVEfmt ".utf8)); le(UInt32(16)); le(UInt16(1)); le(UInt16(1))
        le(UInt32(rate)); le(UInt32(rate * 2)); le(UInt16(2)); le(UInt16(16))
        wav.append(contentsOf: Array("data".utf8)); le(UInt32(bytes))
        wav.append(Data(count: bytes))
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            let player = try AVAudioPlayer(data: wav)
            player.numberOfLoops = -1
            player.volume = 0
            let started = player.play()
            audio = player
            log.notice("step 0: silence playing=\(started)")
        } catch {
            log.notice("step 0: silence failed \(String(describing: error), privacy: .public)")
        }
    }
}

@main
struct BounceProbeApp: App {
    init() { Probe.shared.run() }
    var body: some Scene {
        WindowGroup { Text("Bounce probe: see the log.").padding() }
    }
}

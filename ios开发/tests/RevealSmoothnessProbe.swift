import UIKit
import Foundation

/// Measures how evenly the streaming tail reveals, because the user's report
/// is "not silky, feels abrupt" rather than "blank" or "stalls".
///
/// The leading hypothesis is that publication batches differ wildly in size:
/// the visible rate is driven by the provider's recent pace plus a catch-up
/// term, so a burst and a trickle produce very different amounts of text per
/// ~100 ms publication. Even though text appears continuously, uneven batches
/// read as a stutter to the eye.
///
/// The competing hypothesis is the 180 ms fade: when batches are dense, several
/// fade layers overlap and the brightness of the newest text wobbles.
///
/// This probe separates the two by measuring the *size* of every publication
/// under several input shapes. If the spread is wide, batch size is the cause.
///
/// Test-only; never compiled into the shipping app.
@MainActor
enum RevealSmoothnessProbe {

    struct Run: Encodable {
        let name: String
        let charactersPerPublication: [Int]
        let mean: Double
        let median: Double
        let minimum: Int
        let maximum: Int
        let standardDeviation: Double
        /// mean(|x[i] - x[i-1]|) / mean(x): 0 is perfectly even, 1 is as
        /// uneven as alternating between nothing and double the average.
        let jitterRatio: Double
        let zeroPublications: Int
        let totalCharacters: Int
        let publications: Int
    }

    /// What the display link actually did, frame by frame.
    struct FrameRun: Encodable {
        let name: String
        /// How many characters each non-empty frame revealed, and how often.
        let stepHistogram: [Int: Int]
        let stepMean: Double
        let stepMedian: Double
        let stepMaximum: Int
        /// Frame-to-frame change in step size relative to the mean step.
        let stepJitterRatio: Double
        /// Frames where no whole Character was ready, so nothing appeared.
        let emptyFrames: Int
        let totalFrames: Int
        let totalCharacters: Int
        let meanFrameIntervalMS: Double
        let firstSteps: [Int]
        let slowestFrames: [String]
        /// Real SwiftUI invalidations: how many, how large, how uneven.
        let publicationCount: Int
        let publicationMean: Double
        let publicationMedian: Double
        let publicationMaximum: Int
        let publicationJitterRatio: Double
        let publicationBatches: [Int]
        /// publications-per-frame-tick -> how many ticks had that many.
        let publicationsPerTick: [Int: Int]
        let ticksWithPublication: Int
        let finalPublicationTick: Int
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    private static func summarize(_ name: String, _ batch: [Int]) -> Run {
        let positive = batch
        guard !positive.isEmpty else {
            return Run(name: name, charactersPerPublication: [], mean: 0, median: 0,
                       minimum: 0, maximum: 0, standardDeviation: 0, jitterRatio: 0,
                       zeroPublications: 0, totalCharacters: 0, publications: 0)
        }
        let mean = Double(positive.reduce(0, +)) / Double(positive.count)
        let sorted = positive.sorted()
        let median = Double(sorted[sorted.count / 2])
        let variance = positive.reduce(0.0) { $0 + pow(Double($1) - mean, 2) } / Double(positive.count)
        var deltas: [Double] = []
        for index in 1..<positive.count {
            deltas.append(abs(Double(positive[index] - positive[index - 1])))
        }
        let jitter = deltas.isEmpty ? 0 : (deltas.reduce(0, +) / Double(deltas.count)) / max(1, mean)
        return Run(
            name: name,
            charactersPerPublication: batch,
            mean: mean,
            median: median,
            minimum: sorted.first ?? 0,
            maximum: sorted.last ?? 0,
            standardDeviation: variance.squareRoot(),
            jitterRatio: jitter,
            zeroPublications: batch.filter { $0 == 0 }.count,
            totalCharacters: positive.reduce(0, +),
            publications: positive.count
        )
    }

    /// Drive one model with `packets`, sampling the published count every
    /// `interval` milliseconds, and return how many characters each publication
    /// added.
    ///
    /// `sampleInterval` is independent of the packet delay: sampling faster
    /// than packets arrive shows what the display clock actually does between
    /// arrivals, which is where a visible jump is either created or absorbed.
    private static func drive(
        name: String,
        packets: [(String, Int)],
        interval: Int = 100,
        sampleInterval: Int = 100
    ) async -> Run {
        if sampleInterval != interval {
            return await driveFine(name: name, packets: packets,
                                   packetDelay: interval, sampleInterval: sampleInterval)
        }
        let model = StreamingRevealModel()
        var source = ""
        var counts: [Int] = []
        for (addition, delay) in packets {
            source += addition
            model.update(target: source)
            await StreamingPipelineRegression.pause(delay)
            counts.append(model.presentation.displayedCharacterCount)
        }
        // Let the tail finish so the final state is settled, not mid-playback.
        model.update(target: source, isFinishing: true)
        await StreamingPipelineRegression.pause(1500)
        counts.append(model.presentation.displayedCharacterCount)

        var batch: [Int] = []
        for index in 1..<counts.count {
            batch.append(max(0, counts[index] - counts[index - 1]))
        }
        model.stop()
        return summarize(name, batch)
    }

    /// Same as `drive`, but samples on the display clock (16 ms) so the trace
    /// between packets is visible.
    private static func driveFine(
        name: String,
        packets: [(String, Int)],
        packetDelay: Int,
        sampleInterval: Int
    ) async -> Run {
        let model = StreamingRevealModel()
        var source = ""
        var counts: [Int] = []
        var elapsed = 0
        for (addition, delay) in packets {
            source += addition
            model.update(target: source)
            var waited = 0
            while waited < delay {
                await StreamingPipelineRegression.pause(sampleInterval)
                waited += sampleInterval
                elapsed += sampleInterval
                counts.append(model.presentation.displayedCharacterCount)
            }
        }
        model.update(target: source, isFinishing: true)
        await StreamingPipelineRegression.pause(1500)
        counts.append(model.presentation.displayedCharacterCount)
        var batch: [Int] = []
        for index in 1..<counts.count { batch.append(max(0, counts[index] - counts[index - 1])) }
        model.stop()
        return summarize(name, batch)
    }

    /// Drive the model while reading its real display-link frames through the
    /// DEBUG-only recorder. This is the only view of what the screen actually
    /// did: the outer `drive` loop polls a clock and cannot see per-frame steps.
    private static func driveFrames(
        name: String,
        packets: [(String, Int)]
    ) async -> FrameRun {
        var frames: [StreamingRevealModel.FrameRecord] = []
        var publications: [Int] = []
        var publicationTicks: [Int] = []
        StreamingRevealModel.frameTickOrdinal = 0
        StreamingRevealModel.frameRecorder = { frames.append($0) }
        StreamingRevealModel.publicationRecorder = { publications.append($0) }
        StreamingRevealModel.publicationFrameRecorder = { publicationTicks.append($0) }
        defer {
            StreamingRevealModel.frameRecorder = nil
            StreamingRevealModel.publicationRecorder = nil
            StreamingRevealModel.publicationFrameRecorder = nil
        }

        let model = StreamingRevealModel()
        var source = ""
        for (addition, delay) in packets {
            source += addition
            model.update(target: source)
            await StreamingPipelineRegression.pause(delay)
        }
        model.update(target: source, isFinishing: true)
        await StreamingPipelineRegression.pause(2000)
        model.stop()

        // Publication batches: how much text each real SwiftUI invalidation
        // carried. This, not the per-frame step, is what the eye integrates.
        var publicationBatches: [Int] = []
        for index in 1..<max(1, publications.count) {
            publicationBatches.append(max(0, publications[index] - publications[index - 1]))
        }
        let publicationMean = publicationBatches.isEmpty ? 0
            : Double(publicationBatches.reduce(0, +)) / Double(publicationBatches.count)
        let publicationGaps = publicationBatches.map(Double.init)
        var publicationAdjacent: [Double] = []
        for index in 1..<max(1, publicationGaps.count) {
            publicationAdjacent.append(abs(publicationGaps[index] - publicationGaps[index - 1]))
        }
        let publicationAdjacentMean = publicationAdjacent.isEmpty ? 0
            : publicationAdjacent.reduce(0, +) / Double(publicationAdjacent.count)

        let steps = frames.map(\.step)
        let positive = steps.filter { $0 > 0 }
        let gaps = positive.map { Double($0) }
        let mean = gaps.isEmpty ? 0 : gaps.reduce(0, +) / Double(gaps.count)
        let variance = gaps.isEmpty ? 0
            : gaps.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(gaps.count)
        var adjacent: [Double] = []
        for index in 1..<max(1, gaps.count) {
            adjacent.append(abs(gaps[index] - gaps[index - 1]))
        }
        let adjacentMean = adjacent.isEmpty ? 0
            : adjacent.reduce(0, +) / Double(adjacent.count)
        var histogram: [Int: Int] = [:]
        for step in positive { histogram[step, default: 0] += 1 }
        // The frame rate the display link actually delivered, which is what
        // decides whether a fixed per-frame ceiling is the binding constraint.
        let elapsed = frames.map(\.elapsed).reduce(0, +)
        return FrameRun(
            name: name,
            stepHistogram: histogram,
            stepMean: mean,
            stepMedian: median(positive.map(Double.init)),
            stepMaximum: positive.max() ?? 0,
            stepJitterRatio: mean > 0 ? adjacentMean / mean : 0,
            emptyFrames: steps.filter { $0 == 0 }.count,
            totalFrames: frames.count,
            totalCharacters: steps.reduce(0, +),
            meanFrameIntervalMS: frames.isEmpty ? 0 : elapsed / Double(frames.count) * 1000,
            firstSteps: Array(positive.prefix(50)),
            slowestFrames: frames
                .sorted { $0.step > $1.step }
                .prefix(6)
                .map { "step=\($0.step) backlog=\($0.backlog) desired=\(String(format: "%.1f", $0.desiredRate)) smoothed=\(String(format: "%.1f", $0.smoothedRate)) maxStep=\($0.maximumStep) avail=\($0.available)" },
            publicationCount: publications.count,
            publicationMean: publicationMean,
            publicationMedian: median(publicationGaps),
            publicationMaximum: publicationBatches.max() ?? 0,
            publicationJitterRatio: publicationMean > 0
                ? publicationAdjacentMean / publicationMean : 0,
            publicationBatches: publicationBatches,
            publicationsPerTick: {
                var counts: [Int: Int] = [:]
                for tick in publicationTicks { counts[tick, default: 0] += 1 }
                var histogram: [Int: Int] = [:]
                for (_, value) in counts { histogram[value, default: 0] += 1 }
                return histogram
            }(),
            ticksWithPublication: Set(publicationTicks).count,
            finalPublicationTick: publicationTicks.last ?? 0,
        )
    }

    /// Frame-level runs, kept separate because they are collected by a recorder
    /// closure rather than by the polling driver.
    private nonisolated(unsafe) static var frameRuns: [FrameRun] = []

    static func run() async -> [Run] {
        frameRuns.removeAll()
        var runs: [Run] = []

        // 1. Steady provider: a fixed number of characters every 100 ms. This is
        //    the ideal; any unevenness here is the reveal model's own doing.
        runs.append(await drive(name: "steady-20-per-100ms", packets: Array(
            repeating: ("文字文字文字文字文字文字文字文字文字文", 100), count: 30)))

        // 2. Bursty provider: the real shape sent by several gateways, where a
        //    network read delivers a large chunk after a pause.
        var bursty: [(String, Int)] = []
        for index in 0..<15 {
            bursty.append((String(repeating: "字", count: index % 3 == 0 ? 200 : 20), index % 3 == 0 ? 300 : 100))
        }
        runs.append(await drive(name: "bursty-200-then-20", packets: bursty))

        // 3. Very fast provider: 600 characters every 100 ms.
        runs.append(await drive(name: "fast-60-per-100ms", packets: Array(
            repeating: (String(repeating: "字", count: 60), 100), count: 30)))

        // 4. A single large packet, then silence: does it dump or ease in?
        runs.append(await drive(name: "one-800-packet", packets: [
            (String(repeating: "字", count: 800), 100),
        ] + Array(repeating: ("", 100), count: 20)))

        // 5-6. The same bursty shape sampled on the display clock, so the trace
        //    between packets is visible rather than one number per packet.
        var burstyFine: [(String, Int)] = []
        for index in 0..<15 {
            burstyFine.append((String(repeating: "字", count: index % 3 == 0 ? 200 : 20), 300))
        }
        runs.append(await drive(name: "fine-bursty-16ms", packets: burstyFine,
                                interval: 300, sampleInterval: 16))

        // 7-9. Frame-level traces. These read the model's own display-link frames
        //    instead of polling the clock, so the numbers are the ones the screen
        //    actually produced.
        var steadyFrames: [(String, Int)] = []
        for _ in 0..<30 { steadyFrames.append((String(repeating: "字", count: 20), 100)) }
        frameRuns.append(await driveFrames(name: "frames-steady-20-per-100ms",
                                           packets: steadyFrames))

        var burstFrames: [(String, Int)] = []
        for index in 0..<15 {
            burstFrames.append((String(repeating: "字", count: index % 3 == 0 ? 200 : 20), 300))
        }
        frameRuns.append(await driveFrames(name: "frames-bursty-200-then-20",
                                           packets: burstFrames))

        frameRuns.append(await driveFrames(
            name: "frames-one-800-packet",
            packets: [(String(repeating: "字", count: 800), 100)]
                + Array(repeating: ("", 100), count: 20)))

        return runs
    }

    @MainActor
    static func runAndWrite() async {
        let runs = await run()
        let framePayload = frameRuns.map { run -> [String: Any] in
            [
                "name": run.name,
                "stepMean": run.stepMean,
                "stepMedian": run.stepMedian,
                "stepMaximum": run.stepMaximum,
                "stepJitterRatio": run.stepJitterRatio,
                "emptyFrames": run.emptyFrames,
                "totalFrames": run.totalFrames,
                "totalCharacters": run.totalCharacters,
                "meanFrameIntervalMS": run.meanFrameIntervalMS,
                "firstSteps": run.firstSteps,
                "slowestFrames": run.slowestFrames,
                "publicationCount": run.publicationCount,
                "publicationMean": run.publicationMean,
                "publicationMedian": run.publicationMedian,
                "publicationMaximum": run.publicationMaximum,
                "publicationJitterRatio": run.publicationJitterRatio,
                "publicationBatches": run.publicationBatches,
                "publicationsPerTick": Dictionary(
                    uniqueKeysWithValues: run.publicationsPerTick
                        .sorted { $0.key < $1.key }
                        .map { (String($0.key), $0.value) }),
                "ticksWithPublication": run.ticksWithPublication,
                "finalPublicationTick": run.finalPublicationTick,
                "stepHistogram": Dictionary(
                    uniqueKeysWithValues: run.stepHistogram
                        .sorted { $0.key < $1.key }
                        .map { (String($0.key), $0.value) }),
            ]
        }
        let payload: [String: Any] = [
            "runs": runs.map { run -> [String: Any] in
                ["name": run.name, "mean": run.mean, "median": run.median,
                 "minimum": run.minimum, "maximum": run.maximum,
                 "standardDeviation": run.standardDeviation,
                 "jitterRatio": run.jitterRatio,
                 "zeroPublications": run.zeroPublications,
                 "totalCharacters": run.totalCharacters,
                 "publications": run.publications,
                 "charactersPerPublication": run.charactersPerPublication]
            },
            "frameRuns": framePayload,
        ]
        try! JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            .write(to: StreamingPipelineRegression.directory
                .appendingPathComponent("reveal-smoothness.json"))
        print("REVEAL_SMOOTHNESS: \(runs.count) runs")
    }
}

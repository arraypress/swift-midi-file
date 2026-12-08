//
//  LayerTests.swift
//  MIDIFileKitTests
//
//  Created by David Sherlock on 2026.
//
//  Splitting a merged part into the layers it contains: cleaning, chords, overlap.
//

import XCTest
@testable import MIDIFileKit

final class LayerTests: XCTestCase {

    /// A file at 120 BPM, where one second is two beats, from (pitch, start s, length s).
    private func file(_ notes: [(Int, Double, Double)], drums: [(Int, Double, Double)] = [])
        -> MIDIFile {
        var song = Composition(bpm: 120)
        song.addTrack(name: "Part", channel: 0) { track in
            for (pitch, start, length) in notes { track.note(pitch, atBeat: start * 2, lasting: length * 2) }
        }
        if !drums.isEmpty {
            song.addTrack(name: "Kit", channel: 9) { track in
                for (pitch, start, length) in drums { track.note(pitch, atBeat: start * 2, lasting: length * 2) }
            }
        }
        return song.build()
    }

    private func counts(_ split: LayerSplit) -> [Int] { split.layers.map(\.count) }

    // MARK: - Cleaning

    /// Back-to-back notes of normal length are a gate or a repeated stab, not one note.
    func testRetriggersStaySeparate() {
        let gated = file((0..<8).map { (60, Double($0) * 0.125, 0.125) })
        let split = gated.layerSplit()
        XCTAssertEqual(split.joined, 0)
        XCTAssertEqual(counts(split), [8])
    }

    /// A sliver touching a note of the same pitch is part of it.
    func testSliverAfterANoteIsJoined() {
        let split = file([(60, 0, 0.5), (60, 0.51, 0.02)]).layerSplit()
        XCTAssertEqual(split.joined, 1)
        XCTAssertEqual(split.layers.first?.count, 1)
        XCTAssertEqual(split.layers.first?.first?.durationSeconds ?? 0, 0.53, accuracy: 0.002)
    }

    /// A sliver BEFORE a note joins too, and the joined note keeps the sliver's start.
    func testSliverBeforeANoteIsJoined() {
        let split = file([(60, 0, 0.02), (60, 0.03, 0.4)]).layerSplit()
        XCTAssertEqual(split.joined, 1)
        XCTAssertEqual(split.dropped, 0)
        XCTAssertEqual(split.layers.first?.first?.startSeconds ?? 1, 0, accuracy: 0.002)
        XCTAssertEqual(split.layers.first?.first?.durationSeconds ?? 0, 0.43, accuracy: 0.002)
    }

    /// Beyond the join gap a sliver is not a fragment; it is dropped.
    func testSliverPastTheJoinGapIsDropped() {
        let split = file([(60, 0, 0.5), (60, 0.54, 0.02)]).layerSplit()
        XCTAssertEqual(split.joined, 0)
        XCTAssertEqual(split.dropped, 1)
        XCTAssertEqual(split.notesAfterCleaning, 1)
    }

    /// A sliver of another pitch is never joined.
    func testSliverOfAnotherPitchIsDropped() {
        let split = file([(60, 0, 0.5), (62, 0.5, 0.02)]).layerSplit()
        XCTAssertEqual(split.joined, 0)
        XCTAssertEqual(split.dropped, 1)
    }

    /// The thresholds are options.
    func testThresholdsAreOptions() {
        let notes = file([(60, 0, 0.5), (60, 0.54, 0.02)])
        let wide = notes.layerSplit(options: LayerOptions(joinGap: 0.05))
        XCTAssertEqual(wide.joined, 1)
        let keepAll = file([(60, 0, 0.02)]).layerSplit(options: LayerOptions(minimumLength: 0.01))
        XCTAssertEqual(keepAll.notesAfterCleaning, 1)
    }

    // MARK: - Chords and layers

    /// A chord stab starting while a pad is held is another instrument.
    func testChordOverAHeldPadGoesToASecondLayer() {
        let pad = [(57, 0.0, 4.0), (60, 0.0, 4.0), (64, 0.0, 4.0)]
        let stabs = [1.0, 2.0, 3.0].flatMap { t in [(69, t, 0.2), (72, t, 0.2), (76, t, 0.2)] }
        let split = file(pad + stabs).layerSplit()
        XCTAssertEqual(split.chordCount, 4)
        XCTAssertEqual(counts(split), [3, 9])
        XCTAssertEqual(Set(split.layers[0].map(\.pitch.number)), [57, 60, 64])
    }

    /// A chord that follows one that has ended stays in the same layer.
    func testSequentialChordsShareALayer() {
        let split = file([(60, 0, 1), (64, 0, 1), (62, 1, 1), (65, 1, 1)]).layerSplit()
        XCTAssertEqual(counts(split), [4])
    }

    /// Notes struck within the chord tolerance are one chord; one struck later while the
    /// chord sounds is an overlap.
    func testChordToleranceIsMeasuredFromTheFirstNote() {
        XCTAssertEqual(counts(file([(60, 0, 1), (64, 0.02, 1)]).layerSplit()), [2])
        XCTAssertEqual(counts(file([(60, 0, 1), (64, 0.05, 1)]).layerSplit()), [1, 1])
    }

    /// A small overhang into the next chord is legato playing, not a second part.
    func testLegatoOverhangIsTolerated() {
        XCTAssertEqual(counts(file([(60, 0, 1.02), (62, 1, 1)]).layerSplit()), [2])
        XCTAssertEqual(counts(file([(60, 0, 1.06), (62, 1, 1)]).layerSplit()), [1, 1])
    }

    /// Drums are not pitches: they take no part in layering and keep channel 10.
    func testDrumsAreKeptApart() {
        let kit = (0..<4).flatMap { i in [(36, Double(i) * 0.5, 0.4), (42, Double(i) * 0.5, 0.4)] }
        let source = file([(60, 0, 2)], drums: kit)
        let split = source.layerSplit()
        XCTAssertEqual(counts(split), [1])
        XCTAssertEqual(split.drums.count, 8)

        let out = source.layered(split)
        XCTAssertEqual(out.tracks.map(\.name), [nil, "Layer 1", "Drums"])
        XCTAssertEqual(out.tracks[2].channels, [9])
        XCTAssertEqual(out.tracks[1].channels, [0])
    }

    /// Past the cap, a chord shares the layer that frees up soonest; nothing is lost.
    func testLayerCapLosesNothing() {
        let split = file([(60, 0, 3), (64, 0.5, 1), (67, 1, 2)])
            .layerSplit(options: LayerOptions(maximumLayers: 2))
        XCTAssertEqual(counts(split), [1, 2])
        XCTAssertEqual(split.crowded, 1)
    }

    /// Layers take channels 1–9 then 11–16, skipping the drums' channel.
    func testLayerChannelsSkipTheDrumChannel() {
        // Eleven notes each starting while all before it still sound: eleven layers.
        let stack = (0..<11).map { (60 + $0, Double($0) * 0.1, 3.0) }
        let out = file(stack).layered()
        XCTAssertEqual(out.tracks.count, 12)
        XCTAssertEqual(out.tracks.dropFirst().flatMap(\.channels), [0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 11])
    }

    /// The layered file writes and reads back with its tempo and notes intact.
    func testLayeredFileRoundTrips() throws {
        let source = file([(57, 0, 4), (60, 0, 4), (69, 1, 0.2), (72, 1, 0.2)], drums: [(36, 0, 0.1)])
        let back = try MIDIReader.read(source.layered().data())
        XCTAssertEqual(back.tempoMap.single?.bpm ?? 0, 120, accuracy: 0.01)
        XCTAssertEqual(back.tracks.map(\.notes.count), [0, 2, 2, 1])
        XCTAssertEqual(back.notes.count, 5)
    }

    // MARK: - Real transcriptions

    /// Two transcriptions the prototype was proven on. SKIPS when they are absent.
    func testRealTranscriptionsMatchThePrototype() throws {
        let folder = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Music/Stems/Above & Beyond - Home (Club Mix)")
        let pads = folder.appendingPathComponent("pad-split/Home-pads.mid")
        let other = folder.appendingPathComponent("midi/Home-other.mid")
        guard FileManager.default.fileExists(atPath: pads.path),
              FileManager.default.fileExists(atPath: other.path) else {
            throw XCTSkip("real transcriptions not present")
        }
        let padSplit = try MIDIReader.read(contentsOf: pads).layerSplit()
        XCTAssertEqual(padSplit.notesAfterCleaning, 3886)
        XCTAssertEqual(counts(padSplit), [3329, 522, 35])
        XCTAssertEqual(padSplit.drums.count, 115)
        XCTAssertEqual(counts(try MIDIReader.read(contentsOf: other).layerSplit()), [7232, 539, 27])
    }
}

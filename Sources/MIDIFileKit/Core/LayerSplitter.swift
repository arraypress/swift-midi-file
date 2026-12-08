//
//  LayerSplitter.swift
//  MIDIFileKit
//
//  Created by David Sherlock on 2026.
//
//  One part in, the instruments it really contains out.
//
//  A transcription of a mixed recording puts every instrument's notes in one track, or labels
//  them unreliably. The observation this rests on: when a chord starts while other notes are
//  still sounding, it is almost always a DIFFERENT instrument — a stab over a pad, a lead over
//  a held chord. So notes that start together are grouped into chords, and each chord goes to
//  the first layer that has fallen silent by the time it starts; one that overlaps every
//  existing layer opens a new one.
//
//  Measured on a 500-second trance stem transcription: 3,886 notes after cleaning split into
//  layers of 3,329, 522 and 35, with the 115 drum notes kept apart.
//

import Foundation

/// The thresholds ``LayerSplitter`` works to. Every duration is in seconds.
public struct LayerOptions: Hashable, Sendable {

    /// Notes shorter than this are slivers: joined to a neighbour of the same pitch where one
    /// touches, then dropped. 40 ms.
    public var minimumLength: Double

    /// How far apart two same-pitch notes may be and still be one note split in two, when one
    /// of them is a sliver. 25 ms.
    public var joinGap: Double

    /// Notes starting within this of a chord's FIRST note belong to that chord. 30 ms.
    public var chordTolerance: Double

    /// How far a layer's last note may still overlap the next chord's start and the chord
    /// still follow on in that layer — a legato player's overhang. 30 ms.
    public var legato: Double

    /// The most layers to open, 1…15: a MIDI file has sixteen channels and the drums keep
    /// channel 10. Once reached, a chord that overlaps every layer goes to the one that
    /// falls silent soonest, so no note is lost.
    public var maximumLayers: Int

    public init(minimumLength: Double = 0.040, joinGap: Double = 0.025,
                chordTolerance: Double = 0.030, legato: Double = 0.030,
                maximumLayers: Int = 15) {
        self.minimumLength = max(0, minimumLength)
        self.joinGap = max(0, joinGap)
        self.chordTolerance = max(0, chordTolerance)
        self.legato = max(0, legato)
        self.maximumLayers = min(15, max(1, maximumLayers))
    }

    /// 40 ms, 25 ms, 30 ms, 30 ms, 15 layers.
    public static let `default` = LayerOptions()
}

/// What ``LayerSplitter`` made of a set of notes.
public struct LayerSplit: Hashable, Sendable {

    /// Each layer's notes in time order, first-opened first. Usually the busiest layer is
    /// the first, since it is the one every chord tries before any other.
    public let layers: [[Note]]

    /// Percussion-channel notes, untouched: their note numbers are drums, not pitches, so
    /// they take no part in cleaning or layering.
    public let drums: [Note]

    /// Pitched notes before cleaning.
    public let notesIn: Int

    /// Fragments joined onto a same-pitch neighbour.
    public let joined: Int

    /// Slivers dropped after joining.
    public let dropped: Int

    /// How many chords (single notes included) the cleaned notes formed.
    public let chordCount: Int

    /// Chords that overlapped every layer once ``LayerOptions/maximumLayers`` was reached,
    /// and so share a layer with notes still sounding. Zero unless the cap was hit.
    public let crowded: Int

    /// Pitched notes after cleaning: the sum of every layer.
    public var notesAfterCleaning: Int { layers.reduce(0) { $0 + $1.count } }
}

/// Splits one part into layers that do not overlap — in practice, the instruments a
/// transcription merged.
public enum LayerSplitter {

    /// Clean, group into chords, and layer.
    ///
    /// - Parameters:
    ///   - notes: any notes. Channel 10 is set aside as ``LayerSplit/drums``; every other
    ///     channel and track is pooled, because the point is to re-split material whose
    ///     existing split is not trusted.
    ///   - options: the thresholds.
    public static func split(_ notes: [Note], options: LayerOptions = .default) -> LayerSplit {
        let drums = notes.filter(\.isPercussion)
        let pitched = notes.filter { !$0.isPercussion }
        let cleaned = clean(pitched, options: options)
        let groups = chords(cleaned.notes, tolerance: options.chordTolerance)

        var layers: [(end: Double, notes: [Note])] = []
        var crowded = 0
        for chord in groups {
            // Sorted by start, so the first note is the chord's start.
            let start = chord[0].startSeconds
            let end = chord.map(endSeconds).max() ?? start
            var target = layers.firstIndex { $0.end <= start + options.legato }
            if target == nil {
                if layers.count < options.maximumLayers {
                    layers.append((0, []))
                    target = layers.count - 1
                } else {
                    // Every channel is taken: the layer that falls silent soonest overlaps least.
                    target = layers.indices.min { layers[$0].end < layers[$1].end }
                    crowded += 1
                }
            }
            layers[target!].notes += chord
            layers[target!].end = max(layers[target!].end, end)
        }

        return LayerSplit(layers: layers.map(\.notes), drums: drums, notesIn: pitched.count,
                          joined: cleaned.joined, dropped: cleaned.dropped,
                          chordCount: groups.count, crowded: crowded)
    }

    /// Join sliver fragments to a touching note of the same pitch, then drop the slivers left.
    ///
    /// ONLY A SLIVER IS JOINED. Two back-to-back notes of normal length are a retrigger — a
    /// trance gate, a repeated stab — and stay two notes; an earlier version joined any
    /// same-pitch pair that touched and turned every gated pad into one long note.
    ///
    /// - Returns: the cleaned notes in time order, with how many were joined and dropped.
    public static func clean(_ notes: [Note], options: LayerOptions = .default)
        -> (notes: [Note], joined: Int, dropped: Int) {
        var kept: [Note] = []
        var lastByPitch: [Int: Int] = [:]   // pitch → index in `kept`
        var joined = 0
        for note in sortedByTime(notes) {
            if let index = lastByPitch[note.pitch.number] {
                let previous = kept[index]
                let gap = note.startSeconds - endSeconds(previous)
                if gap <= options.joinGap,
                   min(note.durationSeconds, previous.durationSeconds) < options.minimumLength {
                    kept[index] = extend(previous, to: note)
                    joined += 1
                    continue
                }
            }
            lastByPitch[note.pitch.number] = kept.count
            kept.append(note)
        }
        let long = kept.filter { $0.durationSeconds >= options.minimumLength }
        return (long, joined, kept.count - long.count)
    }

    /// Group notes into chords: every note starting within `tolerance` seconds of a chord's
    /// first note joins it. Measured from the first note, not the last, so a run of notes
    /// each 20 ms apart cannot chain into one long "chord".
    public static func chords(_ notes: [Note], tolerance: Double) -> [[Note]] {
        var out: [[Note]] = []
        for note in sortedByTime(notes) {
            if let first = out.last?.first, note.startSeconds - first.startSeconds <= tolerance {
                out[out.count - 1].append(note)
            } else {
                out.append([note])
            }
        }
        return out
    }

    // MARK: - Private

    /// Start, then end, then pitch, then velocity — a total order, so equal input always
    /// produces equal output.
    static func sortedByTime(_ notes: [Note]) -> [Note] {
        notes.sorted {
            ($0.startSeconds, endSeconds($0), $0.pitch.number, $0.velocity)
                < ($1.startSeconds, endSeconds($1), $1.pitch.number, $1.velocity)
        }
    }

    static func endSeconds(_ note: Note) -> Double { note.startSeconds + note.durationSeconds }

    /// `note` lengthened to cover `other` as well. Keeps its own start and velocity.
    static func extend(_ note: Note, to other: Note) -> Note {
        Note(pitch: note.pitch, velocity: note.velocity, channel: note.channel, track: note.track,
             startTicks: note.startTicks,
             durationTicks: max(note.endTicks, other.endTicks) - note.startTicks,
             startBeats: note.startBeats,
             durationBeats: max(note.startBeats + note.durationBeats,
                                other.startBeats + other.durationBeats) - note.startBeats,
             startSeconds: note.startSeconds,
             durationSeconds: max(endSeconds(note), endSeconds(other)) - note.startSeconds)
    }

    /// `note` moved to another channel and track.
    static func moved(_ note: Note, channel: Int, track: Int) -> Note {
        Note(pitch: note.pitch, velocity: note.velocity, channel: channel, track: track,
             startTicks: note.startTicks, durationTicks: note.durationTicks,
             startBeats: note.startBeats, durationBeats: note.durationBeats,
             startSeconds: note.startSeconds, durationSeconds: note.durationSeconds)
    }
}

public extension MIDIFile {

    /// This file's notes split into layers. See ``LayerSplitter``.
    func layerSplit(options: LayerOptions = .default) -> LayerSplit {
        LayerSplitter.split(notes, options: options)
    }

    /// A new file with one track per layer, each on its own channel, and the drums on
    /// channel 10 as a track of their own.
    ///
    /// Track 0 carries the tempo map, time signatures, key signatures and markers, as format 1
    /// expects. Layers take channels 1–9 and 11–16 in order. Program changes, control changes
    /// and pitch bends are not carried: they belonged to the channels the notes were taken
    /// from, and a layer usually mixes several of those.
    func layered(_ split: LayerSplit) -> MIDIFile {
        let channels = (0..<16).filter { $0 != 9 }
        var built = [Track(index: 0, name: nil, instrument: nil, notes: [])]
        for (number, layer) in split.layers.enumerated() {
            let index = built.count
            built.append(Track(index: index, name: "Layer \(number + 1)", instrument: nil,
                               notes: layer.map { LayerSplitter.moved($0, channel: channels[number],
                                                                      track: index) }))
        }
        if !split.drums.isEmpty {
            let index = built.count
            built.append(Track(index: index, name: "Drums", instrument: nil,
                               notes: split.drums.map { LayerSplitter.moved($0, channel: 9, track: index) }))
        }
        return MIDIFile(format: 1, division: division, tracks: built, tempoMap: tempoMap,
                        timeSignatures: timeSignatures, declaredKeys: declaredKeys,
                        markers: markers, texts: texts)
    }

    /// ``layerSplit(options:)`` and ``layered(_:)`` in one call.
    func layered(options: LayerOptions = .default) -> MIDIFile {
        layered(layerSplit(options: options))
    }
}

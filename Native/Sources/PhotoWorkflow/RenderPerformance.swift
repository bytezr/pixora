import Foundation
import os

/// Bounded, in-process measurements. No filenames, image data or network output.
/// Signposts expose the same boundaries to Instruments when recording is enabled.
public final class RenderPerformance: @unchecked Sendable {
    public enum Phase: String, CaseIterable, Codable, Sendable {
        case sourceLoad, editPreview, editDetail, histogram, exportPhoto
    }
    public enum Outcome: String, Codable, Sendable { case completed, cancelled, failed }
    public struct Summary: Codable, Sendable {
        public let phase: Phase
        public let completed: Int
        public let cancelled: Int
        public let failed: Int
        public let sampleCount: Int
        /// Successful samples only, milliseconds; nil until a successful sample exists.
        public let medianMS: Double?
        public let p95MS: Double?
    }
    public struct Token {
        fileprivate let phase: Phase
        fileprivate let started: UInt64
        fileprivate let signpost: OSSignpostID
    }
    private struct Sample { let milliseconds: Double; let outcome: Outcome }
    private let lock = NSLock()
    private let log = OSLog(subsystem:"com.xpix.native",category:"Rendering")
    private let limit: Int
    private var samples: [Phase:[Sample]] = [:]
    private var counts: [Phase:[Outcome:Int]] = [:]
    public init(sampleLimit: Int = 120) { limit = max(1,min(sampleLimit,4096)) }
    public func begin(_ phase: Phase) -> Token {
        let id = OSSignpostID(log:log)
        os_signpost(.begin,log:log,name:"Photo workflow",signpostID:id,"%{public}@",phase.rawValue as NSString)
        return Token(phase:phase,started:DispatchTime.now().uptimeNanoseconds,signpost:id)
    }
    public func end(_ token: Token,outcome: Outcome) {
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - token.started) / 1_000_000
        os_signpost(.end,log:log,name:"Photo workflow",signpostID:token.signpost,"%{public}@",outcome.rawValue as NSString)
        lock.lock(); defer { lock.unlock() }
        counts[token.phase,default:[:]][outcome,default:0] += 1
        samples[token.phase,default:[]].append(Sample(milliseconds:elapsed,outcome:outcome))
        if samples[token.phase,default:[]].count > limit { samples[token.phase]?.removeFirst() }
    }
    public func summaries() -> [Summary] {
        lock.lock(); defer { lock.unlock() }
        return Phase.allCases.map { phase in
            let recent = samples[phase] ?? []
            let durations = recent.filter { $0.outcome == .completed }.map(\.milliseconds).sorted()
            func percentile(_ fraction: Double) -> Double? {
                guard !durations.isEmpty else { return nil }
                return durations[max(0,Int(ceil(Double(durations.count) * fraction)) - 1)]
            }
            return Summary(phase:phase,completed:counts[phase]?[.completed] ?? 0,
                           cancelled:counts[phase]?[.cancelled] ?? 0,failed:counts[phase]?[.failed] ?? 0,
                           sampleCount:recent.count,medianMS:percentile(0.5),p95MS:percentile(0.95))
        }
    }
}

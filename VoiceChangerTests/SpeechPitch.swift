import Accelerate
import Foundation

struct SpeechPitch: Encodable {
    let medianHz: Double?
    let voicedFrames: Int

    init(_ samples: [Float], rate: Double, rmsDB: Double) {
        let factor = 5
        let downsampled = stride(from: 0, to: samples.count - factor + 1, by: factor).map { start in
            samples[start..<(start + factor)].reduce(0, +) / Float(factor)
        }
        let analysisRate = rate / Double(factor)
        let window = Int(0.04 * analysisRate)
        let hop = Int(0.02 * analysisRate)
        let maxLag = Int(analysisRate / 50)
        let minLag = Int(analysisRate / 700)
        let floor = max(0.002, 0.22 * pow(10, rmsDB / 20))
        var estimates: [Double] = []
        downsampled.withUnsafeBufferPointer { signal in
            guard let base = signal.baseAddress, signal.count >= window + maxLag else { return }
            for i in stride(from: 0, through: signal.count - window - maxLag, by: hop) {
                let start = base + i
                var energy: Float = 0
                vDSP_svesq(start, 1, &energy, vDSP_Length(window))
                guard sqrt(Double(energy) / Double(window)) >= floor else { continue }

                var normalized = Array(repeating: 1.0, count: maxLag + 1)
                var running = 0.0
                var shiftedEnergy = energy
                for lag in 1...maxLag {
                    let dropped = start[lag - 1]
                    let added = start[lag + window - 1]
                    shiftedEnergy += added * added - dropped * dropped
                    var dot: Float = 0
                    vDSP_dotpr(start, 1, start + lag, 1, &dot, vDSP_Length(window))
                    let difference = max(0, Double(energy + shiftedEnergy - 2 * dot))
                    running += difference
                    if running > 0 { normalized[lag] = difference * Double(lag) / running }
                }
                guard let lag = (minLag..<maxLag).first(where: {
                    normalized[$0] < 0.23 && normalized[$0] <= normalized[$0 - 1]
                        && normalized[$0] < normalized[$0 + 1]
                }) else { continue }
                let left = normalized[lag - 1], center = normalized[lag], right = normalized[lag + 1]
                let correction = 0.5 * (left - right) / (left - 2 * center + right)
                estimates.append(analysisRate / (Double(lag) + correction))
            }
        }
        estimates.sort()
        voicedFrames = estimates.count
        if estimates.count >= 10 {
            let middle = estimates.count / 2
            medianHz = (estimates[(estimates.count - 1) / 2] + estimates[middle]) / 2
        } else {
            medianHz = nil
        }
    }
}

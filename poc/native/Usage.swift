import Foundation
import CoreFoundation

private let maximumTokenCount = 1_000_000_000
let meteredOperations = ["chat", "chatStream"]

func tokenCount(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
          let integer = value as? Int, (0...maximumTokenCount).contains(integer) else { return nil }
    return integer
}

struct ModelTokenUsage {
    let input: Int
    let output: Int
    let cacheRead: Int?
    let cacheWrite: Int?
    let extendedCacheWrite: Int

    init?(_ response: Object, wire: ModelWire) {
        let usage = response[wire == .gemini ? "usageMetadata" : "usage"] as? Object ?? [:]
        let totals: (Int?, Int?)
        let reads: Int?
        let writes: Int?
        switch wire {
        case .chat:
            totals = (tokenCount(usage["prompt_tokens"]), tokenCount(usage["completion_tokens"]))
            reads = tokenCount(usage["prompt_cache_hit_tokens"])
                ?? tokenCount((usage["prompt_tokens_details"] as? Object)?["cached_tokens"])
            writes = nil
        case .responses:
            totals = (tokenCount(usage["input_tokens"]), tokenCount(usage["output_tokens"]))
            reads = tokenCount((usage["input_tokens_details"] as? Object)?["cached_tokens"])
            writes = nil
        case .anthropic:
            reads = tokenCount(usage["cache_read_input_tokens"]) ?? 0
            writes = tokenCount(usage["cache_creation_input_tokens"]) ?? 0
            totals = (tokenCount(usage["input_tokens"]).map { $0 + (reads ?? 0) + (writes ?? 0) },
                      tokenCount(usage["output_tokens"]))
        case .gemini:
            reads = tokenCount(usage["cachedContentTokenCount"])
            writes = nil
            totals = (tokenCount(usage["promptTokenCount"]),
                      tokenCount(usage["candidatesTokenCount"]).map { $0 + (tokenCount(usage["thoughtsTokenCount"]) ?? 0) })
        }
        guard let input = totals.0, let output = totals.1, input > 0 || output > 0,
              (reads ?? 0) + (writes ?? 0) <= input else { return nil }
        self.input = input
        self.output = output
        self.cacheRead = reads
        self.cacheWrite = writes
        let oneHour = tokenCount((usage["cache_creation"] as? Object)?["ephemeral_1h_input_tokens"]) ?? 0
        extendedCacheWrite = wire == .anthropic ? min(writes ?? 0,oneHour) : 0
    }

    // Input was normalized by the wire parser before pricing, so cached tokens are only charged once.
    func publicEstimate(_ prices: Object) -> Decimal? {
        guard let inRate = OperationMetering.decimal(prices["input"]),
              let outRate = OperationMetering.decimal(prices["output"]) else { return nil }
        let reads = cacheRead ?? 0, writes = cacheWrite ?? 0
        guard reads == 0 || prices["cache_read"] != nil, writes == 0 || prices["cache_write"] != nil else { return nil }
        let readRate = OperationMetering.decimal(prices["cache_read"]) ?? 0
        let writeRate = OperationMetering.decimal(prices["cache_write"]) ?? 0
        return (Decimal(input - reads - writes) * inRate + Decimal(output) * outRate +
                Decimal(reads) * readRate + (Decimal(writes) + Decimal(extendedCacheWrite) * 6 / 10) * writeRate) / 1_000_000
    }

    func estimatedUSD(provider: String, origin: String, model: String) -> Decimal? {
        // DeepSeek 的公开峰值单价。未知渠道、模型和缓存口径保留为未定价。
        guard provider == "deepseek", origin == "https://api.deepseek.com", let cacheRead else { return nil }
        let rates: (miss: Int, hit: Int, output: Int)
        switch model {
        case "deepseek-flash", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp", "DeepSeek-V4.1-Flash-1017":
            rates = (300, 6, 1200)
        case "deepseek-v4-pro", "DeepSeek-V4-Pro-0813":
            rates = (1320, 44, 3960)
        default: return nil
        }
        return Decimal((input - cacheRead) * rates.miss + cacheRead * rates.hit + output * rates.output)
            / Decimal(1_000_000_000)
    }
}

final class ModelCallMeter {
    private var start: UInt64?
    private var firstOutput: UInt64?
    private var lastOutput: UInt64?
    private var firstText: UInt64?
    private var end: UInt64?
    private var serverTPS: Double?
    private(set) var model: String?
    private(set) var usage: ModelTokenUsage?
    var started: Bool { start != nil }

    func begin() { start = DispatchTime.now().uptimeNanoseconds }
    func finish() { end = DispatchTime.now().uptimeNanoseconds }
    func useRequestedModel(_ name: String, secret: String) {
        guard matches(name,#"[A-Za-z0-9][A-Za-z0-9_.:/@-]{0,255}"#),
              let encoded = try? bytes(["model":name]),
              (try? verifiedJSON(encoded,secret:secret)) != nil else { return }
        model = name
    }

    func receive(_ response: Object, wire: ModelWire) {
        if let name = (response["model"] ?? response["modelVersion"]) as? String,
           matches(name, #"[A-Za-z0-9][A-Za-z0-9_.:/@-]{0,255}"#) { model = name }
        if let measured = ModelTokenUsage(response, wire:wire) { usage = measured }
        if let timings = response["timings"] as? Object, let value = timings["predicted_per_second"] as? Double,
           value.isFinite, value > 0, value <= 100_000 { serverTPS = value }
    }

    func sawOutput(visible: Bool) {
        let time = DispatchTime.now().uptimeNanoseconds
        if firstOutput == nil { firstOutput = time }
        if visible && firstText == nil { firstText = time }
        lastOutput = time
    }

    func metadata(resource: Object) -> Object {
        var result = Object()
        result["model"] = model
        if let start, let end { result["latencyMS"] = Double(end-start) / 1_000_000 }
        if let start, let firstText { result["firstTokenMS"] = Double(firstText-start) / 1_000_000 }
        if let usage {
            result["inputTokens"] = usage.input
            result["outputTokens"] = usage.output
            result["cacheReadTokens"] = usage.cacheRead
            result["cacheWriteTokens"] = usage.cacheWrite
            if let model, let price = usage.estimatedUSD(provider:resource["provider"] as? String ?? "",
                                                        origin:resource["origin"] as? String ?? "",model:model) {
                result["estimatedUSD"] = NSDecimalNumber(decimal:price)
            }
            if let serverTPS { result["tokensPerSecond"] = serverTPS }
            else if let firstOutput, let lastOutput, lastOutput > firstOutput, usage.output > 1 {
                result["tokensPerSecond"] = Double(usage.output - 1) * 1_000_000_000 / Double(lastOutput-firstOutput)
            }
        }
        return result
    }
}

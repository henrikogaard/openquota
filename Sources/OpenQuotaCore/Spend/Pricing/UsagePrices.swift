import Foundation

/// The editor saves one snapshot. No usage, token counts or model names go into the feed request.
public struct UsagePrices: Codable, Equatable, Sendable {
    public enum Override: Codable, Equatable, Sendable {
        case rates(input: Double, output: Double, cacheRead: Double, cacheWrite: Double)
        case alias(String)
    }

    public var automaticUpdates = false
    public private(set) var overrides: [String: Override] = [:]
    private static let key = "usagePrices"
    public init() {}

    public static func current() -> UsagePrices { current(in: .standard) }
    public func save() { save(to: .standard) }

    static func current(in defaults: UserDefaults) -> UsagePrices {
        guard let data = defaults.data(forKey: key), data.count <= 1_048_576,
              let prices = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return prices
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        automaticUpdates = try values.decode(Bool.self, forKey: .automaticUpdates)
        for (model, value) in try values.decode([String: Override].self, forKey: .overrides) {
            guard set(value, for: model) else { throw CocoaError(.coderReadCorrupt) }
        }
    }

    /// A nil value restores catalog pricing. Aliases are literal IDs, never user-supplied patterns.
    public mutating func set(_ value: Override?, for model: String) -> Bool {
        func validID(_ id: String) -> Bool {
            (1...256).contains(id.utf8.count) && id == id.trimmingCharacters(in: .whitespacesAndNewlines)
                && id.rangeOfCharacter(from: .controlCharacters) == nil
        }
        guard validID(model), value == nil || overrides[model] != nil || overrides.count < 200 else { return false }
        switch value {
        case let .rates(input, output, read, write):
            guard [input, output, read, write].allSatisfy({ (0...1_000_000).contains($0) }) else { return false }
        case .alias(let name):
            guard validID(name) else { return false }
            var next = name
            while next != model, case let .alias(destination) = overrides[next] { next = destination }
            guard next != model else { return false }
        case nil: break
        }
        overrides[model] = value
        return true
    }

    func target(for model: String) -> String {
        var name = model
        while case let .alias(next) = overrides[name] { name = next }
        return name
    }

    public func resolvePricing() async -> ModelPricing {
        await UsagePriceFeed.shared.resolve(self)
    }

    /// Reading the current prices for display never initiates a download.
    public func displayedRates(for model: String) async -> Override? {
        let pricing = await UsagePriceFeed.shared.resolve(self, refresh: false)
        guard let rate = pricing.resolve(model: model) else { return nil }
        return .rates(input: rate.inputPerMillion, output: rate.outputPerMillion,
                      cacheRead: rate.cacheReadPerMillion, cacheWrite: rate.cacheWritePerMillion)
    }

    func applying(to pricing: ModelPricing) -> ModelPricing {
        var revision = pricing.revision
        if !overrides.isEmpty {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            if let data = try? encoder.encode(overrides) { revision += Self.fingerprint(data) }
        }
        // Share the immutable catalogs, but keep the cache of local model IDs scoped to this scan.
        return ModelPricing(supplement: pricing.supplement, primary: pricing.primary, secondary: pricing.secondary,
                            revision: revision, prices: self)
    }

    static func fingerprint(_ data: Data) -> String {
        "/" + String(LocalSpendScanner.fingerprint(String(decoding: data, as: UTF8.self)))
    }
}

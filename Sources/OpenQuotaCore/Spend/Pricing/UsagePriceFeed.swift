import Foundation

/// Shared by scans and the editor. Loading the bundles, parsing the feed and all cache I/O run
/// on this actor. Only an opted-in scan can start a request, even if the editor is open.
actor UsagePriceFeed {
    static let shared = UsagePriceFeed(
        cacheURL: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("openquota/litellm.json"),
        fetch: download
    )
    private static let downloadLimit = 8 * 1_048_576
    private static let cacheLimit = 2 * 1_048_576
    private let cacheURL: URL?
    private let fetch: @Sendable () async throws -> Data
    private lazy var bundled = (try? ModelPricing.bundled()) ?? .empty
    private var cached: ModelPricing?
    private var checkedAt: Date?
    private var pending: Task<ModelPricing, Never>?

    init(cacheURL: URL?, fetch: @escaping @Sendable () async throws -> Data) {
        self.cacheURL = cacheURL
        self.fetch = fetch
    }

    func resolve(_ prices: UsagePrices, now: Date = Date(), refresh: Bool = true) async -> ModelPricing {
        guard prices.automaticUpdates else { return prices.applying(to: bundled) }
        if cached == nil {
            cached = loadCache() ?? bundled
            if let data = read(cacheURL?.appendingPathExtension("checked"), limit: 64) {
                checkedAt = try? JSONDecoder().decode(Date.self, from: data)
            }
        }
        if refresh {
            if let pending { return prices.applying(to: await pending.value) }
            if let checkedAt, (0..<86_400).contains(now.timeIntervalSince(checkedAt)) {
                return prices.applying(to: cached ?? bundled)
            }
            let task = Task { await update(now: now) }
            pending = task
            cached = await task.value
            pending = nil
        }
        return prices.applying(to: cached ?? bundled)
    }

    private func update(now: Date) async -> ModelPricing {
        // Persist failed attempts separately so a restart cannot cause a retry loop or evict good data.
        checkedAt = now
        if let cacheURL, let date = try? JSONEncoder().encode(now) {
            try? PrivateFile.write(date, to: cacheURL.appendingPathExtension("checked"))
        }
        guard let data = try? await fetch(), data.count <= Self.downloadLimit,
              let catalog = try? PricingCatalogCodecs.catalogFromLiteLLM(data), catalog.entries.count <= 20_000,
              let compact = try? PricingCatalogCodecs.compactData(from: catalog), compact.count <= Self.cacheLimit
        else { return cached ?? bundled }
        if let cacheURL { try? PrivateFile.write(compact, to: cacheURL) }
        return merged(catalog, data: compact)
    }

    private func read(_ url: URL?, limit: Int) -> Data? {
        guard let url, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }

    private func loadCache() -> ModelPricing? {
        guard let data = read(cacheURL, limit: Self.cacheLimit),
              let catalog = try? PricingCatalogCodecs.catalogFromCompact(data),
              (1...20_000).contains(catalog.entries.count),
              catalog.entries.allSatisfy({ (1...256).contains($0.key.utf8.count) && $0.value.validFeedRates })
        else { return nil }
        return merged(catalog, data: data)
    }

    private func merged(_ catalog: PricingCatalog, data: Data) -> ModelPricing {
        var supplement = bundled.supplement
        // Keep curated tiers if the public feed has only a partial entry.
        for (key, base) in bundled.supplement.pricing {
            let id = key.hasPrefix("gemini-") ? "gemini/" + key : key
            guard var entry = catalog.entries[id], entry.cacheReadIsExplicit else { continue }
            let tiers: [KeyPath<ModelRates, Double?>] = [
                \.inputAbove200kPerMillion, \.outputAbove200kPerMillion,
                \.cacheReadAbove200kPerMillion, \.cacheWriteAbove200kPerMillion,
            ]
            guard tiers.allSatisfy({ tier in
                base[keyPath: tier] == nil || (entry.longContextThresholdTokens == base.longContextThresholdTokens
                    && entry[keyPath: tier] != nil)
            }) else { continue }
            if entry.fastMultiplier == 1 { entry.fastMultiplier = base.fastMultiplier }
            supplement.pricing[key] = entry
        }
        return ModelPricing(supplement: supplement, primary: bundled.primary.merging(catalog),
                            secondary: bundled.secondary, revision: bundled.revision + "/tiers-v2" + UsagePrices.fingerprint(data))
    }

    private static func download() async throws -> Data {
        #if os(macOS)
        // The public LiteLLM feed exceeds the 2 MiB provider cap. Keep this larger allowance
        // confined to one fixed, unauthenticated URL and limit decompressed bytes as they arrive.
        let url = URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url), delegate: NoRedirectsDelegate())
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= Int64(downloadLimit)
        else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < downloadLimit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
        #else
        // The app only ships on macOS. FoundationNetworking lacks streaming URLSession.AsyncBytes.
        throw URLError(.unsupportedURL)
        #endif
    }
}

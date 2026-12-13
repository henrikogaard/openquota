import Foundation
import Synchronization

/// Adapted from OpenUsage (MIT; bundled OpenUsage-LICENSE.txt). Immutable rate snapshot.
/// User-defined model IDs and aliases take precedence over the catalogs.
///
/// Resolution for a model name:
/// 1. Supplement alias rules rewrite the slug to a canonical key (raw name kept as fallback).
/// 2. Supplement pricing (exact) — Cursor-native models live here.
/// 3. LiteLLM exact.
/// 4. `-fast` suffix: price the base model and scale by its fast multiplier; if no multiplier or
///    exact fast entry exists, leave it unpriced instead of silently using standard-speed rates.
/// 5. LiteLLM fuzzy (boundary-aware substring matching, for non-fast slugs only).
/// 6. models.dev exact — id-level gap-filler only. models.dev aggregates resellers under near-
///    identical bare ids (`glm-5-2` vs `glm-5.2`) with diverging rates, so fuzzy matching against
///    it risks wrong dollars; unknown slug variants stay unpriced (and visibly flagged) instead.
public final class ModelPricing: Sendable {
    let supplement: PricingSupplement
    /// LiteLLM `model_prices_and_context_window.json` (bundled snapshot merged with fetched data).
    let primary: PricingCatalog
    /// models.dev `api.json` — gap-filler for models LiteLLM misses (e.g. `grok-build-0.1`).
    let secondary: PricingCatalog
    public let revision: String
    private let prices: UsagePrices

    init(supplement: PricingSupplement, primary: PricingCatalog, secondary: PricingCatalog,
         revision: String? = nil, prices: UsagePrices = UsagePrices()) {
        self.supplement = supplement
        self.primary = primary
        self.secondary = secondary
        self.prices = prices
        self.revision = revision ?? [
            supplement.updatedAt ?? Self.revision(of: PricingCatalog(entries: supplement.pricing)),
            Self.revision(of: primary), Self.revision(of: secondary)
        ].joined(separator: "/")
    }

    private static func revision(of catalog: PricingCatalog) -> String {
        if let date = catalog.retrievedAt { return date }
        guard let compact = try? PricingCatalogCodecs.compactData(from: catalog) else { return "" }
        return UsagePrices.fingerprint(compact)
    }

    static let empty = ModelPricing(supplement: PricingSupplement(), primary: PricingCatalog(), secondary: PricingCatalog())

    /// Rates for `model`, or nil when no source can price it (excluded from the dollar total).
    func resolve(model: String) -> ModelRates? {
        resolveUncached(model: model)
    }

    /// The canonical pricing key for `model`, or the raw name when no alias matches.
    func canonicalName(for model: String) -> String {
        let target = prices.target(for: model)
        if prices.overrides[target] != nil { return target }
        let canonical = supplement.canonicalName(for: target) ?? target
        return prices.target(for: canonical)
    }

    /// The display family for a raw slug: its canonical key with the first matching suffix dropped
    /// (`-fast` for Cursor, `-preview` for Antigravity), so effort variants, display labels, and
    /// placeholder IDs share one breakdown row. Slugs no alias rule knows keep their raw name — a
    /// guess would silently merge unrelated models.
    func familyName(for model: String, stripping suffixes: [String]) -> String {
        let canonical = canonicalName(for: model)
        for suffix in suffixes where canonical.hasSuffix(suffix) {
            let base = String(canonical.dropLast(suffix.count))
            if !base.isEmpty { return base }
        }
        return canonical
    }

    /// Dollar cost of `tokens` for `model`, or nil when the model can't be priced. Aggregated sources
    /// can disable long-context tiers when they do not preserve individual request boundaries.
    func estimatedCostDollars(
        model: String,
        tokens: TokenBreakdown,
        applyLongContextRates: Bool = true
    ) -> Double? {
        guard let rates = resolve(model: model) else { return nil }
        return rates.costDollars(for: tokens, applyLongContextRates: applyLongContextRates)
    }

    private func resolveUncached(model: String) -> ModelRates? {
        let canonical = canonicalName(for: model)
        if canonical != model { return lookup(canonical) ?? (prices.overrides[model] == nil ? lookup(model) : nil) }
        return lookup(model)
    }

    func customRates(_ name: String) -> ModelRates? {
        guard case let .rates(input, output, read, write) = prices.overrides[name] else { return nil }
        return ModelRates(inputPerMillion: input, outputPerMillion: output,
                          cacheWritePerMillion: write, cacheReadPerMillion: read, isCustom: true)
    }

    /// The secondary catalog is consulted only after the whole primary lookup misses, like ccusage —
    /// models.dev aggregates resellers whose rates can differ, so LiteLLM wins whenever it knows the
    /// model at all, and models.dev answers exact ids only (see the fuzzy note on the type).
    private func lookup(_ name: String) -> ModelRates? {
        if let custom = customRates(name) { return custom }
        if let entry = supplement.pricing[name] { return entry }
        if let exact = primary.findExact(name) { return exact.rates }
        if let fast = fastVariant(name) { return fast }
        if name.hasSuffix("-fast") { return secondary.findExact(name)?.rates }
        if let fuzzy = primary.findFuzzy(name) { return fuzzy.rates }
        if let exact = secondary.findExact(name) { return exact.rates }
        return nil
    }

    /// Prices `<base>-fast` slugs from their base entry when a fast multiplier is known. Returns
    /// nil when the multiplier is unknown; the caller may still accept an exact fast entry from
    /// models.dev, but never fuzzy-matches the standard-speed base rate.
    private func fastVariant(_ name: String) -> ModelRates? {
        guard name.hasSuffix("-fast") else { return nil }
        let base = String(name.dropLast("-fast".count))
        guard !base.isEmpty else { return nil }
        guard let (key, rates) = baseEntry(base) else { return nil }
        if rates.isCustom { return rates }
        let multiplier: Double
        if rates.fastMultiplier != 1 {
            multiplier = rates.fastMultiplier
        } else if let supplementMultiplier = supplement.fastMultiplier(for: key) ?? supplement.fastMultiplier(for: base) {
            multiplier = supplementMultiplier
        } else {
            return nil
        }
        return rates.scaled(by: multiplier)
    }

    private func baseEntry(_ base: String) -> (key: String, rates: ModelRates)? {
        if let custom = customRates(base) { return (base, custom) }
        if let entry = supplement.pricing[base] { return (base, entry) }
        return primary.findExact(base)
            ?? primary.findFuzzy(base)
            ?? secondary.findExact(base)
    }

    /// Many retained requests share a model. Cache misses too, to avoid repeating a full fuzzy
    /// catalog search for every unpriced row. Tiers still depend on the individual request.
    private enum SavingsRates: Sendable {
        case codex(CodexUsagePricing.RateResolution)
        case other(ModelRates?)
    }
    private let savingsRates = Mutex<[String: SavingsRates]>([:])

    func cacheSavings(for event: SpendEvent) -> Double {
        guard event.tokens.cacheRead > 0 else { return 0 }
        let key = event.provider.rawValue + "/" + event.model
        let rates = savingsRates.withLock { cache -> SavingsRates in
            if let cached = cache[key] { return cached }
            let value: SavingsRates
            if event.provider == .codex {
                value = .codex(CodexUsagePricing.resolveRates(pricing: self, model: event.model))
            } else {
                value = .other(resolve(model: event.model) ?? (event.provider == .claude ? nil
                    : resolve(model: event.model.replacingOccurrences(of: ".", with: "-"))))
            }
            if cache.count < 2_000 { cache[key] = value }
            return value
        }
        switch rates {
        case .codex(let resolution):
            guard let rates = resolution.rates else { return 0 }
            let prepared = CodexUsagePricing.prepare(rates: rates, model: resolution.rateModel,
                fastTier: resolution.isFastAlias ? resolution.hasBaseRates : event.fast,
                ultrafastTier: event.ultrafast && (!resolution.isFastAlias || resolution.hasBaseRates),
                at: event.timestamp)
            var tokens = event.tokens
            tokens.isFast = prepared.fastTier
            return prepared.rates.cacheSavings(for: tokens)
        case .other(let rates):
            return rates?.cacheSavings(for: event.tokens) ?? 0
        }
    }
}

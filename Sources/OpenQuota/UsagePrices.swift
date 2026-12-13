#if os(macOS)
import SwiftUI
import OpenQuotaCore

struct UsagePriceEditor: View {
    private enum Source { case catalog, custom, alias }
    @Environment(\.dismiss) private var dismiss
    let model: String
    let onSave: () -> Void
    @State private var prices = UsagePrices.current()
    @State private var source = Source.catalog
    @State private var target = ""
    @State private var fields = Fields()
    @State private var catalog: Fields?
    @State private var error: String?
    @State private var pendingSave: UsagePrices?

    var body: some View {
        VStack(spacing: 0) {
            Text(L("Model pricing", "Modellpriser"))
                .font(.title2.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.top, 16)
            Form {
                if !model.isEmpty { modelSection }
                Section {
                    Toggle(L("Update prices daily for all models", "Oppdater priser daglig for alle modeller"),
                           isOn: $prices.automaticUpdates)
                } footer: {
                    Text(L("Downloads public LiteLLM prices from GitHub during a scan. No model names or usage data are sent. Your prices take precedence.",
                           "Henter offentlige LiteLLM-priser fra GitHub ved skanning. Ingen modellnavn eller bruksdata sendes. Dine priser har forrang."))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .disabled(pendingSave != nil)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal).padding(.bottom, 8)
            }
            FormActions(primary: L("Save", "Lagre"), disabled: pendingSave != nil, action: save, cancel: {
                pendingSave = nil
                dismiss()
            })
        }
        .frame(width: 480, height: model.isEmpty ? 245 : 495)
        .onAppear {
            switch prices.overrides[model] {
            case .alias(let name): source = .alias; target = name
            case .rates: source = .custom; fields = Fields(prices.overrides[model])
            case nil: break
            }
        }
        .task(id: prices.automaticUpdates) {
            guard !model.isEmpty else { return }
            var defaults = prices
            _ = defaults.set(nil, for: model)
            let rates = await defaults.displayedRates(for: model)
            guard !Task.isCancelled else { return }
            catalog = rates.map { Fields($0) }
            if fields == Fields(), let catalog { fields = catalog }
        }
        .onChange(of: source) { error = nil }
        .task(id: pendingSave) {
            guard let updated = pendingSave else { return }
            if source == .alias, await updated.displayedRates(for: model) == nil {
                error = L("No price found for that alias.", "Fant ingen pris for dette aliaset.")
                pendingSave = nil
                return
            }
            guard !Task.isCancelled, pendingSave == updated else { return }
            updated.save()
            onSave()
            dismiss()
        }
    }

    private var modelSection: some View {
        Section {
            LabeledContent(L("Model", "Modell")) {
                Text(model).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(model)
            }
            Picker(L("Prices", "Priser"), selection: $source) {
                Text(L("Catalog", "Prisliste")).tag(Source.catalog)
                Text(L("Custom", "Egne")).tag(Source.custom)
                Text(L("Alias", "Alias")).tag(Source.alias)
            }
            .pickerStyle(.segmented)
            if source == .alias {
                TextField(L("Use prices from", "Bruk priser fra"), text: $target,
                          prompt: Text(L("Model ID", "Modell-ID")))
            } else if source == .custom || catalog != nil {
                Group {
                    price(L("Input", "Inndata"), $fields.input, catalog?.input)
                    price(L("Output", "Utdata"), $fields.output, catalog?.output)
                    price(L("Cache read", "Lesing fra hurtigbuffer"), $fields.read, catalog?.read)
                    price(L("Cache write", "Skriving til hurtigbuffer"), $fields.write, catalog?.write)
                }
                .monospacedDigit()
            } else {
                Text(L("No catalog price for this model.", "Modellen mangler pris i prislisten."))
                    .foregroundStyle(.secondary)
            }
            if source != .catalog {
                Button(L("Reset to catalog prices", "Tilbakestill til prislisten")) {
                    source = .catalog
                    fields = catalog ?? Fields()
                    target = ""
                }
            }
        } footer: {
            switch source {
            case .catalog:
                Text(L("Base rates in USD per million tokens.", "Grunnpriser i USD per million tokens."))
            case .custom:
                Text(L("USD per million tokens. These flat prices apply to every speed and context length. Blank cache prices use the input price.",
                       "USD per million tokens. Prisene gjelder for alle hastigheter og kontekstlengder. Tomme felt for hurtigbuffer bruker prisen for inndata."))
            case .alias:
                Text(L("Enter the exact ID of a priced model.", "Angi nøyaktig ID for en modell med pris."))
            }
        }
    }

    @ViewBuilder
    private func price(_ label: String, _ value: Binding<String>, _ base: String?) -> some View {
        if source == .custom {
            TextField(label, text: value).multilineTextAlignment(.trailing)
        } else {
            LabeledContent(label, value: base ?? "—")
        }
    }

    private func save() {
        var updated = prices
        let override: UsagePrices.Override?
        switch source {
        case .catalog: override = nil
        case .alias: override = .alias(target.trimmingCharacters(in: .whitespacesAndNewlines))
        case .custom:
            guard let rates = fields.rates else {
                error = L("Enter nonnegative input and output prices and check the cache prices.",
                          "Angi priser på minst null for inn- og utdata, og kontroller hurtigbufferprisene.")
                return
            }
            override = rates
        }
        guard model.isEmpty || updated.set(override, for: model) else {
            error = L("Check the model ID, alias and prices. Aliases cannot point back to themselves.",
                      "Kontroller modell-ID, alias og priser. Et alias kan ikke peke tilbake på seg selv.")
            return
        }
        pendingSave = updated
    }

    private struct Fields: Equatable {
        var input = "", output = "", read = "", write = ""

        init(_ override: UsagePrices.Override? = nil) {
            guard case let .rates(input, output, read, write) = override else { return }
            func text(_ value: Double) -> String {
                let number = String(value)
                return Localized.norwegian ? number.replacingOccurrences(of: ".", with: ",") : number
            }
            self.input = text(input)
            self.output = text(output)
            self.read = text(read)
            self.write = text(write)
        }

        var rates: UsagePrices.Override? {
            func number(_ value: String) -> Double? {
                Double(value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
            }
            guard let input = number(input), let output = number(output),
                  let read = read.isEmpty ? input : number(read),
                  let write = write.isEmpty ? input : number(write) else { return nil }
            return .rates(input: input, output: output, cacheRead: read, cacheWrite: write)
        }
    }
}
#endif

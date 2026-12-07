import SwiftUI
import AppKit
import TextuelKit
import MailCore
import Sanitizer

/// Panneau « Révéler la destination ».
struct LinkRevealView: View {
    @Bindable var model: AppModel
    var link: String
    @State private var resolution: LinkResolution?
    @State private var error: String?
    @State private var running = false
    @State private var task: Task<Void, Never>?
    @State private var verdict: ReputationList.Verdict?
    @State private var checking = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Révéler la destination", systemImage: "link.badge.plus").font(.title3.bold())
            Text(link).font(.callout.monospaced()).textSelection(.enabled).lineLimit(4)
            let analysis = LinkAnalyzer.analyze(link)
            if !analysis.warnings.isEmpty { WarningsBlock(warnings: analysis.warnings) }

            GroupBox {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Textuel va interroger les serveurs de redirection (requêtes HEAD, ou GET interrompu dès les en-têtes). La page finale n’est jamais ouverte ni téléchargée, aucun JavaScript n’est exécuté et l’URL n’est envoyée à aucun service tiers.")
                    Text("Attention : les serveurs de redirection contactés peuvent savoir que ce lien a été consulté, et voir votre adresse IP.")
                        .foregroundStyle(.orange)
                }
                .font(.caption)
            }

            if let resolution { ResultView(model: model, resolution: resolution) }
            if let verdict { ReputationResult(verdict: verdict) }
            if let error { Label(error, systemImage: "xmark.octagon").foregroundStyle(.red) }

            HStack {
                Button("Fermer") { task?.cancel(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if checking {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Vérifier la réputation") { checkReputation() }
                        .disabled(!model.settings.reputationCheckEnabled || model.reputation == nil)
                        .help(model.settings.reputationCheckEnabled
                              ? "Compare localement les domaines du lien (et des redirections déjà révélées) à la liste \(ReputationList.sourceName). Aucune URL n’est envoyée."
                              : "Activez « Vérifier la réputation des liens » dans Réglages › Sécurité.")
                        .accessibilityIdentifier("reveal.reputation")
                }
                if running {
                    ProgressView().controlSize(.small)
                    Button("Annuler") { task?.cancel() }
                } else {
                    Button(resolution == nil ? "Résoudre les redirections" : "Résoudre à nouveau") { start() }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("reveal.resolve")
                }
            }
        }
        .padding(20)
        .frame(minWidth: 620, minHeight: 300)
        .alert("Ouvrir ce lien dans le navigateur ?", isPresented: Binding(get: { model.linkToOpen != nil }, set: { if !$0 { model.linkToOpen = nil } }),
               presenting: model.linkToOpen) { req in
            Button("Ouvrir \(req.host)", role: .destructive) { model.confirmOpen(req) }
            Button("Annuler", role: .cancel) { model.linkToOpen = nil }
        } message: { req in
            Text("Domaine : \(req.host)\n\nURL complète :\n\(req.url)\n\nLe navigateur chargera la page et ses ressources. Textuel ne le fait jamais lui-même.")
        }
    }

    /// Domaines à vérifier : le lien, puis chaque étape de redirection déjà révélée.
    private func checkReputation() {
        var urls = [link]
        if let resolution {
            urls += resolution.hops.flatMap { [$0.source, $0.target].compactMap { $0 } }
            urls.append(resolution.finalURL)
        }
        let hosts = urls.compactMap { URL(string: $0)?.host?.lowercased() }
        checking = true
        error = nil
        Task {
            defer { checking = false }
            do { verdict = try await model.checkReputation(hosts: hosts) }
            catch { self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
    }

    private func start() {
        running = true
        error = nil
        let resolver = model.resolver()
        task = Task {
            do {
                let r = try await resolver.resolve(link)
                resolution = r
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "Résolution impossible."
            }
            running = false
        }
    }
}

private struct ResultView: View {
    @Bindable var model: AppModel
    var resolution: LinkResolution
    @State private var blocked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Chaîne de redirections").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(resolution.hops) { hop in
                        HStack(alignment: .top) {
                            Text("\(hop.statusCode)").font(.caption.monospaced().bold()).frame(width: 34, alignment: .leading)
                            VStack(alignment: .leading) {
                                Text(hop.source).font(.caption.monospaced()).textSelection(.enabled)
                                if let t = hop.target {
                                    Text("→ \(t)").font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .frame(maxHeight: 160)

            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                GridRow { Text("URL finale").foregroundStyle(.secondary); Text(resolution.finalURL).font(.callout.monospaced()).textSelection(.enabled) }
                GridRow { Text("Domaine final").foregroundStyle(.secondary); Text(resolution.finalHost ?? "?").bold() }
                GridRow { Text("Redirections").foregroundStyle(.secondary); Text("\(resolution.redirectCount)") }
                GridRow {
                    Text("Paramètres de suivi").foregroundStyle(.secondary)
                    Text(resolution.trackingParameters.isEmpty ? "aucun détecté" : resolution.trackingParameters.joined(separator: ", "))
                }
            }
            .font(.callout)
            if let stop = resolution.stopReason {
                Label(stop.errorDescription ?? "", systemImage: "hand.raised").foregroundStyle(.orange)
            }
            if !resolution.warnings.isEmpty { WarningsBlock(warnings: resolution.warnings) }

            HStack {
                Button("Copier l’URL finale") { copy(resolution.finalURL) }
                if !resolution.trackingParameters.isEmpty {
                    Button("Copier sans suivi") { copy(LinkAnalyzer.strippingTracking(resolution.finalURL)) }
                }
                if let host = resolution.finalHost {
                    Button(blocked ? "Domaine bloqué" : "Bloquer ce domaine") {
                        Task { await model.blockDomain(host); blocked = true }
                    }
                    .disabled(blocked)
                }
                Spacer()
                Button("Ouvrir…") { model.requestOpen(resolution.finalURL) }
                    .help("Ouvrir dans le navigateur, après confirmation explicite")
            }
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

/// Résultat de la vérification locale de réputation.
private struct ReputationResult: View {
    var verdict: ReputationList.Verdict

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !verdict.shared.isEmpty {
                Label("\(verdict.shared.joined(separator: ", ")) : service partagé (raccourcisseur ou hébergeur). La liste ne peut pas le juger : résolvez les redirections, puis vérifiez à nouveau la destination.",
                      systemImage: "info.circle")
                    .foregroundStyle(Theme.ochre)
            }
            if verdict.flagged.isEmpty && verdict.checked.count == verdict.shared.count {
                EmptyView()
            } else if verdict.flagged.isEmpty {
                Label("Aucun des \(verdict.checked.count) domaine(s) vérifié(s) ne figure dans la liste d’hameçonnage.", systemImage: "checkmark.shield")
                    .foregroundStyle(Theme.accent)
                Text("Cela ne garantit pas que le site soit sûr : une liste ne recense que les menaces déjà signalées.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Label("Signalé comme hameçonnage : \(verdict.flagged.joined(separator: ", "))", systemImage: "exclamationmark.octagon")
                    .foregroundStyle(Theme.clay).bold()
                Text("N’ouvrez pas ce lien et ne saisissez aucun identifiant.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Liste \(ReputationList.sourceName) du \(verdict.status.updatedAt.formatted(date: .abbreviated, time: .shortened)) · \(verdict.status.count.formatted()) domaines · comparaison locale")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
    }
}

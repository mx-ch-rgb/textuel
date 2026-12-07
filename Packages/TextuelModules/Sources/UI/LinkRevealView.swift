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
            if let error { Label(error, systemImage: "xmark.octagon").foregroundStyle(.red) }

            HStack {
                Button("Fermer") { task?.cancel(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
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
                Button("Vérifier la réputation") {}
                    .disabled(true)
                    .help("Désactivé : aucun service de réputation n’est configuré. Textuel n’envoie jamais d’URL à un service tiers par défaut.")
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

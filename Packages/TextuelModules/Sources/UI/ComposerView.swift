import SwiftUI
import TextuelKit

/// Rédaction en texte brut uniquement.
/// Volontairement : aucun bouton « Joindre », aucun sélecteur de fichier, aucun éditeur riche.
struct ComposerView: View {
    @Bindable var model: AppModel
    @State private var error: String?
    @State private var sending = false
    @State private var showCopies = false

    var body: some View {
        ZStack {
            GlassBackdrop()
            VStack(spacing: 12) {
                VStack(spacing: 0) {
                    fieldRow("De") {
                        Picker("De", selection: $model.draft.accountID) {
                            ForEach(model.accounts) { a in
                                Text("\(a.displayName) <\(a.emailAddress)>").tag(Optional(a.id))
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                        .accessibilityIdentifier("composer.from")
                        Spacer()
                    }
                    separator
                    fieldRow("À") {
                        TextField("À", text: $model.draft.to, prompt: Text("adresse@exemple.fr, …").foregroundStyle(.tertiary))
                            .accessibilityIdentifier("composer.to")
                        Button(showCopies ? "Masquer Cc/Cci" : "Cc/Cci") { withAnimation(.snappy) { showCopies.toggle() } }
                            .buttonStyle(.plain).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }
                    if showCopies || !model.draft.cc.isEmpty || !model.draft.bcc.isEmpty {
                        separator
                        fieldRow("Cc") { TextField("Cc", text: $model.draft.cc, prompt: Text("")) }
                        separator
                        fieldRow("Cci") { TextField("Cci", text: $model.draft.bcc, prompt: Text("")) }
                    }
                    separator
                    fieldRow("Objet") {
                        TextField("Objet", text: $model.draft.subject, prompt: Text("Objet du message"))
                            .font(.body.weight(.semibold))
                            .accessibilityIdentifier("composer.subject")
                    }
                }
                .textFieldStyle(.plain)
                .padding(.horizontal, 16).padding(.vertical, 4)
                .glassSurface(cornerRadius: 20)

                PlainTextEditor(text: $model.draft.body, monospaced: model.settings.monospacedBody,
                                fontSize: model.settings.fontSize, transparent: true)
                    .frame(minHeight: 200)
                    .padding(.horizontal, 6).padding(.vertical, 10)
                    .glassSurface(cornerRadius: 22)

                HStack(spacing: 10) {
                    HStack(spacing: 7) {
                        TextCaret(height: 13)
                        Text("Texte brut uniquement · aucune pièce jointe · aucun suivi")
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .glassCapsule()
                    Spacer()
                    if let error { Text(error).font(.caption).foregroundStyle(.red).lineLimit(2) }
                    Button("Annuler") { model.cancelDraft() }
                        .secondaryGlassButton()
                        .controlSize(.large)
                        .keyboardShortcut(.cancelAction)
                    Button {
                        sending = true
                        Task {
                            error = await model.send()
                            sending = false
                        }
                    } label: {
                        if sending { ProgressView().controlSize(.small) } else { Label("Envoyer", systemImage: "paperplane.fill") }
                    }
                    .primaryGlassButton()
                    .controlSize(.large)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(sending)
                    .accessibilityIdentifier("composer.send")
                }
            }
            .padding(16)
        }
        .navigationTitle(model.draft.subject.isEmpty ? "Nouveau message" : model.draft.subject)
        .accessibilityIdentifier("composer")
    }

    private var separator: some View {
        Rectangle().fill(.secondary.opacity(0.18)).frame(height: 1)
    }

    private func fieldRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.callout).foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
            content()
        }
        .padding(.vertical, 9)
    }
}

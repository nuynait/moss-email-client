import MossMailCore
import SwiftUI

/// Settings → Signatures (DESIGN.md §38): the account's signatures, which one is the default, whether new drafts
/// start with it, and whether agents may see them (`mossmail signatures`).
struct SignaturesPanel: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @FocusState private var focus: AppModel.SignatureField?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let a = mail.account {
                Text("for \(a.email) · stored with the account in the data folder")
                    .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
                    .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 6)
                toggle(0, "Insert in new drafts", model.signatures.insertInNewDrafts,
                       "new email, reply and forward start with the default signature · drafts by agents never do (they sign themselves)")
                toggle(1, "Share with agents", model.signatures.shareWithAgents,
                       "mossmail signatures lists them, so the Gmail skill signs emails the way you do")
                Text("SIGNATURES").font(Theme.mono(12, .semibold)).tracking(1.2).foregroundStyle(Theme.faint)
                    .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 8)
                if model.signatures.signatures.isEmpty {
                    HStack(spacing: 10) { KeyCap("a"); Text("add a signature").foregroundStyle(Theme.amber) }
                        .padding(.horizontal, 18).padding(.vertical, 10)
                }
                ForEach(Array(model.signatures.signatures.enumerated()), id: \.element.id) { i, sig in
                    signatureRow(i, sig)
                }
            } else {
                Text("sign in first: signatures belong to the account").foregroundStyle(Theme.dimmer).padding(18)
            }
        }
        .font(Theme.mono(13))
        .onAppear { model.loadSignatures() }
        .onChange(of: model.signatureEditing) { _, f in DispatchQueue.main.async { focus = f } }
    }

    private func toggle(_ row: Int, _ title: String, _ on: Bool, _ note: String) -> some View {
        let selected = model.signaturesRow == row
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(selected ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 28, alignment: .leading)
            Text(title).font(Theme.mono(13.5, selected ? .semibold : .regular)).foregroundStyle(selected ? Theme.bright : Theme.text)
                .frame(width: 220, alignment: .leading)
            Text(on ? "[on] " : "[off]").foregroundStyle(on ? Theme.green : Theme.dimmer).frame(width: 60, alignment: .leading)
            Text(note).foregroundStyle(Theme.dimmer).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(selected ? Theme.panelRaised.opacity(0.55) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { model.signaturesRow = row }
    }

    private func signatureRow(_ i: Int, _ sig: Signature) -> some View {
        let row = i + 2
        let selected = model.signaturesRow == row
        let isDefault = model.signatures.defaultSignature?.id == sig.id
        let editing = selected ? model.signatureEditing : nil
        return HStack(alignment: .top, spacing: 0) {
            Text(selected ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 28, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                if editing == .name {
                    TextField("name", text: binding(i, \.name))
                        .textFieldStyle(.plain).font(Theme.mono(13.5, .semibold)).foregroundStyle(Theme.bright)
                        .focused($focus, equals: .name)
                } else {
                    Text(sig.name.isEmpty ? "(no name)" : sig.name)
                        .font(Theme.mono(13.5, selected ? .semibold : .regular)).foregroundStyle(selected ? Theme.bright : Theme.text)
                }
                if isDefault { Text("default").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.amber) }
            }
            .frame(width: 220, alignment: .leading)
            Group {
                if editing == .text {
                    TextEditor(text: binding(i, \.text))
                        .font(Theme.mono(13)).foregroundStyle(Theme.bright)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 110, maxHeight: 220)
                        .padding(6)
                        .background(Color(hex: 0x0C0D0A))
                        .overlay(Rectangle().stroke(Theme.amber.opacity(0.6), lineWidth: 1))
                        .focused($focus, equals: .text)
                } else {
                    Text(sig.text.isEmpty ? "(empty · ↩ to write it)" : sig.text)
                        .foregroundStyle(sig.text.isEmpty ? Theme.faint : Theme.text).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .frame(maxWidth: 560, alignment: .leading)
                        .overlay(Rectangle().stroke(Theme.border, lineWidth: 1))
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(selected ? Theme.panelRaised.opacity(0.55) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { model.signaturesRow = row }
    }

    private func binding(_ i: Int, _ key: WritableKeyPath<Signature, String>) -> Binding<String> {
        Binding(get: { model.signatures.signatures.indices.contains(i) ? model.signatures.signatures[i][keyPath: key] : "" },
                set: { if model.signatures.signatures.indices.contains(i) { model.signatures.signatures[i][keyPath: key] = $0 } })
    }
}

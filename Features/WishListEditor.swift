import SwiftUI

struct WishListEditor: View {
    @EnvironmentObject private var sync: CloudSync
    @Environment(\.dismiss) private var dismiss
    let group: GiftGroup
    let person: Person
    @State private var wishes: [WishItem] = []

    var body: some View {
        NavigationStack {
            Form {
                ForEach($wishes) { $w in
                    Section {
                        TextField("Gift idea", text: $w.text, axis: .vertical)
                        TextField("Link (optional)", text: $w.link)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
                .onDelete { wishes.remove(atOffsets: $0) }

                Button { wishes.append(WishItem(text: "")) } label: {
                    Label("Add another gift idea", systemImage: "plus")
                }
            }
            .navigationTitle("Your wish list")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        sync.setWishes(wishes.map(splitPastedLink), for: person, in: group)
                        dismiss()
                    }
                }
            }
            .onAppear {
                wishes = person.wishes.isEmpty ? [WishItem(text: "")] : person.wishes
            }
        }
    }

    /// Pasted share text like "Cozy socks https://amzn.to/x" becomes idea + link.
    private func splitPastedLink(_ w: WishItem) -> WishItem {
        guard w.link.isEmpty,
              let range = w.text.range(of: #"https?://\S+"#, options: .regularExpression) else { return w }
        var out = w
        out.link = String(w.text[range])
        out.text = w.text.replacingCharacters(in: range, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return out
    }
}

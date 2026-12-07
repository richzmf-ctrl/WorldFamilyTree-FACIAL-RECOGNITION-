import SwiftUI

struct MoreView: View {
    @EnvironmentObject var store: TreeStore
    @State private var export: ExportFile?
    @State private var confirmErase = false

    var body: some View {
        NavigationStack {
            List {
                Section("You") {
                    if let home = store.homePerson {
                        NavigationLink(value: Route.person(home.id)) { PersonRow(person: home, showRelationship: false) }
                    }
                    NavigationLink("Change home person") {
                        PersonPickerView(title: "Who are you?") { p in store.setHome(p.id) }
                    }
                }
                Section("Your World Family Tree") {
                    stat("People", store.data.people.count)
                    stat("Surnames", store.surnameCount)
                    stat("Famous connections", store.famousPeople.count)
                    stat("Relatives with tagged faces", store.taggedPeopleCount)
                    stat("DNA matches", store.data.dnaMatches.count)
                    stat("Jarvis findings", store.data.findings.count)
                }
                Section {
                    Button { export = store.exportGEDCOMFile() } label: {
                        Label("Export tree as GEDCOM", systemImage: "square.and.arrow.up")
                    }
                    .disabled(store.data.people.isEmpty)
                }
                Section("Privacy") {
                    Text("Your tree, photos and face data stay on this iPhone. Faces are only matched against relatives you tag yourself. Face recognition (dlib face_recognition models) runs entirely on the device. Jarvis sends names, years and places of deceased people in your tree to the public WikiTree and Wikidata APIs to find their records; people who may be living are never searched.")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                Section {
                    Button("Erase all data", role: .destructive) { confirmErase = true }
                }
                Section {
                    Text("World Family Tree 1.0").font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle("More")
            .sheet(item: $export) { file in ShareSheet(items: [file.url]) }
            .confirmationDialog("Erase your entire tree, faces and DNA matches?", isPresented: $confirmErase, titleVisibility: .visible) {
                Button("Erase everything", role: .destructive) { store.eraseAll() }
            }
            .appDestinations()
        }
    }

    private func stat(_ title: String, _ value: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(value)").monospacedDigit().foregroundColor(.secondary)
        }
    }
}

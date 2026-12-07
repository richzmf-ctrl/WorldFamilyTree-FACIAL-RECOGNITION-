import SwiftUI
import UIKit

extension Binding where Value == String? {
    var orEmpty: Binding<String> {
        Binding<String>(
            get: { self.wrappedValue ?? "" },
            set: { self.wrappedValue = $0.isEmpty ? nil : $0 }
        )
    }
}

struct Avatar: View {
    @EnvironmentObject var store: TreeStore
    let person: Person
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let img = store.portrait(for: person.id) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                ZStack {
                    Circle().fill(color.gradient)
                    Text(person.initials)
                        .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(alignment: .bottomTrailing) {
            if person.isFamous {
                Image(systemName: "star.circle.fill")
                    .font(.system(size: size * 0.32))
                    .foregroundStyle(.yellow, .black)
            }
        }
    }

    private var color: Color {
        switch person.sex {
        case .male: return .blue
        case .female: return .pink
        case .unknown: return .gray
        }
    }
}

struct ConfidenceBar: View {
    let value: Int

    var color: Color {
        if value >= 85 { return .green }
        if value >= 65 { return .orange }
        return .red
    }

    var body: some View {
        HStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.2))
                    Capsule().fill(color).frame(width: geo.size.width * CGFloat(min(100, max(0, value))) / 100)
                }
            }
            .frame(height: 6)
            Text("\(value)%")
                .font(.caption.monospacedDigit().bold())
                .foregroundColor(color)
                .frame(width: 40, alignment: .trailing)
        }
    }
}

struct PersonRow: View {
    @EnvironmentObject var store: TreeStore
    let person: Person
    var showRelationship = true

    var body: some View {
        HStack(spacing: 12) {
            Avatar(person: person, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.fullName).font(.headline).lineLimit(1)
                HStack(spacing: 6) {
                    if !person.lifespan.isEmpty { Text(person.lifespan) }
                    if let place = person.birthPlace, !place.isEmpty { Text("· " + place).lineLimit(1) }
                }
                .font(.caption)
                .foregroundColor(.secondary)
                if person.isFamous, let d = person.famousDescription, !d.isEmpty {
                    Text(d).font(.caption2).foregroundColor(.orange).lineLimit(1)
                }
                if showRelationship, let rel = store.relationshipLabel(to: person.id) {
                    Text(rel).font(.caption).foregroundColor(.accentColor).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct PersonPickerView: View {
    @EnvironmentObject var store: TreeStore
    @Environment(\.dismiss) private var dismiss
    var title = "Choose person"
    var exclude: Set<UUID> = []
    let onPick: (Person) -> Void
    @State private var search = ""

    var body: some View {
        List {
            ForEach(store.search(search).filter { !exclude.contains($0.id) }.prefix(500)) { p in
                Button {
                    onPick(p)
                    dismiss()
                } label: {
                    PersonRow(person: p)
                }
                .buttonStyle(.plain)
            }
        }
        .searchable(text: $search, prompt: "Search your tree")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

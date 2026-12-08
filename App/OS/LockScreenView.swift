import SwiftUI
import EarthwatchCore

struct LockScreenView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var observatory: Observatory
    @State private var error: String?
    @State private var authenticating = false
    @State private var setupName = ""

    var body: some View {
        VStack(spacing: 18) {
            Spacer().frame(height: 40)
            Image(systemName: "lock.fill").font(.title2).foregroundStyle(.white.opacity(0.85))
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                VStack(spacing: 2) {
                    Text(ctx.date, format: .dateTime.weekday(.wide).month().day()).font(.title3.weight(.medium))
                    Text(ctx.date, format: .dateTime.hour().minute()).font(.system(size: 86, weight: .thin, design: .rounded))
                }
                .foregroundStyle(.white)
            }
            HStack(spacing: 12) {
                LockWidget(symbol: "timer", title: "Next refresh", value: observatory.scheduler.countdownText(now: observatory.now))
                LockWidget(symbol: "person.3.fill", title: "Family", value: "\(model.tree.persons.count)")
                LockWidget(symbol: "exclamationmark.triangle.fill", title: "Hazards", value: "\(observatory.hazards.count)")
            }
            .padding(.horizontal)
            Spacer()
            if model.owner == nil {
                VStack(spacing: 10) {
                    Text("Welcome to EARTHWATCH OS").font(.headline)
                    Text("Your family data never leaves this iPhone. Enter your name to create the owner profile.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    TextField("Your full name", text: $setupName).textFieldStyle(.roundedBorder).textContentType(.name)
                }
                .ewCard()
                .padding(.horizontal)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(EW.red) }
            Button {
                Task { await unlock() }
            } label: {
                Label(authenticating ? "Authenticating…" : "Unlock with \(OwnerAuthentication.biometryName)", systemImage: "faceid")
                    .font(.headline)
                    .padding(.horizontal, 26).padding(.vertical, 14)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .disabled(authenticating || (model.owner == nil && setupName.trimmingCharacters(in: .whitespaces).isEmpty))
            Text("ZMF EARTHWATCH AI · V0.3.0").font(.caption2).foregroundStyle(.white.opacity(0.4)).padding(.bottom, 24)
        }
        .foregroundStyle(.white)
    }

    private func unlock() async {
        authenticating = true
        defer { authenticating = false }
        if model.settings.requireOwnerAuth, let message = await OwnerAuthentication.authenticate() {
            error = message
            return
        }
        if model.owner == nil { model.ensureOwnerProfile(name: setupName) }
        error = nil
        model.isLocked = false
    }
}

struct LockWidget: View {
    let symbol: String
    let title: String
    let value: String
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(EW.cyan)
            Text(value).font(.headline.monospacedDigit())
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

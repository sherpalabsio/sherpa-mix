import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @AppStorage("server") private var savedServer = ""
    @AppStorage("token") private var savedToken = ""
    @AppStorage("mobileData") private var mobileData = false
    @AppStorage("removeAfterDays") private var removeAfterDays = 7
    @State private var server = ""
    @State private var token = ""
    @State private var saved = false

    var body: some View {
        VStack(spacing: 0) {
            Header(title: "Settings")
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 0) {
                        SpacedLabel(text: "Server", size: 10).padding(.bottom, 6)
                        field("Address") {
                            TextField("mix.example.com", text: $server)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                        }
                        field("Password") { SecureField("", text: $token) }
                        Button(saved ? "Saved" : "Save") {
                            savedServer = server.trimmingCharacters(in: .whitespaces)
                            savedToken = token.trimmingCharacters(in: .whitespaces)
                            saved = true
                            Task { await store.sync() }
                        }
                        .buttonStyle(BlockButtonStyle())
                        .padding(.top, 12)
                        if let error = store.error, saved {
                            Text(error).font(Theme.text(11, .semibold)).foregroundStyle(Theme.soft).padding(.top, 8)
                        }
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        SpacedLabel(text: "On this phone", size: 10).padding(.bottom, 6)
                        row {
                            Text("Stored").font(Theme.text(14, .semibold))
                            Spacer()
                            Text("\(store.stored.count) videos · \(ByteCountFormatter.string(fromByteCount: store.stored.bytes, countStyle: .file))")
                                .font(Theme.text(13)).foregroundStyle(Theme.soft)
                        }
                        row {
                            Toggle(isOn: $mobileData) { Text("Download on mobile data").font(Theme.text(14, .semibold)) }
                                .toggleStyle(InkToggleStyle())
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Remove audio after listening").font(Theme.text(14, .semibold))
                            HStack(spacing: 20) {
                                choice("Right away", 0)
                                choice("After 7 days", 7)
                                choice("Never", -1)
                            }
                        }
                        .padding(.vertical, 12)
                        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 24)
            }
        }
        .foregroundStyle(Theme.ink)
        .onAppear {
            server = savedServer
            token = savedToken
        }
        .onChange(of: server) { saved = false }
        .onChange(of: token) { saved = false }
    }

    private func field(_ label: String, @ViewBuilder input: () -> some View) -> some View {
        row {
            Text(label).font(Theme.text(14, .semibold)).frame(width: 84, alignment: .leading)
            input().font(Theme.text(14)).foregroundStyle(Theme.soft)
        }
    }

    private func row(@ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 12, content: content)
            .frame(minHeight: 46)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func choice(_ label: String, _ days: Int) -> some View {
        Button { removeAfterDays = days } label: {
            SpacedLabel(text: label, active: removeAfterDays == days, size: 10, tracking: 2)
        }
        .buttonStyle(.plain)
    }
}

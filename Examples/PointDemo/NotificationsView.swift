import SwiftUI
import PointSource

struct NotificationsView: View {
    @State private var email = true
    @State private var push = false
    @State private var digest = "Weekly"

    var body: some View {
        Form {
            Section("Channels") {
                Toggle("Email notifications", isOn: $email).point("email-toggle")
                Toggle("Push notifications", isOn: $push).point("push-toggle")
            }
            Section("Digest") {
                Picker("Send a digest", selection: $digest) {
                    Text("Daily").tag("Daily")
                    Text("Weekly").tag("Weekly")
                    Text("Never").tag("Never")
                }
                .point("digest-picker")
                Text("Digests summarise activity you missed.").foregroundStyle(.secondary).point("digest-help")
            }
            HStack {
                Spacer()
                Button("Save") {}.buttonStyle(.borderedProminent).point("notifications-save")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Notifications")
    }
}

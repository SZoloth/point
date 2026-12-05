import SwiftUI
import TackSource

struct NotificationsView: View {
    @State private var email = true
    @State private var push = false
    @State private var digest = "Weekly"

    var body: some View {
        Form {
            Section("Channels") {
                Toggle("Email notifications", isOn: $email).tack("email-toggle")
                Toggle("Push notifications", isOn: $push).tack("push-toggle")
            }
            Section("Digest") {
                Picker("Send a digest", selection: $digest) {
                    Text("Daily").tag("Daily")
                    Text("Weekly").tag("Weekly")
                    Text("Never").tag("Never")
                }
                .tack("digest-picker")
                Text("Digests summarise activity you missed.").foregroundStyle(.secondary).tack("digest-help")
            }
            HStack {
                Spacer()
                Button("Save") {}.buttonStyle(.borderedProminent).tack("notifications-save")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Notifications")
    }
}

import SwiftUI
import TackSource

struct ProfileView: View {
    @State private var name = "Ada Lovelace"
    @State private var email = "ada@example.com"
    @State private var bio = ""

    var body: some View {
        Form {
            Section("Your profile") {
                TextField("Full name", text: $name).tack("name")
                TextField("Email", text: $email).tack("email")
                TextField("Short bio", text: $bio).tack("bio")
            }
            Section("Avatar") {
                HStack {
                    Image(systemName: "person.crop.circle.fill").font(.largeTitle).tack("avatar")
                    Button("Upload photo") {}.tack("upload")
                    Button("Remove") {}.tack("remove-avatar")
                }
            }
            HStack {
                Spacer()
                Button("Cancel") {}.tack("profile-cancel")
                Button("Save") {}.buttonStyle(.borderedProminent).tack("profile-save")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Profile")
    }
}

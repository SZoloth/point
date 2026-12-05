import SwiftUI
import PointSource

struct ProfileView: View {
    @State private var name = "Ada Lovelace"
    @State private var email = "ada@example.com"
    @State private var bio = ""

    var body: some View {
        Form {
            Section("Your profile") {
                TextField("Full name", text: $name).point("name")
                TextField("Email", text: $email).point("email")
                TextField("Short bio", text: $bio).point("bio")
            }
            Section("Avatar") {
                HStack {
                    Image(systemName: "person.crop.circle.fill").font(.largeTitle).point("avatar")
                    Button("Upload photo") {}.point("upload")
                    Button("Remove") {}.point("remove-avatar")
                }
            }
            HStack {
                Spacer()
                Button("Cancel") {}.point("profile-cancel")
                Button("Save") {}.buttonStyle(.borderedProminent).point("profile-save")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Profile")
    }
}

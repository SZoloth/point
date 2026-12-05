import AppKit
import SwiftUI
import PointSource

@main
struct DemoApp: App {
    init() { NSApplication.shared.setActivationPolicy(.regular) }

    var body: some Scene {
        WindowGroup("Point Demo") {
            RootView()
                .frame(minWidth: 760, minHeight: 520)
        }
    }
}

enum Pane: String, CaseIterable, Identifiable {
    case profile = "Profile", notifications = "Notifications", billing = "Billing"
    var id: String { rawValue }
}

struct RootView: View {
    @State private var pane: Pane? = .profile

    var body: some View {
        NavigationSplitView {
            List(selection: $pane) {
                ForEach(Pane.allCases) { p in
                    Text(p.rawValue).tag(p).point("sidebar-\(p.rawValue)")
                }
            }
            .navigationSplitViewColumnWidth(180)
        } detail: {
            switch pane ?? .profile {
            case .profile: ProfileView()
            case .notifications: NotificationsView()
            case .billing: BillingView()
            }
        }
    }
}

import SwiftUI
import AppKit

struct AccessDetailsView: View {
    @EnvironmentObject var store: OrbitStore
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Disk access").font(.title2.weight(.semibold))
            Text("Orbit started scanning automatically. macOS prevents access to some protected folders until you allow it. In System Settings → Privacy & Security → Full Disk Access, enable Orbit, then return and rescan. Other failures can come from missing files, disconnected volumes, or filesystem permissions.").foregroundStyle(.secondary)
            Text("\(store.inaccessibleCount) inaccessible locations. Showing up to 200 details.").font(.caption)
            List(store.accessIssues) { issue in
                VStack(alignment: .leading, spacing: 5) {
                    Text(issue.path).font(.system(size: 12, weight: .medium)).textSelection(.enabled)
                    Text(issue.reason).font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 4)
            }.frame(height: 300)
            HStack {
                Button("Open System Settings") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app")) }
                Spacer()
                Button("Done") { store.showAccessDetails = false }.keyboardShortcut(.cancelAction)
                Button("Rescan") { store.showAccessDetails = false; store.scan(store.root.url) }.disabled(store.scanning)
            }
        }.padding(28).frame(width: 740)
    }
}

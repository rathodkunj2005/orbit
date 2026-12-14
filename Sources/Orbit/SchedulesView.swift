import SwiftUI

struct SchedulesView: View {
    @EnvironmentObject var store: OrbitStore
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Scheduled cleanup").font(.title2.weight(.semibold))
            Text("A fixed list of reviewed files. Changed files are skipped. Your Mac must be logged in; macOS runs missed calendar jobs after waking.").foregroundStyle(.secondary)
            if store.jobs.isEmpty {
                ContentUnavailableView("No scheduled cleanups", systemImage: "calendar.badge.clock", description: Text("Queue files, open Cleanup queue, and enable scheduling.")).frame(height: 260)
            } else {
                List(store.jobs.sorted { $0.date < $1.date }) { job in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { Text(job.date.formatted()).fontWeight(.semibold); Spacer(); Button(job.result == nil ? "Cancel schedule" : "Remove record") { store.cancelJob(job.id) } }
                        Text("\(job.files.count) files · \(sizeString(job.bytes))").font(.caption).foregroundStyle(.secondary)
                        if let result = job.result { Text(result).font(.caption).textSelection(.enabled) }
                        DisclosureGroup("Review file list") {
                            ForEach(job.files) { file in Text(file.path).font(.caption).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                        }
                    }.padding(.vertical, 8)
                }.frame(height: 320)
            }
            HStack { Button("Refresh", action: store.refreshJobs); Spacer(); Button("Done") { store.showSchedules = false }.keyboardShortcut(.cancelAction) }
        }.padding(28).frame(width: 700)
    }
}

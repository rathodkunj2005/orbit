import SwiftUI
import AppKit
import QuickLook

struct ContentView: View {
    @EnvironmentObject var store: OrbitStore
    @State private var section = "Space explorer"
    @State private var previewURL: URL?
    @State private var confirmDuplicates = false
    var body: some View {
        HStack(spacing: 0) {
            ScrollView { sidebar.frame(minHeight: 740) }.frame(width: 218).background(.regularMaterial)
            Divider()
            VStack(spacing: 0) {
                toolbar
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        heading
                        if let usage = store.volume {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Disk: \(sizeString(usage.used)) used · \(sizeString(usage.free)) free · \(sizeString(usage.capacity)) capacity").font(.system(size: 13, weight: .medium)).monospacedDigit()
                                Text("The map shows logical file sizes. Sparse images, hard links and APFS clones can share or reserve space; map totals are not physical disk usage or guaranteed savings.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if store.inaccessibleCount > 0 {
                            HStack {
                                Label("\(store.inaccessibleCount) locations could not be read. Some folders may need Full Disk Access.", systemImage: "lock.trianglebadge.exclamationmark")
                                Spacer()
                                Button("Review access") { store.showAccessDetails = true }
                            }.font(.system(size: 12)).padding(12).background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }
                        if store.scanning {
                            Text(store.scanPath).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).help(store.scanPath)
                        }
                        if store.hasResults {
                        HStack(alignment: .top, spacing: 28) {
                            mapPanel.frame(maxWidth: .infinity)
                            folderPanel.frame(width: 310)
                        }
                        fileBrowser
                        } else {
                            ContentUnavailableView(store.restoringScan ? "Opening your saved scan…" : store.scanning ? "Reading your disk…" : "No scan results", systemImage: "internaldrive", description: Text(store.restoringScan ? "Your cleanup choices are preserved." : store.scanning ? "Orbit is scanning automatically. Real folders and their sizes will appear here." : "Rescan to try again. Protected folders may require Full Disk Access.")).frame(maxWidth: .infinity, minHeight: 350)
                        }
                    }.padding(30)
                }
                Divider()
                footer
            }.background(Color(nsColor: .windowBackgroundColor))
        }
        .tint(Color(red: 0.40, green: 0.34, blue: 0.79))
        .onAppear {
            store.startAutomaticScan()
            if let index = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > index + 1 {
                let path = CommandLine.arguments[index + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    guard let view = NSApp.windows.first?.contentView,
                          let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    if let data = bitmap.representation(using: .png, properties: [:]) { try? data.write(to: URL(fileURLWithPath: path)) }
                }
            }
        }
        .sheet(isPresented: $store.review) { ReviewView().environmentObject(store) }
        .sheet(isPresented: $store.showSchedules) { SchedulesView().environmentObject(store) }
        .sheet(isPresented: $store.showAdvisor, onDismiss: {
            if store.reviewAfterAdvisor { store.reviewAfterAdvisor = false; store.review = true }
        }) { AdvisorView().environmentObject(store) }
        .sheet(isPresented: $store.showAccessDetails) { AccessDetailsView().environmentObject(store) }
        .quickLookPreview($previewURL)
        .onChange(of: store.current.id) { store.cancelDuplicates() }
        .alert("Compare file contents?", isPresented: $confirmDuplicates) {
            Button("Cancel", role: .cancel) { }
            Button("Find Duplicates") { store.findDuplicates() }
        } message: { Text("Orbit compares the largest 10,000 files in this folder using SHA-256 hashes. This reads file contents and may download cloud placeholders. Nothing is deleted or selected automatically. Hard links are excluded.") }
        .alert("Orbit", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
    var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "circle.hexagongrid.fill").font(.system(size: 29)).foregroundStyle(.purple)
                Text("orbit").font(.system(size: 27, weight: .semibold, design: .rounded))
            }.padding(.top, 45).padding(.bottom, 38).padding(.horizontal, 24)
            Text("Workspace").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.bottom, 12)
            nav("Space explorer", "chart.pie") { section = "Space explorer"; store.filter = "All items" }
            nav("Large files", "doc.text.magnifyingglass") { section = "Large files"; store.filter = "Large files" }
            nav("Old files", "clock.arrow.circlepath") { section = "Old files"; store.filter = "Older than 90 days" }
            nav("Cleanup candidates", "sparkle.magnifyingglass") { section = "Cleanup candidates"; store.filter = "Cleanup candidates" }
            nav("Cleanup queue", "tray") { store.review = true }
            nav("Scheduled cleanup", "calendar.badge.clock") { store.refreshJobs(); store.showSchedules = true }
            nav("AI advisor", "sparkles") { store.showAdvisor = true }
            nav("Find duplicates", "doc.on.doc") { confirmDuplicates = true }
            Text("Locations").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.top, 32).padding(.bottom, 12)
            Button {
                store.trail = []; section = "Space explorer"; store.filter = "All items"
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "internaldrive").font(.system(size: 18)).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.root.name).fontWeight(.medium).lineLimit(1)
                        Text(store.scanning ? "Scanning…" : sizeString(store.root.bytes)).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Circle().fill(store.scanning ? .orange : .green).frame(width: 6, height: 6)
                }.padding(12).background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
            }.buttonStyle(.plain).padding(.horizontal, 14)
            Button(action: store.chooseFolder) { Label("Scan a folder…", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading).padding(12) }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.top, 5)
            Spacer()
            VStack(alignment: .leading, spacing: 10) {
                Label("Your files stay yours", systemImage: "lock.shield").font(.system(size: 12, weight: .medium))
                Text("Scanning stays on your Mac.\nAI advice uses your chosen CLI.").font(.system(size: 11)).foregroundStyle(.secondary).lineSpacing(4)
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading).background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10)).padding(14)
            HStack { Text("Orbit"); Spacer(); Text("v0.4.1") }.font(.system(size: 11)).foregroundStyle(.tertiary).padding(.horizontal, 24).padding(.bottom, 18)
        }.background(.regularMaterial)
    }
    func nav(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol).frame(width: 20)
                Text(title)
                Spacer()
                if title == "Cleanup queue", !store.queue.isEmpty { Text("\(store.queue.count)").font(.system(size: 11, weight: .medium)).padding(.horizontal, 6).padding(.vertical, 2).background(.primary.opacity(0.08), in: Capsule()) }
            }.font(.system(size: 13, weight: section == title ? .semibold : .regular)).padding(.horizontal, 12).frame(height: 39)
                .background(section == title ? Color.accentColor.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .foregroundStyle(section == title ? Color.accentColor : Color.primary.opacity(0.75))
        }.buttonStyle(.plain).padding(.horizontal, 12).padding(.bottom, 3)
    }
    var toolbar: some View {
        HStack(spacing: 14) {
            Button { if !store.trail.isEmpty { store.trail.removeLast() } } label: { Image(systemName: "chevron.left") }.disabled(store.trail.isEmpty).help("Go back (⌘[)")
            Button { store.trail = [] } label: { Label(store.root.name, systemImage: "internaldrive") }.buttonStyle(.plain).lineLimit(1)
            ForEach(Array(store.trail.suffix(2).enumerated()), id: \.element.id) { _, node in
                Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.tertiary)
                Text(node.name).lineLimit(1)
            }
            Spacer()
            Button(action: store.exportReport) { Image(systemName: "square.and.arrow.up") }.help("Export CSV report")
            Button(action: store.chooseFolder) { Label("Scan folder", systemImage: "viewfinder") }.buttonStyle(.borderedProminent)
        }.controlSize(.regular).font(.system(size: 12)).padding(.horizontal, 26).frame(height: 62)
    }
    var heading: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text(store.scanning ? "Scanning your Mac" : "Your Mac, mapped.").font(.system(size: 26, weight: .semibold, design: .rounded))
                Text(store.scanning ? "Progress is saved after each folder. Closing Orbit won’t erase this scan." : store.restoredSnapshot ? "Showing your saved scan from \(store.snapshotDate?.formatted() ?? "earlier"). Rescan when you want to refresh it." : "See what’s taking up room. Decide what’s worth keeping.").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            Spacer()
            if store.scanning {
                VStack(alignment: .trailing, spacing: 6) { ProgressView().controlSize(.small); Text("\(store.scannedCount.formatted()) items · \(sizeString(store.scanBytes))").font(.caption); Button("Stop scan", action: store.cancel) }
            } else {
                Button("Resume scan") { store.scan(store.root.url, resume: true) }.disabled(store.restoredSnapshot == false)
                Button(action: store.refreshCurrentFolder) { Label(store.trail.isEmpty ? "Rescan" : "Refresh folder", systemImage: "arrow.clockwise") }
            }
        }
    }
    var mapPanel: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Space map").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("Logical size").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            MapView(node: store.current, protectionRoot: store.root, select: store.navigate).frame(height: 290)
            Label("Click a segment to explore. Hover for details.", systemImage: "cursorarrow.rays").font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
    var folderPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { Text(store.current.name).font(.system(size: 15, weight: .semibold)).lineLimit(1); Spacer(); Image(systemName: "folder").foregroundStyle(.secondary) }.padding(.bottom, 8)
            Text("\(store.current.fileCount.formatted()) files · \(store.current.children.count) items").font(.system(size: 11)).foregroundStyle(.secondary).padding(.bottom, 20)
            ForEach(Array(store.current.sortedChildren.prefix(5).enumerated()), id: \.element.id) { index, node in
                Button { store.navigate(node) } label: {
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 3).fill(chartColors[index % chartColors.count]).frame(width: 9, height: 9)
                            Text(node.name).foregroundStyle(CleanupPolicy.canQueue(node, root: store.root) ? Color.primary : Color.red).lineLimit(1)
                            Spacer(minLength: 5)
                            Text(sizeString(node.bytes)).fontWeight(.medium)
                            Image(systemName: node.isDirectory ? "chevron.right" : "doc").font(.system(size: 9)).foregroundStyle(.tertiary)
                        }.font(.system(size: 12))
                        GeometryReader { proxy in
                            Capsule().fill(.primary.opacity(0.045))
                            Capsule().fill(chartColors[index % chartColors.count].opacity(0.65)).frame(width: max(2, proxy.size.width * Double(node.bytes) / Double(max(1, store.current.bytes))))
                        }.frame(height: 3)
                    }.padding(.vertical, 9)
                }.buttonStyle(.plain)
            }
            if store.current.children.count > 5 { Text("+ \(store.current.children.count - 5) more items below").font(.caption).foregroundStyle(.secondary).padding(.top, 8) }
        }.padding(20).background(.background, in: RoundedRectangle(cornerRadius: 14)).overlay(RoundedRectangle(cornerRadius: 14).stroke(.primary.opacity(0.07)))
    }
    var fileBrowser: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Take a closer look").font(.system(size: 15, weight: .semibold))
                Spacer()
                Picker("Filter", selection: $store.filter) {
                    Text("All items").tag("All items")
                    Text("Large files").tag("Large files")
                    Text("Older than 90 days").tag("Older than 90 days")
                    Text("Cleanup candidates").tag("Cleanup candidates")
                    Text("Duplicates").tag("Duplicates")
                    Text("AI selection").tag("AI selection")
                }.labelsHidden().frame(width: 155)
                HStack { Image(systemName: "magnifyingglass").foregroundStyle(.secondary); TextField("Find a file…", text: $store.search).textFieldStyle(.plain) }.font(.system(size: 12)).padding(7).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6)).frame(width: 170)
            }.padding(.bottom, 17)
            HStack {
                Picker("Group by", selection: $store.grouping) {
                    Text("Items").tag("Items"); Text("Project").tag("Project"); Text("Kind").tag("Kind")
                }.pickerStyle(.segmented).frame(width: 230)
                Button("Select visible") { store.selected.formUnion(store.items.prefix(300).filter { CleanupPolicy.canQueue($0, root: store.root) }.map(\.id)) }
                Button("Clear") { store.selected = [] }.disabled(store.selected.isEmpty)
                Spacer()
                Text("\(store.selected.count) selected").font(.caption).foregroundStyle(.secondary)
                Button("Queue selected", action: store.queueSelected).disabled(store.selected.isEmpty)
                if store.checkingDuplicates { ProgressView().controlSize(.small); Button("Stop comparing", action: store.cancelDuplicates) }
            }.font(.system(size: 11)).padding(.bottom, 12)
            HStack { Text("Name"); Spacer(); Text("Size ↓").frame(width: 90, alignment: .trailing); Text("Modified").frame(width: 95, alignment: .trailing); Text("Queue").frame(width: 50) }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.bottom, 8)
            Divider()
            if store.loadingBrowser { ProgressView("Loading files…").controlSize(.small).padding(12) }
            if store.items.isEmpty {
                ContentUnavailableView("No matching files", systemImage: "doc.text.magnifyingglass", description: Text("Try a different search or filter.")).frame(height: 160)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(store.groups) { group in
                        if !group.name.isEmpty {
                            HStack { Text(group.name).lineLimit(1).truncationMode(.middle); Spacer(); Text("\(group.items.count) files · \(sizeString(group.bytes))") }.font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(12).background(.primary.opacity(0.035))
                        }
                        ForEach(group.items) { node in fileRow(node); Divider().opacity(0.45) }
                    }
                }
                if store.items.count >= 300 { Text("Showing up to 300 largest matches. Narrow your search or export the full report.").font(.caption).foregroundStyle(.secondary).padding(12) }
            }
        }
    }
    func fileRow(_ node: DiskNode) -> some View {
        HStack(spacing: 10) {
            Toggle("Select \(node.name)", isOn: Binding(get: { store.selected.contains(node.id) }, set: { if $0 { store.selected.insert(node.id) } else { store.selected.remove(node.id) } })).toggleStyle(.checkbox).labelsHidden().frame(width: 18).disabled(!CleanupPolicy.canQueue(node, root: store.root))
            Image(systemName: node.isDirectory ? "folder.fill" : "doc.fill").foregroundStyle(node.isDirectory ? Color.accentColor.opacity(0.65) : Color.secondary.opacity(0.6)).font(.system(size: 19)).frame(width: 24)
            Button { store.navigate(node) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(node.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    if let reason = CleanupPolicy.protectionReason(node, root: store.root) {
                        Label(reason, systemImage: "lock.shield.fill").font(.system(size: 10)).foregroundStyle(.red).lineLimit(1)
                    } else if let hint = node.cleanupHint {
                        Label(hint, systemImage: "arrow.triangle.2.circlepath").font(.system(size: 10)).foregroundStyle(.green).lineLimit(1).help(hint + ". Review before deleting.")
                    }
                    if !store.search.isEmpty || store.filter != "All items" { Text(node.url.deletingLastPathComponent().path).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Text(sizeString(node.bytes)).font(.system(size: 12, weight: .medium)).monospacedDigit().frame(width: 90, alignment: .trailing)
            Text(node.modified.formatted(date: .abbreviated, time: .omitted)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).frame(width: 95, alignment: .trailing)
            Button { store.add(node) } label: { Image(systemName: store.queue.contains(where: { $0.id == node.id }) ? "checkmark.circle.fill" : "plus.circle").font(.system(size: 17)).frame(width: 30, height: 30) }
                .buttonStyle(.plain).disabled(!CleanupPolicy.canQueue(node, root: store.root)).help("Add to cleanup queue").accessibilityLabel("Add \(node.name) to cleanup queue").frame(width: 50)
        }.padding(.horizontal, 12).frame(height: 51).background(store.selection?.id == node.id ? Color.accentColor.opacity(0.07) : .clear)
            .contextMenu {
                if node.isDirectory { Button("Explore Folder") { store.navigate(node) } }
                Button("Quick Look") { previewURL = node.url }
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
                Button("Add to Cleanup Queue") { store.add(node) }.disabled(!CleanupPolicy.canQueue(node, root: store.root))
            }
    }
    var footer: some View {
        HStack(spacing: 9) {
            Image(systemName: store.scanning ? "arrow.triangle.2.circlepath" : "checkmark.circle").foregroundStyle(store.scanning ? .orange : .secondary)
            Text(store.status).lineLimit(1).truncationMode(.middle)
            Spacer()
            if !store.queue.isEmpty {
                Button { store.review = true } label: { Text("Review \(store.queue.count) items · \(sizeString(store.queueBytes))") }.buttonStyle(.borderedProminent)
            } else { Text("Nothing queued").foregroundStyle(.tertiary) }
        }.font(.system(size: 11)).padding(.horizontal, 24).frame(height: 49)
    }
}

struct ReviewView: View {
    @EnvironmentObject var store: OrbitStore
    @State private var confirm = false
    @State private var schedule = false
    @State private var date = Date().addingTimeInterval(86400)
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack { Image(systemName: "tray").font(.title2).foregroundStyle(.purple); Text("A little room to breathe.").font(.title2.weight(.semibold)); Spacer() }
            Text("Review each item. Files move to macOS Trash, where you can restore them in Finder. Storage is reclaimed after emptying Trash.").foregroundStyle(.secondary)
            if store.queue.isEmpty {
                ContentUnavailableView("Your queue is empty", systemImage: "tray", description: Text("Use the + button beside a file or folder to add it here.")).frame(height: 230)
            } else {
                List {
                    ForEach(store.queue) { node in
                        HStack {
                            Image(systemName: store.protectionReason(node) == nil ? (node.isDirectory ? "folder" : "doc") : "lock.shield.fill").foregroundStyle(store.protectionReason(node) == nil ? .purple : .red)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(node.name)
                                Text(node.url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                if let reason = store.protectionReason(node) { Text(reason).font(.caption).foregroundStyle(.red) }
                                if let failure = store.queueFailures[node.id] { Text(failure).font(.caption).foregroundStyle(.orange) }
                            }
                            Spacer(); Text(sizeString(node.bytes)).monospacedDigit()
                            Button { store.queue.removeAll { $0.id == node.id } } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).help("Remove from queue")
                        }.padding(.vertical, 6)
                    }
                }.listStyle(.inset).frame(height: 260)
            }
            Divider()
            if !store.queue.isEmpty {
                if store.queue.contains(where: { store.protectionReason($0) != nil }) {
                    Label("Protected items cannot be deleted.", systemImage: "lock.shield.fill").foregroundStyle(.red)
                    Button("Remove protected items from queue") { store.queue.removeAll { store.protectionReason($0) != nil } }
                }
                Button(store.rechecking ? "Updating metadata…" : "Update selected metadata") { store.recheckQueue() }.disabled(store.rechecking || store.cleaning)
                Text("Use this if an item changed since scanning. Folder sizes stay from the saved scan. Your choices remain queued until you remove them or move them to Trash.").font(.caption).foregroundStyle(.secondary)
            }
            if !store.queue.isEmpty {
                Toggle("Schedule this cleanup", isOn: $schedule)
                if schedule {
                    DatePicker("Run at", selection: $date, in: Date().addingTimeInterval(120)...)
                    Text("Only the files currently inside queued folders are scheduled. Changed, replaced or protected files are skipped. Runs through macOS while you are logged in, even with Orbit closed. An asleep Mac runs overdue jobs after waking. Keep Orbit.app at its current location.").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                VStack(alignment: .leading, spacing: 4) { Text(sizeString(store.queueBytes)).font(.title2.weight(.semibold)); Text("\(store.queue.count) items queued").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Keep Exploring") { store.review = false }.keyboardShortcut(.cancelAction)
                Button(store.cleaning ? "Moving…" : schedule ? "Schedule Cleanup…" : "Move to Trash…", role: .destructive) { confirm = true }.disabled(store.queue.isEmpty || store.cleaning || store.rechecking || store.restoringScan || store.queue.contains { store.protectionReason($0) != nil })
            }
        }.padding(28).frame(width: 660)
            .alert(schedule ? "Schedule moving these files to Trash?" : "Move \(store.queue.count) items to Trash?", isPresented: $confirm) {
                Button("Cancel", role: .cancel) { }
                Button(schedule ? "Schedule Cleanup" : "Move to Trash", role: .destructive) { if schedule { store.scheduleQueue(on: date) } else { store.trashReviewed() } }
            } message: { Text(schedule ? "\(date.formatted()). Files will move to Trash automatically at this time. You can cancel under Scheduled cleanup." : "Queued folders include all their contents. You can restore items from macOS Trash until you empty it.") }
    }
}

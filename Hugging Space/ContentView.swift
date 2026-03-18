import AppKit
import Charts
import SwiftUI

struct ContentView: View {
    @State private var cacheRoot: URL?
    @State private var securityScopedRoot: URL?
    @State private var repos: [RepoSummary] = []
    @State private var selectedRepoID: String?
    @State private var selectedAngleValue: Double?
    @State private var metric: Metric = .deduplicated
    @State private var isLoading = false
    @State private var errorMessage: String?

    private let ringColors: [Color] = [
        .pink, .orange, .yellow, .green, .mint, .teal, .cyan, .blue, .indigo, .purple
    ]

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.black, Color(red: 0.08, green: 0.08, blue: 0.12)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            content
                .padding(20)
        }
        .task {
            if cacheRoot == nil {
                selectCacheFolder()
            } else {
                await refresh()
            }
        }
        .onChange(of: metric) { _, _ in
            selectedAngleValue = nil
        }
        .onChange(of: selectedAngleValue) { _, newValue in
            guard let newValue else { return }
            selectedRepoID = selectedRepo(forAngleValue: newValue)?.id
        }
        .onDisappear {
            if let securityScopedRoot {
                securityScopedRoot.stopAccessingSecurityScopedResource()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            if cacheRoot == nil {
                unavailableState(
                    title: "Select Hugging Face Cache Folder",
                    description: "Open the real cache location (usually ~/.cache/huggingface/hub) so the app can read model usage outside its app container.",
                    buttonTitle: "Choose Folder",
                    action: selectCacheFolder
                )
            } else if isLoading {
                ProgressView("Scanning Hugging Face cache...")
                    .controlSize(.large)
                    .tint(.white)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                unavailableState(title: "Cache Not Available", description: errorMessage)
            } else if repos.isEmpty {
                unavailableState(
                    title: "No Cached Models Found",
                    description: "No model repositories were found under the selected Hugging Face cache folder."
                )
            } else {
                HStack(alignment: .top, spacing: 20) {
                    chartPanel
                    detailPanel
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Hugging Face Cache")
                    .font(.title.bold())
                    .foregroundStyle(.white)
                Text(cacheRoot?.path ?? "No folder selected")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
                if !repos.isEmpty {
                    Text("\(repos.count) model repos • \(formatBytes(totalBytes(for: metric)))")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }

            Spacer()

            Picker("Metric", selection: $metric) {
                ForEach(Metric.allCases) { metric in
                    Text(metric.title).tag(metric)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 320)

            Button("Choose Folder") {
                selectCacheFolder()
            }
            .buttonStyle(.bordered)

            Button("Refresh") {
                Task {
                    await refresh()
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.indigo)
            .disabled(cacheRoot == nil)
        }
    }

    private var chartPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Repositories")
                .font(.headline)
                .foregroundStyle(.white)

            let slices = repoSlices
            let selectedRepo = selectedRepo

            ZStack {
                Chart(slices) { slice in
                    SectorMark(
                        angle: .value("Bytes", slice.bytes),
                        innerRadius: .ratio(0.56),
                        angularInset: 2
                    )
                    .foregroundStyle(by: .value("Repository", slice.label))
                    .opacity(selectedRepoID == nil || selectedRepoID == slice.id ? 1.0 : 0.22)
                }
                .chartForegroundStyleScale(
                    domain: slices.map(\.label),
                    range: slices.indices.map { ringColors[$0 % ringColors.count] }
                )
                .chartLegend(.hidden)
                .chartAngleSelection(value: $selectedAngleValue)
                .frame(height: 430)

                VStack(spacing: 4) {
                    Text(selectedRepo?.displayName ?? "All Models")
                        .font(.headline)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .frame(maxWidth: 180)
                    Text(formatBytes(selectedRepo?.bytes(for: metric) ?? totalBytes(for: metric)))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .padding(14)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))

            List(repos) { repo in
                Button {
                    selectedRepoID = repo.id
                    selectedAngleValue = nil
                } label: {
                    HStack {
                        Text(repo.displayName)
                            .lineLimit(1)
                        Spacer()
                        Text(formatBytes(repo.bytes(for: metric)))
                            .foregroundStyle(.secondary)
                    }
                    .opacity(selectedRepoID == nil || selectedRepoID == repo.id ? 1.0 : 0.42)
                }
                .buttonStyle(.plain)
            }
            .frame(height: 220)
            .scrollContentBackground(.hidden)
        }
        .frame(maxWidth: .infinity)
    }

    private var detailPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let repo = selectedRepo {
                Text(repo.displayName)
                    .font(.title3.bold())
                    .foregroundStyle(.white)

                HStack(spacing: 14) {
                    statCard(title: "Deduplicated", value: formatBytes(repo.dedupBytes))
                    statCard(title: "Apparent", value: formatBytes(repo.apparentBytes))
                    statCard(title: "Snapshots", value: "\(repo.snapshots.count)")
                }

                Text("Snapshots (% of repo apparent)")
                    .font(.headline)
                    .foregroundStyle(.white)

                if repo.snapshots.isEmpty {
                    Text("No snapshots found.")
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    let repoApparentBytes = max(Int64(1), repo.apparentBytes)
                    Chart(repo.snapshotBars) { snapshot in
                        BarMark(
                            x: .value(
                                "Percent",
                                (Double(snapshot.apparentBytes) / Double(repoApparentBytes)) * 100
                            ),
                            y: .value("Revision", snapshot.shortRevision)
                        )
                        .foregroundStyle(.teal.gradient)
                        .annotation(position: .trailing, alignment: .leading) {
                            Text(formatBytes(snapshot.apparentBytes))
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    .chartXScale(domain: 0 ... 100)
                    .chartXAxis {
                        AxisMarks(values: [0.0, 25.0, 50.0, 75.0, 100.0]) { value in
                            AxisGridLine()
                            AxisTick()
                            AxisValueLabel {
                                if let number = value.as(Double.self) {
                                    Text("\(Int(number))%")
                                }
                            }
                        }
                    }
                    .frame(height: CGFloat(max(180, min(340, repo.snapshotBars.count * 26))))

                    Text("100% = \(formatBytes(repo.apparentBytes))")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }

                Text("Largest files across snapshots")
                    .font(.headline)
                    .foregroundStyle(.white)

                List(repo.topFilesAcrossSnapshots.prefix(16)) { file in
                    HStack {
                        Text(file.path)
                            .lineLimit(1)
                        Spacer()
                        Text(formatBytes(file.bytes))
                            .foregroundStyle(.secondary)
                    }
                }
                .scrollContentBackground(.hidden)
            } else {
                unavailableState(
                    title: "Select a Repository",
                    description: "Pick a ring segment or row to inspect snapshots and largest files."
                )
            }
        }
        .frame(width: 460)
    }

    private func statCard(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
            Text(value)
                .font(.subheadline.bold())
                .foregroundStyle(.white)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func unavailableState(
        title: String,
        description: String,
        buttonTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        VStack(alignment: .center, spacing: 10) {
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(.white)
            Text(description)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 500)
            if let buttonTitle, let action {
                Button(buttonTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 16))
    }

    private var selectedRepo: RepoSummary? {
        if let selectedRepoID,
           let repo = repos.first(where: { $0.id == selectedRepoID }) {
            return repo
        }
        return repos.first
    }

    private var repoSlices: [RepoSlice] {
        repos.map { repo in
            RepoSlice(
                id: repo.id,
                label: repo.displayName,
                bytes: max(1, Double(repo.bytes(for: metric)))
            )
        }
    }

    private func selectedRepo(forAngleValue angleValue: Double) -> RepoSummary? {
        var runningTotal: Double = 0
        for slice in repoSlices {
            runningTotal += slice.bytes
            if angleValue <= runningTotal {
                return repos.first(where: { $0.id == slice.id })
            }
        }
        return nil
    }

    private func totalBytes(for metric: Metric) -> Int64 {
        repos.reduce(0) { $0 + $1.bytes(for: metric) }
    }

    private func refresh() async {
        guard let selectedRoot = cacheRoot else {
            repos = []
            selectedRepoID = nil
            errorMessage = "Select a Hugging Face cache folder to begin."
            return
        }

        isLoading = true
        errorMessage = nil

        do {
            let result = try scanCache(at: selectedRoot)

            cacheRoot = result.cacheRoot
            repos = result.repos.sorted { $0.bytes(for: metric) > $1.bytes(for: metric) }
            if selectedRepoID == nil || repos.contains(where: { $0.id == selectedRepoID }) == false {
                selectedRepoID = repos.first?.id
            }
        } catch {
            repos = []
            selectedRepoID = nil
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }

    private func selectCacheFolder() {
        let panel = NSOpenPanel()
        panel.prompt = "Open Cache Folder"
        panel.message = "Select Hugging Face cache folder (usually ~/.cache/huggingface/hub)."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = resolveDefaultCacheRoot()

        guard panel.runModal() == .OK, let selectedURL = panel.url else {
            if cacheRoot == nil {
                errorMessage = "No folder selected."
            }
            return
        }

        if let previousRoot = securityScopedRoot {
            previousRoot.stopAccessingSecurityScopedResource()
            securityScopedRoot = nil
        }

        if selectedURL.startAccessingSecurityScopedResource() {
            securityScopedRoot = selectedURL
        }

        cacheRoot = selectedURL
        errorMessage = nil
        Task {
            await refresh()
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: bytes)
    }
}

private enum Metric: String, CaseIterable, Identifiable {
    case deduplicated
    case apparent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .deduplicated:
            return "Deduplicated"
        case .apparent:
            return "Apparent"
        }
    }
}

private struct RepoSlice: Identifiable {
    let id: String
    let label: String
    let bytes: Double
}

private struct RepoSummary: Identifiable {
    let id: String
    let displayName: String
    let dedupBytes: Int64
    let apparentBytes: Int64
    let snapshots: [SnapshotSummary]

    func bytes(for metric: Metric) -> Int64 {
        switch metric {
        case .deduplicated:
            return dedupBytes
        case .apparent:
            return apparentBytes
        }
    }

    var snapshotBars: [SnapshotBar] {
        snapshots
            .sorted { $0.apparentBytes > $1.apparentBytes }
            .prefix(12)
            .map { snapshot in
                SnapshotBar(
                    id: snapshot.id,
                    shortRevision: String(snapshot.revision.prefix(8)),
                    apparentBytes: snapshot.apparentBytes
                )
            }
    }

    var topFilesAcrossSnapshots: [FileEntry] {
        snapshots
            .flatMap(\.topFiles)
            .sorted { $0.bytes > $1.bytes }
    }
}

private struct SnapshotSummary: Identifiable {
    let id: String
    let revision: String
    let apparentBytes: Int64
    let topFiles: [FileEntry]
}

private struct SnapshotBar: Identifiable {
    let id: String
    let shortRevision: String
    let apparentBytes: Int64
}

private struct FileEntry: Identifiable {
    let id: String
    let path: String
    let bytes: Int64
}

private struct ScanResult {
    let cacheRoot: URL
    let repos: [RepoSummary]
}

private enum CacheScanError: LocalizedError {
    case missingCacheRoot(String)

    var errorDescription: String? {
        switch self {
        case let .missingCacheRoot(path):
            return "Hugging Face cache directory not found at \(path)"
        }
    }
}

private func scanCache(at cacheRoot: URL) throws -> ScanResult {
    let fileManager = FileManager.default

    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: cacheRoot.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw CacheScanError.missingCacheRoot(cacheRoot.path)
    }

    let items = try fileManager.contentsOfDirectory(
        at: cacheRoot,
        includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles]
    )

    let modelFolders = items.filter { url in
        guard url.lastPathComponent.hasPrefix("models--") else { return false }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
        return values?.isDirectory == true
    }

    let repos = try modelFolders.map { folder in
        try scanModelRepo(at: folder, fileManager: fileManager)
    }

    return ScanResult(cacheRoot: cacheRoot, repos: repos)
}

private func resolveDefaultCacheRoot() -> URL {
    let env = ProcessInfo.processInfo.environment

    if let hfHubCache = env["HF_HUB_CACHE"], hfHubCache.isEmpty == false {
        return URL(fileURLWithPath: NSString(string: hfHubCache).expandingTildeInPath)
    }

    if let hfHome = env["HF_HOME"], hfHome.isEmpty == false {
        let expanded = NSString(string: hfHome).expandingTildeInPath
        return URL(fileURLWithPath: expanded).appendingPathComponent("hub", isDirectory: true)
    }

    let home = FileManager.default.homeDirectoryForCurrentUser
    return home
        .appendingPathComponent(".cache", isDirectory: true)
        .appendingPathComponent("huggingface", isDirectory: true)
        .appendingPathComponent("hub", isDirectory: true)
}

private func scanModelRepo(at repoURL: URL, fileManager: FileManager) throws -> RepoSummary {
    let repoFolder = repoURL.lastPathComponent
    let repoID = repoFolder
        .replacingOccurrences(of: "models--", with: "")
        .replacingOccurrences(of: "--", with: "/")

    let blobsURL = repoURL.appendingPathComponent("blobs", isDirectory: true)
    let dedupBytes = sumRegularFileSizes(in: blobsURL, fileManager: fileManager)

    let snapshotsURL = repoURL.appendingPathComponent("snapshots", isDirectory: true)
    let snapshots = try scanSnapshots(in: snapshotsURL, fileManager: fileManager)
    let apparentBytes = snapshots.reduce(0) { $0 + $1.apparentBytes }

    return RepoSummary(
        id: repoFolder,
        displayName: repoID,
        dedupBytes: dedupBytes,
        apparentBytes: apparentBytes,
        snapshots: snapshots
    )
}

private func scanSnapshots(in snapshotsURL: URL, fileManager: FileManager) throws -> [SnapshotSummary] {
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: snapshotsURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        return []
    }

    let revisions = try fileManager.contentsOfDirectory(
        at: snapshotsURL,
        includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles]
    ).filter { url in
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
        return values?.isDirectory == true
    }

    return revisions.map { revisionURL in
        var apparentBytes: Int64 = 0
        var fileEntries: [FileEntry] = []

        let enumerator = fileManager.enumerator(
            at: revisionURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )

        while let next = enumerator?.nextObject() as? URL {
            let values = try? next.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if values?.isDirectory == true {
                continue
            }

            let bytes: Int64
            if values?.isSymbolicLink == true {
                bytes = symlinkTargetSize(for: next, fileManager: fileManager)
            } else if values?.isRegularFile == true {
                bytes = Int64(values?.fileSize ?? 0)
            } else {
                continue
            }

            guard bytes > 0 else { continue }

            apparentBytes += bytes

            let relativePath = next.path.replacingOccurrences(of: revisionURL.path + "/", with: "")
            fileEntries.append(FileEntry(id: "\(revisionURL.lastPathComponent):\(relativePath)", path: relativePath, bytes: bytes))
        }

        let topFiles = fileEntries.sorted { $0.bytes > $1.bytes }.prefix(12)

        return SnapshotSummary(
            id: revisionURL.lastPathComponent,
            revision: revisionURL.lastPathComponent,
            apparentBytes: apparentBytes,
            topFiles: Array(topFiles)
        )
    }.sorted { $0.apparentBytes > $1.apparentBytes }
}

private func sumRegularFileSizes(in directoryURL: URL, fileManager: FileManager) -> Int64 {
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        return 0
    }

    let enumerator = fileManager.enumerator(
        at: directoryURL,
        includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey],
        options: [.skipsHiddenFiles]
    )

    var total: Int64 = 0
    while let next = enumerator?.nextObject() as? URL {
        let values = try? next.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
        if values?.isDirectory == true {
            continue
        }
        if values?.isRegularFile == true {
            total += Int64(values?.fileSize ?? 0)
        }
    }
    return total
}

private func symlinkTargetSize(for symlinkURL: URL, fileManager: FileManager) -> Int64 {
    do {
        let destination = try fileManager.destinationOfSymbolicLink(atPath: symlinkURL.path)
        let targetURL: URL
        if destination.hasPrefix("/") {
            targetURL = URL(fileURLWithPath: destination)
        } else {
            targetURL = symlinkURL.deletingLastPathComponent().appendingPathComponent(destination)
        }

        let values = try targetURL.standardizedFileURL.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values.fileSize ?? 0)
    } catch {
        return 0
    }
}

#Preview {
    ContentView()
}

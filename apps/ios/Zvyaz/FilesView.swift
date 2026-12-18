import SwiftUI
import UniformTypeIdentifiers

struct FilesView: View {
    @ObservedObject var model: ConnectionModel
    var body: some View { FilesBrowser(model: model, files: model.files) }
}
private struct FilesBrowser: View {
    @ObservedObject var model: ConnectionModel
    @ObservedObject var files: RemoteFilesController
    @Environment(\.dynamicTypeSize) private var size
    @State private var address = "."
    @State private var editingPath = false
    @State private var importer = false
    @State private var uploadURL: URL?
    @State private var selectedDownload: RemoteFileEntry?
    @State private var exporting = false
    @State private var search = ""
    private var ready: Bool { model.filesAvailable && !files.busy }
    private var visible: [RemoteFileEntry] { files.entries.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if size.isAccessibilitySize {
                    Text(model.displayName).font(.headline).accessibilityAddTraits(.isHeader)
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "externaldrive.connected.to.line.below").foregroundStyle(ZColor.accent)
                        Text(model.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Spacer(minLength: 0)
                        if !model.filesAvailable { Text(model.statusLabel).font(.caption).foregroundStyle(ZColor.muted) }
                    }
                }
                location
                if let uploaded = files.uploaded { uploadedCard(uploaded) }
                if files.busy { transferCard }
                if let message = files.message { Text(message).font(.callout).foregroundStyle(ZColor.muted).fixedSize(horizontal: false, vertical: true) }
                directory
                Text(L("One file at a time, up to 1 GiB. Existing files won’t be replaced."))
                    .font(.caption).foregroundStyle(ZColor.muted).fixedSize(horizontal: false, vertical: true)
            }.padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity)
        }.background(ZBackdrop()).foregroundStyle(ZColor.ink)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let url = files.download { downloadedCard(url).padding(.horizontal, 16).padding(.vertical, 12).background(.regularMaterial) }
        }
        .navigationTitle(L("Files")).navigationBarTitleDisplayMode(.inline).accessibilityIdentifier("files.screen")
        .onAppear { if model.filesAvailable { files.list() } }
        .onDisappear { files.cancel() }
        .onChange(of: files.download) { _, url in
            if url != nil && model.filesAvailable { exporting = true }
        }
        .onChange(of: files.path) { _, path in address = path; search = "" }
        .alert(L("Open Folder on Computer"), isPresented: $editingPath) {
            TextField(L("Path, such as . or /"), text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("files.path")
            Button(L("Open")) { search = ""; files.list(address) }
            Button(L("Cancel (alternate)"), role: .cancel) {}
        } message: { Text(L("Enter a period to open your home folder.")) }
        .fileImporter(isPresented: $importer, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): uploadURL = url
            case .failure: files.message = L("Couldn’t retrieve the selected file from Files.")
            }
        }
        .confirmationDialog(L("Upload to Computer?"), isPresented: Binding(get: { uploadURL != nil }, set: { if !$0 { uploadURL = nil } }), titleVisibility: .visible) {
            Button(L("Upload to This Folder")) { search = ""; if let url = uploadURL { files.upload(url) }; uploadURL = nil }
            Button(L("Cancel (alternate)"), role: .cancel) { uploadURL = nil }
        } message: { Text(L("File: ") + (uploadURL?.lastPathComponent ?? "") + L("\nFolder on computer: ") + files.path) }
        .confirmationDialog(L("Download to iPhone?"), isPresented: Binding(get: { selectedDownload != nil }, set: { if !$0 { selectedDownload = nil } }), titleVisibility: .visible) {
            Button(L("Download")) { if let entry = selectedDownload { files.fetch(entry) }; selectedDownload = nil }
        } message: { Text((selectedDownload?.name ?? "") + L("\nAfter downloading, choose a folder on your iPhone or in iCloud.")) }
        .sheet(isPresented: $exporting) { if let url = files.download { SFTPExportPicker(url: url) } }
    }
    private var location: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Current folder on computer")).font(.subheadline).foregroundStyle(.secondary)
            if files.hasDirectory {
                Text(files.path).font(.body.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("files.currentPath")
            } else {
                if !model.connected {
                    Text(L("Offline")).font(.headline)
                    Text(L("Connect to a computer in Devices."))
                        .font(.caption).foregroundStyle(ZColor.muted)
                } else if !model.filesAvailable {
                    Text(L("Enter a session name under Workspace in Device Settings."))
                } else if !files.busy {
                    Text(L("Open a Folder")).font(.headline)
                }
            }
            HStack(spacing: 10) {
                Button { search = ""; files.list(".") } label: { Image(systemName: "house").frame(width: 44, height: 44) }
                    .accessibilityLabel(L("Computer’s Home Folder"))
                Button { search = ""; files.list(files.childPath("..")) } label: { Image(systemName: "arrow.up").frame(width: 44, height: 44) }
                    .accessibilityLabel(L("Parent Folder")).disabled(!files.hasDirectory)
                Spacer(minLength: 0)
                if !size.isAccessibilitySize { pathButton }
                Button { files.list() } label: { Image(systemName: "arrow.clockwise").frame(width: 44, height: 44) }
                    .accessibilityLabel(L("Refresh Folder"))
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .buttonStyle(.borderless).controlSize(.large).disabled(!ready)
            if size.isAccessibilitySize { pathButton.disabled(!ready) }
            Button { importer = true } label: {
                Label(L("Upload Here from iPhone"), systemImage: "square.and.arrow.up").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 5)
            }.buttonStyle(.borderedProminent).tint(ZColor.accent).disabled(!ready || !files.hasDirectory).accessibilityIdentifier("files.upload")
        }.modifier(ZPanel())
    }
    private var pathButton: some View {
        Button {
            address = files.hasDirectory ? files.path : "."
            editingPath = true
        } label: {
            Text(L("Path…")).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(L("Open Another Path"))
        .accessibilityIdentifier("files.openPath")
    }
    private func uploadedCard(_ uploaded: UploadedRemoteFile) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L("Uploaded to Computer"), systemImage: "checkmark.circle.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.green)
            Text(uploaded.name).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(uploaded.path).font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Button(L("Download This File to iPhone"), systemImage: "arrow.down.circle") { files.fetchUploaded() }
                .buttonStyle(.bordered).disabled(!ready).accessibilityIdentifier("files.downloadUploaded")
        }.frame(maxWidth: .infinity, alignment: .leading).modifier(ZPanel())
    }
    private var transferCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                Text(files.activity).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if !size.isAccessibilitySize { Spacer(minLength: 8) }
                Button(L("Cancel"), role: .cancel) { files.cancel(message: L("Canceled. You may need to remove a temporary .part file on the computer.")) }.font(.callout).frame(minHeight: 44)
            }
            if files.progress > 0 { ProgressView(value: files.progress).accessibilityLabel(files.activity) } else { ProgressView().accessibilityLabel(files.activity).frame(maxWidth: .infinity, alignment: .leading) }
        }.modifier(ZPanel())
    }
    private func downloadedCard(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(L("Ready to Save"), systemImage: "checkmark.circle.fill").font(.caption.weight(.semibold)).foregroundStyle(.green)
                Spacer()
                Text(url.lastPathComponent).font(.caption).lineLimit(1).foregroundStyle(ZColor.muted)
            }
            Button(L("Save to Files"), systemImage: "square.and.arrow.down") { exporting = true }
                .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).buttonStyle(.borderedProminent).tint(ZColor.accent).accessibilityIdentifier("files.save")
        }
    }
    private var directory: some View {
        let rows = visible
        return VStack(alignment: .leading, spacing: 12) {
            HStack { Text(L("Folder Contents")).font(.headline); Spacer(); Text("\(files.entries.count)").font(.caption.monospaced()).foregroundStyle(ZColor.muted) }
            if !files.entries.isEmpty {
                TextField(L("Search this folder"), text: $search).textInputAutocapitalization(.never).autocorrectionDisabled().font(.subheadline).padding(10).background(ZColor.canvas, in: RoundedRectangle(cornerRadius: 10))
            }
            if rows.isEmpty {
                Text(search.isEmpty ? (files.busy ? L("Reading…") : L("This folder is empty or hasn’t been opened yet")) : L("No matches in the current list"))
                    .font(.subheadline).foregroundStyle(ZColor.muted).padding(.vertical, 14)
            }
            LazyVStack(spacing: 0) {
                ForEach(rows) { entry in
                    fileRow(entry)
                    if entry.id != rows.last?.id { Divider().overlay(ZColor.line) }
                }
            }
            if files.truncated { Text(L("Showing the first 128 items. Enter a more specific folder path.")).font(.caption).foregroundStyle(ZColor.muted) }
        }.modifier(ZPanel())
    }
    @ViewBuilder private func fileRow(_ entry: RemoteFileEntry) -> some View {
        if entry.kind == "directory" {
            Button { search = ""; files.list(files.childPath(entry.name)) } label: { fileContents(entry) }
                .buttonStyle(.plain).disabled(!ready).accessibilityLabel(L("Open folder ") + entry.name)
        } else { fileContents(entry) }
    }
    private func fileContents(_ entry: RemoteFileEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: entry.kind == "directory" ? "folder.fill" : entry.kind == "symlink" ? "link" : "doc")
                .font(.system(size: 21)).foregroundStyle(entry.kind == "directory" ? ZColor.accent : ZColor.muted).frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name).font(.subheadline.weight(.medium)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                Text(entry.kind == "directory" ? L("Folder") : entry.kind == "file" ? entry.size.map { ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .file) } ?? L("File") : L("Link or special file"))
                    .font(.caption).foregroundStyle(ZColor.muted)
            }
            if entry.kind == "directory" {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(ZColor.muted).frame(width: 24, height: 44)
            } else if entry.kind == "file" {
                Button(L("Download")) { selectedDownload = entry }.font(.subheadline).buttonStyle(.borderless).disabled(!ready).frame(minHeight: 44)
                    .accessibilityLabel(L("Download ") + entry.name)
            }
        }.padding(.vertical, 8).contentShape(Rectangle())
    }

}
private struct SFTPExportPicker: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController { UIDocumentPickerViewController(forExporting: [url], asCopy: true) }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

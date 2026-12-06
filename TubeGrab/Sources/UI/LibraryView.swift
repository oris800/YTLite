import SwiftUI
import UIKit
import AVKit

struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore
    @State private var playing: LibraryEntry?
    @State private var reading: LibraryEntry?
    @State private var search = ""
    @State private var filter: Filter = .all
    @State private var message: String?
    @State private var pendingDelete: LibraryEntry?

    enum Filter: String, CaseIterable, Identifiable {
        case all = "הכל", video = "וידאו", audio = "אודיו", transcript = "תמלולים"
        var id: String { rawValue }
    }

    private var filtered: [LibraryEntry] {
        library.entries.filter { e in
            let kindOK: Bool
            switch filter {
            case .all: kindOK = true
            case .video: kindOK = e.kind == .video
            case .audio: kindOK = e.kind == .audio
            case .transcript: kindOK = e.kind == .transcript
            }
            return kindOK && (search.isEmpty || e.name.localizedCaseInsensitiveContains(search))
        }
    }

    private func open(_ entry: LibraryEntry) {
        if entry.isTranscript { reading = entry } else { playing = entry }
    }

    var body: some View {
        NavigationStack {
            Group {
                if library.entries.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "film").font(.system(size: 48)).foregroundStyle(.secondary)
                        Text("עדיין אין קבצים").font(.title3)
                        Text("סרטונים שתוריד יופיעו כאן ובאפליקציית קבצים.").foregroundStyle(.secondary)
                    }
                } else {
                    List {
                        Picker("סוג", selection: $filter) {
                            ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                        Section {
                            ForEach(filtered) { entry in
                                Button { open(entry) } label: { LibraryRow(entry: entry) }
                                    .buttonStyle(.plain)
                                    .contextMenu { menu(for: entry) }
                                    .swipeActions {
                                        Button(role: .destructive) { pendingDelete = entry } label: {
                                            Label("מחק", systemImage: "trash")
                                        }
                                        ShareLink(item: entry.url) { Label("שתף", systemImage: "square.and.arrow.up") }
                                            .tint(.blue)
                                    }
                            }
                        } footer: {
                            Text("\(library.entries.count) קבצים · \(formatBytes(library.totalSize))")
                        }
                    }
                    .listStyle(.insetGrouped)
                    .searchable(text: $search, prompt: "חיפוש")
                }
            }
            .navigationTitle("הספרייה")
            .toolbar {
                Button {
                    openInFiles()
                } label: {
                    Label("פתח בקבצים", systemImage: "folder")
                }
            }
            .refreshable { library.reload() }
            .onAppear { library.reload() }
            .fullScreenCover(item: $playing) { entry in
                PlayerScreen(url: entry.url)
            }
            .sheet(item: $reading) { entry in
                TranscriptPreview(entry: entry)
            }
            .alert("למחוק את הקובץ?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
                Button("מחק", role: .destructive) {
                    if let e = pendingDelete { library.delete(e) }
                    pendingDelete = nil
                }
                Button("ביטול", role: .cancel) { pendingDelete = nil }
            } message: {
                Text(pendingDelete?.name ?? "")
            }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("אישור", role: .cancel) {}
            }
        }
    }

    @ViewBuilder private func menu(for entry: LibraryEntry) -> some View {
        if entry.isTranscript {
            Button { reading = entry } label: { Label("הצג", systemImage: "doc.text") }
            Button {
                UIPasteboard.general.string = (try? String(contentsOf: entry.url, encoding: .utf8)) ?? ""
                message = "הטקסט הועתק ✓"
            } label: { Label("העתק טקסט", systemImage: "doc.on.doc") }
        } else {
            Button { playing = entry } label: { Label("נגן", systemImage: "play.fill") }
        }
        ShareLink(item: entry.url) { Label("שתף / שמור לקבצים", systemImage: "square.and.arrow.up") }
        if entry.kind == .video {
            Button {
                Task {
                    do {
                        try await PhotoSaver.saveVideo(entry.url)
                        message = "נשמר באפליקציית התמונות ✓"
                    } catch {
                        message = error.localizedDescription
                    }
                }
            } label: { Label("שמור בתמונות", systemImage: "photo.on.rectangle") }
        }
        Button(role: .destructive) { pendingDelete = entry } label: { Label("מחק", systemImage: "trash") }
    }

    private func openInFiles() {
        let path = LibraryStore.downloadsDirectory.path
        if let url = URL(string: "shareddocuments://" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)) {
            UIApplication.shared.open(url)
        }
    }
}

struct LibraryRow: View {
    let entry: LibraryEntry

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                if let t = entry.thumbnailURL, let img = UIImage(contentsOfFile: t.path) {
                    Image(uiImage: img).resizable().aspectRatio(16 / 9, contentMode: .fill)
                } else {
                    Rectangle().fill(Color(.tertiarySystemFill))
                    Image(systemName: entry.isTranscript ? "captions.bubble" : (entry.isAudio ? "music.note" : "film"))
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 112, height: 63)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .bottomLeading) {
                if entry.isAudio {
                    Image(systemName: "music.note")
                        .font(.caption.bold())
                        .padding(4)
                        .background(.black.opacity(0.6), in: Circle())
                        .foregroundStyle(.white)
                        .padding(4)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name).font(.headline).lineLimit(2)
                Text("\(formatBytes(entry.size)) · \(entry.date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if entry.isTranscript {
                Text(entry.url.pathExtension.uppercased())
                    .font(.caption.bold())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
            } else {
                Image(systemName: "play.circle").font(.title2).foregroundStyle(Color.accentColor)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 2)
    }
}

/// Read-only view of a saved SRT / TXT, with copy and share.
struct TranscriptPreview: View {
    let entry: LibraryEntry
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .font(entry.url.pathExtension.lowercased() == "srt" ? .callout.monospaced() : .body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    // Hebrew files read right-to-left, English ones left-to-right.
                    .environment(\.layoutDirection, entry.name.contains("[he") ? .rightToLeft : .leftToRight)
            }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("סגור") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        UIPasteboard.general.string = text
                        copied = true
                    } label: { Label(copied ? "הועתק" : "העתק", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    ShareLink(item: entry.url) { Label("שתף", systemImage: "square.and.arrow.up") }
                }
            }
            .task {
                var s = (try? String(contentsOf: entry.url, encoding: .utf8)) ?? ""
                if s.hasPrefix("\u{FEFF}") { s.removeFirst() }
                text = s
            }
        }
    }
}

struct PlayerScreen: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            PlayerView(url: url).ignoresSafeArea()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .padding(12)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding()
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// System player (AirPlay, PiP, scrubbing, speed).
struct PlayerView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let vc = AVPlayerViewController()
        vc.player = AVPlayer(url: url)
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.player?.play()
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: ()) {
        vc.player?.pause()
    }
}

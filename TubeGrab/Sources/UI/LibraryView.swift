import SwiftUI
import UIKit
import AVKit

struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore
    @State private var playing: LibraryEntry?
    @State private var search = ""
    @State private var message: String?
    @State private var pendingDelete: LibraryEntry?

    private var filtered: [LibraryEntry] {
        search.isEmpty ? library.entries : library.entries.filter { $0.name.localizedCaseInsensitiveContains(search) }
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
                        Section {
                            ForEach(filtered) { entry in
                                Button { playing = entry } label: { LibraryRow(entry: entry) }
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
        Button { playing = entry } label: { Label("נגן", systemImage: "play.fill") }
        ShareLink(item: entry.url) { Label("שתף / שמור לקבצים", systemImage: "square.and.arrow.up") }
        if !entry.isAudio {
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
                    Image(systemName: entry.isAudio ? "music.note" : "film").foregroundStyle(.secondary)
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
            Image(systemName: "play.circle").font(.title2).foregroundStyle(Color.accentColor)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 2)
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

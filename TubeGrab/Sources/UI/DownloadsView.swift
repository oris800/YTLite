import SwiftUI

struct DownloadsView: View {
    @EnvironmentObject var downloads: DownloadManager
    @EnvironmentObject var router: AppRouter

    var body: some View {
        NavigationStack {
            Group {
                if downloads.items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "tray").font(.system(size: 48)).foregroundStyle(.secondary)
                        Text("אין הורדות כרגע").font(.title3)
                        Button("הורדה חדשה") { router.tab = .home }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        ForEach(downloads.items) { item in
                            DownloadRow(item: item)
                                .swipeActions {
                                    Button(role: .destructive) { downloads.remove(item) } label: {
                                        Label("הסר", systemImage: "trash")
                                    }
                                }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("הורדות")
            .toolbar {
                if downloads.items.contains(where: { !$0.state.isActive && $0.state != .queued }) {
                    Button("נקה שהסתיימו") { downloads.clearFinished() }
                }
            }
        }
    }
}

struct DownloadRow: View {
    @ObservedObject var item: DownloadItem
    @EnvironmentObject var downloads: DownloadManager
    @EnvironmentObject var router: AppRouter

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: item.request.thumbnailURL) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(16 / 9, contentMode: .fill)
                } else {
                    Rectangle().fill(Color(.tertiarySystemFill))
                }
            }
            .frame(width: 112, height: 63)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 6) {
                Text(item.request.title).font(.headline).lineLimit(2)
                HStack(spacing: 6) {
                    Text(item.request.label)
                        .font(.caption.bold())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                    Text(item.request.mode == .audioOnly ? "אודיו" : "וידאו")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if item.state == .downloading || item.state == .merging {
                    ProgressView(value: item.progress)
                }
                Text(item.statusText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(statusColor)
                    .lineLimit(3)
            }

            Spacer(minLength: 0)
            actions
        }
        .padding(.vertical, 4)
    }

    private var statusColor: Color {
        switch item.state {
        case .failed: return .red
        case .finished: return .green
        default: return .secondary
        }
    }

    @ViewBuilder private var actions: some View {
        switch item.state {
        case .queued, .preparing, .downloading, .merging:
            Button { downloads.cancel(item) } label: {
                Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
        case .failed, .cancelled:
            Button { downloads.retry(item) } label: {
                Image(systemName: "arrow.clockwise.circle.fill").font(.title2)
            }
            .buttonStyle(.borderless)
        case .finished:
            Button { router.tab = .library } label: {
                Image(systemName: "play.circle.fill").font(.title2)
            }
            .buttonStyle(.borderless)
        }
    }
}

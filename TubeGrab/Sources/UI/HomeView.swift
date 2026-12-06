import SwiftUI
import UIKit

@MainActor
final class HomeViewModel: ObservableObject {
    @Published var input = ""
    @Published var isLoading = false
    @Published var info: VideoInfo?
    @Published var catalog: FormatCatalog?
    @Published var error: String?
    @Published var audioTrackID: String?
    @Published var transcriptBusy: Set<String> = []

    private var transcriptCache: [String: [Cue]] = [:]

    private var currentTask: Task<Void, Never>?

    func fetch(settings: AppSettings) {
        error = nil
        guard let id = VideoIDParser.videoID(from: input) else {
            error = ExtractionError.invalidURL.localizedDescription
            return
        }
        if info?.id == id, catalog != nil { return }
        currentTask?.cancel()
        isLoading = true
        info = nil
        catalog = nil
        transcriptCache = [:]
        currentTask = Task {
            defer { isLoading = false }
            do {
                let result = try await YouTubeExtractor.shared.extract(videoID: id, clientOrder: settings.clientOrderList)
                guard !Task.isCancelled else { return }
                let cat = FormatCatalog(info: result)
                if cat.isEmpty { throw ExtractionError.noStreams("אין פורמטים של MP4") }
                info = result
                catalog = cat
                audioTrackID = cat.defaultAudioTrackID
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }

    /// Downloads (or reuses) the transcript and writes the chosen formats to the library folder.
    func saveTranscript(_ option: TranscriptOption, formats: [TranscriptFormat]) async throws -> [URL] {
        guard let info else { return [] }
        transcriptBusy.insert(option.id)
        defer { transcriptBusy.remove(option.id) }
        let cues: [Cue]
        if let cached = transcriptCache[option.id] {
            cues = cached
        } else {
            cues = try await TranscriptFetcher.cues(for: option)
            transcriptCache[option.id] = cues
        }
        let files = try TranscriptFetcher.save(cues, title: info.title, option: option, formats: formats,
                                               in: LibraryStore.downloadsDirectory)
        LibraryStore.shared.reload()
        return files
    }

    func clear() {
        currentTask?.cancel()
        input = ""
        info = nil
        catalog = nil
        error = nil
        isLoading = false
    }

    func request(mode: DownloadRequest.Mode, video: MediaStream?, audio: MediaStream?, label: String) -> DownloadRequest? {
        guard let info else { return nil }
        return DownloadRequest(
            videoID: info.id, title: info.title, author: info.author, thumbnailURL: info.thumbnailURL,
            mode: mode, videoItag: video?.itag, audioItag: audio?.itag,
            audioTrackId: audio?.audioTrackId, label: label)
    }
}

struct HomeView: View {
    @EnvironmentObject var router: AppRouter
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var downloads: DownloadManager
    @StateObject private var vm = HomeViewModel()
    @State private var toast: String?
    @State private var transcriptError: String?
    @State private var toastTab: AppTab = .downloads
    @FocusState private var inputFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    inputCard
                    if vm.isLoading {
                        ProgressView("מחפש איכויות זמינות…")
                            .padding(.top, 30)
                    }
                    if let error = vm.error {
                        errorCard(error)
                    }
                    if let info = vm.info, let catalog = vm.catalog {
                        VideoHeader(info: info)
                        bestButton(catalog)
                        if catalog.audioTracks.count > 1 { audioTrackPicker(catalog) }
                        videoSection(catalog)
                        audioSection(catalog)
                        transcriptSection(info)
                        if !catalog.muxedStreams.isEmpty { muxedSection(catalog) }
                        Text("מקור: \(info.clientsUsed.joined(separator: ", "))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if !vm.isLoading && vm.error == nil {
                        tips
                    }
                }
                .padding()
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("TubeGrab")
            .overlay(alignment: .bottom) { toastView }
            .alert("התמלול לא ירד", isPresented: Binding(get: { transcriptError != nil },
                                                          set: { if !$0 { transcriptError = nil } })) {
                Button("אישור", role: .cancel) {}
            } message: {
                Text(transcriptError ?? "")
            }
        }
        .onReceive(router.$pendingInput.compactMap { $0 }) { text in
            vm.input = text
            router.pendingInput = nil
            vm.fetch(settings: settings)
        }
    }

    // MARK: Input

    private var inputCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "link")
                    .foregroundStyle(.secondary)
                TextField("הדבק קישור יוטיוב (סרטון / Shorts / youtu.be)", text: $vm.input)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($inputFocused)
                    .onSubmit { vm.fetch(settings: settings) }
                    .environment(\.layoutDirection, .leftToRight)
                if !vm.input.isEmpty {
                    Button { vm.clear() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                }
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))

            HStack(spacing: 12) {
                PasteButton(payloadType: String.self) { strings in
                    DispatchQueue.main.async {
                        vm.input = strings.first ?? ""
                        vm.fetch(settings: settings)
                    }
                }
                .labelStyle(.titleAndIcon)
                .buttonBorderShape(.capsule)

                Button {
                    inputFocused = false
                    vm.fetch(settings: settings)
                } label: {
                    Label("חפש איכויות", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(vm.input.trimmingCharacters(in: .whitespaces).isEmpty || vm.isLoading)
            }
        }
    }

    private func errorCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("לא הצלחתי להביא את הסרטון", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text(text)
                .font(.callout)
                .textSelection(.enabled)
            Button("נסה שוב") {
                vm.info = nil
                vm.fetch(settings: settings)
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
    }

    private var tips: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("איך משתמשים").font(.headline)
            Label("ביוטיוב: שיתוף › העתק קישור, ואז \"הדבק\" כאן.", systemImage: "doc.on.clipboard")
            Label("בחר איכות – עד 4K/8K. הווידאו והאודיו מחוברים אוטומטית בלי איבוד איכות.", systemImage: "sparkles.tv")
            Label("תמלול בעברית או באנגלית: בחר SRT (כתוביות עם זמנים) או TXT (טקסט נקי) בתחתית העמוד.", systemImage: "captions.bubble")
            Label("הקבצים נשמרים בלשונית \"הספרייה\" ובאפליקציית קבצים › ב-iPad שלי › TubeGrab.", systemImage: "folder")
            Label("קיצור דרך: tubegrab://add?url=<קישור> פותח את האפליקציה ישר עם הסרטון.", systemImage: "bolt.fill")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: Choices

    private func bestButton(_ catalog: FormatCatalog) -> some View {
        Group {
            if let best = catalog.best(trackID: vm.audioTrackID, allowAV1: settings.allowAV1ForBest) {
                Button {
                    enqueue(mode: .merged, video: best.video, audio: best.audio, label: best.title.components(separatedBy: " ·").first ?? best.title)
                } label: {
                    HStack {
                        Image(systemName: "star.circle.fill").font(.title2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("הורד באיכות הטובה ביותר").font(.headline)
                            Text("\(best.title) · \(best.codec.rawValue) · \(formatBytes(best.estimatedSize))")
                                .font(.subheadline)
                                .opacity(0.9)
                        }
                        Spacer()
                        Image(systemName: "arrow.down.circle.fill").font(.title)
                    }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(.white)
                    .background(LinearGradient(colors: [Color(red: 1, green: 0.37, blue: 0.23), Color(red: 0.5, green: 0.17, blue: 0.78)], startPoint: .leading, endPoint: .trailing),
                                in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func audioTrackPicker(_ catalog: FormatCatalog) -> some View {
        HStack {
            Label("שפת אודיו", systemImage: "globe")
            Spacer()
            Picker("שפת אודיו", selection: Binding(get: { vm.audioTrackID ?? "" }, set: { vm.audioTrackID = $0 })) {
                ForEach(catalog.audioTracks) { t in
                    Text(t.isDefault ? "\(t.name) (מקורי)" : t.name).tag(t.id)
                }
            }
            .pickerStyle(.menu)
        }
        .padding(.horizontal)
    }

    private func videoSection(_ catalog: FormatCatalog) -> some View {
        let rows = catalog.videoOptions(trackID: vm.audioTrackID)
        return SectionCard(title: "וידאו + אודיו", systemImage: "film") {
            if rows.isEmpty {
                Text("אין זרמי וידאו נפרדים – נסה \"קובץ יחיד\" למטה.").foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                Button {
                    enqueue(mode: .merged, video: row.video, audio: row.audio,
                            label: row.title.components(separatedBy: " ·").first ?? row.title)
                } label: {
                    ChoiceRow(title: row.title,
                              badges: [row.codec.rawValue],
                              warning: (row.codec == .av1 && !DeviceCapabilities.av1HardwareDecode)
                                ? "AV1 – ייתכן שלא יתנגן חלק במכשיר הזה" : nil,
                              size: row.estimatedSize)
                }
                .buttonStyle(.plain)
                if row.id != rows.last?.id { Divider() }
            }
        }
    }

    private func audioSection(_ catalog: FormatCatalog) -> some View {
        let options = catalog.audioOptions(trackID: vm.audioTrackID)
        return SectionCard(title: "אודיו בלבד (M4A)", systemImage: "music.note") {
            ForEach(options) { a in
                Button {
                    enqueue(mode: .audioOnly, video: nil, audio: a, label: "\(a.audioKbps ?? 0)kbps")
                } label: {
                    ChoiceRow(title: "\(a.audioKbps ?? 0) kbps",
                              badges: ["AAC"] + (a.isDrc ? ["DRC"] : []) + (a.audioTrackName.map { [$0] } ?? []),
                              warning: nil,
                              size: a.estimatedSize(durationSeconds: catalog.durationSeconds))
                }
                .buttonStyle(.plain)
                if a.id != options.last?.id { Divider() }
            }
        }
    }

    private func transcriptSection(_ info: VideoInfo) -> some View {
        let options = TranscriptCatalog.options(from: info.captions)
        let lockedOnly = options.isEmpty && info.captions.contains(where: { $0.requiresPOToken })
        return SectionCard(title: "תמלול / כתוביות (עברית ואנגלית)", systemImage: "captions.bubble") {
            if options.isEmpty {
                Text(lockedOnly
                     ? "יש לסרטון תמלול, אבל יוטיוב נועל אותו כרגע (דורש טוקן). נסה שוב מאוחר יותר."
                     : "לסרטון הזה אין תמלול בעברית או באנגלית, ואין תמלול שאפשר לתרגם.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(options) { option in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(option.title).font(.body.weight(.semibold))
                        Text(option.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if vm.transcriptBusy.contains(option.id) {
                        ProgressView()
                    } else {
                        transcriptButton("SRT", option: option, formats: [.srt])
                        transcriptButton("TXT", option: option, formats: [.txt])
                        transcriptButton("שניהם", option: option, formats: [.srt, .txt])
                    }
                }
                .padding(.vertical, 4)
                if option.id != options.last?.id { Divider() }
            }
        }
    }

    private func transcriptButton(_ label: String, option: TranscriptOption, formats: [TranscriptFormat]) -> some View {
        Button(label) {
            Task {
                do {
                    let files = try await vm.saveTranscript(option, formats: formats)
                    showToast("נשמר בספרייה: \(files.map { $0.pathExtension.uppercased() }.joined(separator: " + "))", tab: .library)
                } catch {
                    transcriptError = error.localizedDescription
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func muxedSection(_ catalog: FormatCatalog) -> some View {
        SectionCard(title: "קובץ יחיד (מהיר, איכות נמוכה)", systemImage: "bolt") {
            ForEach(catalog.muxedStreams) { s in
                Button {
                    enqueue(mode: .single, video: s, audio: nil, label: s.resolutionLabel)
                } label: {
                    ChoiceRow(title: s.resolutionLabel, badges: ["MP4"], warning: nil,
                              size: s.estimatedSize(durationSeconds: catalog.durationSeconds))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func enqueue(mode: DownloadRequest.Mode, video: MediaStream?, audio: MediaStream?, label: String) {
        guard let req = vm.request(mode: mode, video: video, audio: audio, label: label) else { return }
        downloads.enqueue(req, info: vm.info)
        showToast("נוסף להורדות: \(label)")
    }

    // MARK: Toast

    private func showToast(_ text: String, tab: AppTab = .downloads) {
        toastTab = tab
        withAnimation { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            withAnimation { if toast == text { toast = nil } }
        }
    }

    @ViewBuilder private var toastView: some View {
        if let toast {
            Button {
                router.tab = toastTab
            } label: {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.thickMaterial, in: Capsule())
                    .shadow(radius: 6)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 20)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// MARK: - Components

struct VideoHeader: View {
    let info: VideoInfo

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            AsyncImage(url: info.thumbnailURL) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(16 / 9, contentMode: .fill)
                } else {
                    Rectangle().fill(Color(.tertiarySystemFill))
                }
            }
            .frame(width: 220, height: 124)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .bottomTrailing) {
                if info.durationSeconds > 0 {
                    Text(formatDuration(info.durationSeconds))
                        .font(.caption.monospacedDigit().bold())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.white)
                        .padding(6)
                        .environment(\.layoutDirection, .leftToRight)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(info.title).font(.title3.bold()).lineLimit(3)
                Text(info.author).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

struct SectionCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage).font(.headline)
            VStack(spacing: 8) { content }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

struct ChoiceRow: View {
    let title: String
    let badges: [String]
    let warning: String?
    let size: Int64?

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(title).font(.body.weight(.semibold))
                    ForEach(badges, id: \.self) { b in
                        Text(b)
                            .font(.caption2.bold())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                    }
                }
                if let warning {
                    Text(warning).font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            Text(formatBytes(size))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Image(systemName: "arrow.down.circle")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }
}

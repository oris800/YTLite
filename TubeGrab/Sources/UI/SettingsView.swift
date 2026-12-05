import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var downloads: DownloadManager
    @State private var configStatus: String?
    @State private var updating = false

    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("כפתור \"הטובה ביותר\"", selection: $settings.codecPreference) {
                        ForEach(CodecPreference.allCases) { Text($0.title).tag($0) }
                    }
                    LabeledContent("פענוח AV1 בחומרה", value: DeviceCapabilities.av1HardwareDecode ? "נתמך ✓" : "לא נתמך")
                } header: {
                    Text("איכות")
                } footer: {
                    Text("מעל 1080p יוטיוב מספק רק AV1/VP9. במכשירים בלי פענוח AV1 (לפני A17 Pro / M3) הכפתור יבחר H.264 עד 1080p, אבל כל האיכויות עדיין זמינות ברשימה.")
                }

                Section {
                    Stepper("חיבורים מקבילים לכל קובץ: \(settings.connections)", value: $settings.connections, in: 1...12)
                    Stepper("גודל חלק: \(settings.chunkMB) MB", value: $settings.chunkMB, in: 1...50)
                    Stepper("הורדות במקביל: \(settings.maxSimultaneous)", value: $settings.maxSimultaneous, in: 1...4)
                    Toggle("המשך הורדה ברקע", isOn: $settings.keepAliveInBackground)
                    Toggle("השאר מסך דלוק בזמן הורדה", isOn: $settings.keepScreenOn)
                    Toggle("שמור אוטומטית באפליקציית התמונות", isOn: $settings.autoSaveToPhotos)
                } header: {
                    Text("הורדה")
                } footer: {
                    Text("\"המשך ברקע\" מנגן שקט מוחלט כדי ש-iPadOS לא ישהה את האפליקציה כשעוברים לאפליקציה אחרת. לא מפריע למוזיקה שלך.")
                }

                Section {
                    TextField("סדר לקוחות (ריק = לפי הקובץ)", text: $settings.clientOrder)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .environment(\.layoutDirection, .leftToRight)
                    LabeledContent("בשימוש", value: InnerTubeConfigStore.shared.orderedClients(overrideOrder: settings.clientOrderList).map { $0.0 }.joined(separator: ", "))
                    LabeledContent("מקור הקובץ", value: InnerTubeConfigStore.shared.source == "remote" ? "מרוחק (\(InnerTubeConfigStore.shared.config.updated ?? "?"))" : "מובנה")
                    TextField("כתובת קובץ הלקוחות", text: $settings.configURL, axis: .vertical)
                        .font(.caption.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .environment(\.layoutDirection, .leftToRight)
                    Toggle("עדכון אוטומטי (כל 12 שעות)", isOn: $settings.autoUpdateConfig)
                    Button {
                        updating = true
                        Task {
                            configStatus = await settings.refreshConfigIfNeeded(force: true)
                            updating = false
                        }
                    } label: {
                        HStack {
                            Text("עדכן עכשיו")
                            if updating { Spacer(); ProgressView() }
                        }
                    }
                    if let configStatus { Text(configStatus).font(.caption).foregroundStyle(.secondary) }
                    Button("חזור לקובץ המובנה") {
                        InnerTubeConfigStore.shared.resetToBundled()
                        configStatus = "חזר לקובץ המובנה"
                    }
                    Button("אפס זהות מבקר (visitor)") {
                        YouTubeExtractor.shared.resetVisitorData()
                        configStatus = "זהות מבקר אופסה"
                    }
                } header: {
                    Text("מנוע חילוץ")
                } footer: {
                    Text("אם יוטיוב משנה משהו וההורדות מפסיקות לעבוד, אפשר לעדכן את clients.json ב-GitHub והאפליקציה תמשוך אותו – בלי לבנות IPA מחדש. לקוחות זמינים: visionos, ios_producer, android_vr, ios.")
                }

                Section("תחזוקה") {
                    Button("מחק קבצים זמניים") { downloads.cleanTemporaryFiles() }
                    NavigationLink("יומן (לוג)") { LogView() }
                }

                Section {
                    LabeledContent("גרסה", value: version)
                } footer: {
                    Text("הורד רק תוכן שמותר לך להוריד (התוכן שלך, רישיון חופשי, או שימוש אישי היכן שהחוק מתיר).")
                }
            }
            .navigationTitle("הגדרות")
        }
    }
}

struct LogView: View {
    @EnvironmentObject var log: AppLog

    var body: some View {
        ScrollView {
            Text(log.text.isEmpty ? "היומן ריק" : log.text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .environment(\.layoutDirection, .leftToRight)
        }
        .navigationTitle("יומן")
        .toolbar {
            ToolbarItemGroup {
                Button { UIPasteboard.general.string = log.text } label: { Label("העתק", systemImage: "doc.on.doc") }
                Button(role: .destructive) { log.clear() } label: { Label("נקה", systemImage: "trash") }
            }
        }
    }
}

import NabraCore
import SwiftUI
import Translation

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var needsTranslation = false
    @State private var translation: TranslationSession.Configuration?

    var body: some View {
        @Bindable var app = app
        NavigationStack {
            Form {
                if app.ready.isEmpty {
                    Section {
                        Label(app.t("نزّل نموذج مجاني مرة وحدة، وبعدها ما في حساب ولا مفتاح.", "Download a free model once. No account, no key."), systemImage: "arrow.down.circle")
                    }
                }
                Section {
                    ForEach(Brain.ranked) { BrainRow(brain: $0) }
                    if app.ready.count > 1 {
                        Picker(app.t("استعمل", "Use"), selection: $app.preferred) {
                            Text(app.t("تلقائي", "Automatic")).tag(Brain?.none)
                            ForEach(app.ready) { Text($0.title).tag(Brain?.some($0)) }
                        }
                    }
                    if let ms = app.latency { LabeledContent(app.t("زمن آخر قرار", "Last decision"), value: "\(ms) ms") }
                } header: { Text(app.t("النموذج المجاني", "Free model")) } footer: {
                    Text(app.t("Qwen وApple Intelligence بيشتغلوا على جهازك. مع Apple Private Cloud بيروح نص الصفحة والطلب لسيرفرات آبل.",
                               "Qwen and Apple Intelligence run on your iPhone. With Apple Private Cloud, your request and the page text go to Apple's servers."))
                }

                Section {
                    Toggle(app.t("رد لما ناديك باسمك", "Answer when I say your name"), isOn: $app.answersToName)
                    HStack {
                        TextField(app.t("الاسم", "Name"), text: $name)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit { app.rename(name) }
                        Button(app.t("حفظ", "Save")) { app.rename(name) }.disabled(name == app.wake.name || name.isEmpty)
                    }
                    Button { app.learnName() } label: {
                        Label(app.isLearningName ? app.t("عم اسمع", "Listening") : app.t("علّمني كيف بتلفظه", "Teach me how you say it"), systemImage: "waveform")
                    }
                    .disabled(app.isLearningName)
                    if !app.nameNote.isEmpty { Text(app.nameNote).font(.footnote).foregroundStyle(.secondary) }
                } header: { Text(app.t("ناديني باسمي", "Call me by name")) } footer: {
                    Text(app.t("بيسمع من أي تطبيق بدون ما تفتح شي. الميكروفون بيضل شغال (النقطة البرتقالية) وبيصرف بطارية. الكلام بيتحلل على جهازك، ويلي مو إلي ما بينحفظ. بعد إعادة تشغيل الآيفون أو إغلاق التطبيق كلياً، افتحه مرة.",
                               "Works from any app without opening anything. The microphone stays on (orange dot) and uses battery. Speech is analysed on your iPhone, and what isn't meant for me is not kept. After a restart, or after closing the app completely, open it once."))
                }

                Section(app.t("اللغة والصوت", "Language and voice")) {
                    Picker(app.t("اللغة", "Language"), selection: $app.language) {
                        Text("العربية").tag(AppLanguage.ar)
                        Text("English").tag(AppLanguage.en)
                    }
                    .pickerStyle(.segmented)
                    Toggle(app.t("اقرأ الردود بصوت", "Read answers aloud"), isOn: $app.speaks)
                    if needsTranslation {
                        Button(app.t("تنزيل الترجمة العربية لنماذج آبل", "Download Arabic translation for Apple's models")) {
                            translation = .init(source: ArabicBridge.arabic, target: ArabicBridge.english)
                        }
                    }
                }

                if app.pairing.isPaired {
                    Section {
                        if app.phoneStatus == .ready { Button(app.t("اقطع الاتصال وطفّي الـ VPN", "Disconnect and turn the VPN off")) { app.disconnectPhone() } }
                        Button(app.t("إلغاء اقتران الهاتف", "Forget phone pairing"), role: .destructive) { app.forgetPhone() }
                    } footer: {
                        Text(app.t("ملف الاقتران بيعطي تحكم كامل بالهاتف. محفوظ بهالتطبيق بس، وما بيدخل بالنسخ الاحتياطي.",
                                   "The pairing file gives full control of this iPhone. It stays in this app and is left out of backups."))
                    }
                }
            }
            .navigationTitle(app.t("الإعدادات", "Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(app.t("تم", "Done")) { dismiss() } }
            .translationTask(translation) { session in
                try? await session.prepareTranslation()
                await check()
            }
            .onAppear { name = app.wake.name }
            .task(id: app.language) { await check() }
            .task {
                while !Task.isCancelled {
                    await app.refresh()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
    }

    private func check() async {
        guard app.language == .ar, app.ready.contains(where: \.needsEnglish) else { return needsTranslation = false }
        needsTranslation = await !ArabicBridge.isInstalled()
    }
}

private struct BrainRow: View {
    @Environment(AppModel.self) private var app
    let brain: Brain

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(brain.title)
                Spacer()
                switch app.statuses[brain] {
                case .ready: Label(app.t("جاهز", "Ready"), systemImage: "checkmark.circle.fill").labelStyle(.iconOnly).foregroundStyle(.green)
                case .notDownloaded: Button(app.t("تنزيل \(brain.downloadSize)", "Get \(brain.downloadSize)")) { app.download(brain) }.buttonStyle(.bordered)
                case .downloading: if brain.localModel == nil { ProgressView() }
                default: EmptyView()
                }
            }
            if app.statuses[brain] == .downloading, brain.localModel != nil {
                ProgressView(value: app.progress(brain) ?? 0)
                Text(app.t("خلي التطبيق مفتوح لحد ما يخلص.", "Keep the app open until it finishes.")).font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var note: String {
        switch app.statuses[brain] {
        case .needsApproval: return app.t("الأقوى. بيتفعّل بعد موافقة آبل على حساب المطوّر.", "The strongest. Turns on once Apple approves the developer account.")
        case .limitReached: return app.t("خلص حد اليوم المجاني. برجع بكرا.", "Today's free allowance is used up.")
        case .off: return app.t("فعّل Apple Intelligence من إعدادات الآيفون.", "Turn on Apple Intelligence in iPhone Settings.")
        case .unsupported: return app.t("غير متاح على هالجهاز أو بلغته الحالية.", "Not available on this iPhone or in its current language.")
        default: break
        }
        switch brain {
        case .appleCloud: return app.t("الأقوى، بحد يومي مجاني.", "The strongest, with a free daily allowance.")
        case .qwen4B: return app.t("أذكى، للأجهزة يلي ذاكرتها 12GB. بيفهم عربي وبيشتغل بدون إنترنت.", "Smarter, for iPhones with 12 GB of memory. Knows Arabic, works offline.")
        case .qwen2B: return app.t("أسرع وأخف. بيفهم عربي وبيشتغل بدون إنترنت.", "Faster and lighter. Knows Arabic, works offline.")
        case .apple: return app.t("موجود بالآيفون. العربي بيمر بترجمة على الجهاز.", "Built into iOS. Arabic goes through on-device translation.")
        }
    }
}

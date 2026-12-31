import NabraCore
import SwiftUI
import WebKit

struct SessionView: View {
    @Environment(AppModel.self) private var app
    @State private var typed = ""
    @State private var sheet: Sheet?

    enum Sheet: String, Identifiable { case settings, library; var id: String { rawValue } }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ModePicker()
            if app.mode == .phone, app.phoneStatus != .ready || !app.pairing.isPaired { PhoneSetupCard() }
            if app.mode == .web {
                AddressBar()
                BrowserView(webView: app.web.webView)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .padding(.horizontal, 8)
                    // Pages keep their own direction, whatever the app language.
                    .environment(\.layoutDirection, .leftToRight)
            }
            if app.lesson != nil {
                LessonBar()
            } else {
                FeedView().frame(maxHeight: app.mode == .web ? 128 : .infinity)
                if case .waitingForApproval(let question) = app.state { ApprovalCard(question: question) }
                controls
            }
        }
        .background(Color(red: 0.05, green: 0.06, blue: 0.09).ignoresSafeArea())
        .animation(.snappy(duration: 0.25), value: app.state)
        .sheet(item: $sheet) { s in
            Group {
                switch s {
                case .settings: SettingsView()
                case .library: LibraryView()
                }
            }
            .environment(app)
            .environment(\.layoutDirection, app.language == .ar ? .rightToLeft : .leftToRight)
        }
        .task {
            await app.refresh()
            #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-selftest") { return await SelfTest.run(app.web) }
            if let i = arguments.firstIndex(of: "-screen") { return sheet = Sheet(rawValue: arguments[i + 1]) }
            #endif
            if app.ready.isEmpty { sheet = .settings }
        }
    }

    private var topBar: some View {
        HStack(spacing: 18) {
            Text(app.wake.shortName).font(.title2.bold()).lineLimit(1)
            Text(status).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Button { app.newConversation() } label: { Image(systemName: "square.and.pencil") }
                .accessibilityLabel(app.t("محادثة جديدة", "New conversation"))
            Button { sheet = .library } label: { Image(systemName: "square.stack") }
                .accessibilityLabel(app.t("المهام والذاكرة", "Tasks and memory"))
            Button { sheet = .settings } label: { Image(systemName: "gearshape") }
                .accessibilityLabel(app.t("الإعدادات", "Settings"))
        }
        .font(.title3)
        .tint(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private var status: String {
        switch app.state {
        case .idle: return app.answersToName && app.isListening ? app.t("قول «\(app.wake.name)»", "Say “\(app.wake.name)”") : app.isListening ? app.t("عم اسمعك", "Listening") : app.t("جاهز", "Ready")
        case .thinking: return app.t("عم فكّر", "Thinking")
        case .acting: return app.t("عم نفّذ", "Working")
        case .paused: return app.t("متوقف مؤقتاً", "Paused")
        case .waitingForAnswer: return app.t("بانتظار جوابك", "Waiting for you")
        case .waitingForApproval: return app.t("بانتظار موافقتك", "Needs your approval")
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if !app.partial.isEmpty {
                Text(app.partial).font(.callout).foregroundStyle(.secondary).lineLimit(2).padding(.horizontal, 20)
            }
            HStack(spacing: 12) {
                TextField(app.t("اكتب أو احكي شو بدك", "Type or say what you want"), text: $typed)
                    .submitLabel(.send)
                    .onSubmit { app.send(typed); typed = "" }
                    .padding(.horizontal, 16)
                    .frame(height: 48)
                    .background(.white.opacity(0.08), in: Capsule())
                if app.state != .idle {
                    Button { app.stop() } label: {
                        Image(systemName: "stop.fill").frame(width: 48, height: 48).background(.red, in: Circle())
                    }
                    .accessibilityLabel(app.t("وقف", "Stop"))
                }
                MicButton()
            }
            .tint(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct ModePicker: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        Picker(app.t("شو بيتحكم", "Control"), selection: $app.mode) {
            Text(app.t("كل الهاتف", "Whole phone")).tag(ControlMode.phone)
            Text(app.t("المتصفح", "Browser")).tag(ControlMode.web)
        }
        .pickerStyle(.segmented)
        .disabled(app.lesson != nil)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}

/// Walks through pairing and the first connection.
struct PhoneSetupCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if app.pairing.isPaired { connect } else { pair }
        }
        .controlSize(.large)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 12)
        .onChange(of: app.pairing.isPaired) { _, paired in if paired { app.connectPhone() } }
    }

    @ViewBuilder private var pair: some View {
        Text(app.t("اقرن نبرة بالآيفون (مرة وحدة)", "Pair Nabra with this iPhone (once)")).font(.headline)
        switch app.pairing.state {
        case .waiting(let code, let isRetry):
            if let code { Text(code).font(.system(.largeTitle, design: .monospaced)).textSelection(.enabled) }
            Text(isRetry ? app.t("ما زبطت. اضغط Pair بالإعدادات مرة تانية.", "That didn't work. Tap Pair in Settings again.")
                : app.t("روح عالإعدادات ← الخصوصية والأمان ← وضع المطوّر ← Pair with Nabra. الرمز بيوصلك بإشعار.",
                        "Go to Settings → Privacy & Security → Developer Mode → Pair with Nabra. The code arrives as a notification."))
                .foregroundStyle(.secondary)
            Button(app.t("إلغاء", "Cancel")) { app.pairing.cancel() }.buttonStyle(.bordered).tint(.white)
        case .idle, .failed:
            if case .failed(let why) = app.pairing.state { Text(why).font(.footnote).foregroundStyle(.orange) }
            Text(app.t("بعد الاقتران بيقدر نبرة يشوف ويضغط بكل تطبيقاتك وقت تطلب. لازم وضع المطوّر شغال.",
                       "After pairing, Nabra can see and touch all your apps when you ask. Developer Mode must be on."))
                .foregroundStyle(.secondary)
            Button(app.t("ابدأ الاقتران", "Start pairing")) { app.pairing.start(language: app.language) }.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder private var connect: some View {
        switch app.phoneStatus {
        case .connecting:
            HStack(spacing: 12) {
                ProgressView()
                Text(app.t("عم وصّل. أول مرة بتاخد دقيقة وبتنزّل 20MB من ملفات آبل.", "Connecting. The first time takes a minute and downloads 20 MB of Apple's files."))
            }
        case .cutCellular:
            Label(app.t("اطفي بيانات الهاتف لحظة", "Turn Cellular Data off for a moment"), systemImage: "antenna.radiowaves.left.and.right.slash").font(.headline)
            Text(app.t("اسحب من الزاوية اليمين فوق لتفتح مركز التحكم، واضغط على بيانات الهاتف لتطفيها. نبرة بيوصل لحاله، وبعدها بترجّعها.",
                       "Swipe down from the top-right corner for Control Center and tap Cellular Data off. Nabra connects by itself, then you turn it back on."))
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                ProgressView()
                Button(app.t("إلغاء", "Cancel")) { app.disconnectPhone() }.buttonStyle(.bordered).tint(.white)
            }
        case .restoreCellular:
            Label(app.t("هلق رجّع شغّل بيانات الهاتف", "Now turn Cellular Data back on"), systemImage: "antenna.radiowaves.left.and.right").font(.headline)
            HStack(spacing: 12) {
                ProgressView()
                Text(app.t("عم جهّز ملفات آبل، وبدها إنترنت.", "Getting Apple's files ready, which needs the internet.")).foregroundStyle(.secondary)
            }
        default:
            if case .failed(let why) = app.phoneStatus { Text(why).font(.footnote).foregroundStyle(.orange) }
            Text(app.t("مقترن. وصّل قبل ما تبلّش، ووافق على الـ VPN المحلي: ما بيطلع من جهازك، بس بيوقف أي VPN تاني.",
                       "Paired. Connect before you start and allow the local VPN. It never leaves your iPhone, but it turns off any other VPN."))
                .foregroundStyle(.secondary)
            Button(app.t("وصّل", "Connect")) { app.connectPhone() }.buttonStyle(.borderedProminent)
        }
    }
}

private struct AddressBar: View {
    @Environment(AppModel.self) private var app
    @State private var address = ""

    var body: some View {
        HStack(spacing: 10) {
            Button { app.web.webView.goBack() } label: { Image(systemName: "chevron.backward") }
                .accessibilityLabel(app.t("الصفحة السابقة", "Previous page"))
            TextField(app.t("ابحث أو اكتب عنوان موقع", "Search or enter address"), text: $address)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.webSearch)
                .submitLabel(.go)
                .onSubmit { app.openAddress(address); address = "" }
        }
        .font(.subheadline)
        .tint(.white)
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(.white.opacity(0.06), in: Capsule())
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}

/// Shown while the person demonstrates a task.
private struct LessonBar: View {
    @Environment(AppModel.self) private var app
    @State private var isNaming = false
    @State private var name = ""

    var body: some View {
        let steps = app.lesson?.finished() ?? []
        VStack(alignment: .leading, spacing: 12) {
            Label(app.t("عم اتعلّم. اعمل المهمة قدامي.", "Learning. Do the task in front of me."), systemImage: "record.circle")
                .foregroundStyle(.red)
            Text(steps.last?.line ?? app.t("كلمات السر ما بتنحفظ.", "Passwords are never saved."))
                .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            HStack {
                Button(app.t("حفظ (\(steps.count))", "Save (\(steps.count))")) { isNaming = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(steps.isEmpty)
                Button(app.t("إلغاء", "Cancel")) { app.finishLesson(name: nil) }.buttonStyle(.bordered).tint(.white)
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .alert(app.t("شو اسم المهمة؟", "Name this task"), isPresented: $isNaming) {
            TextField(app.t("مثلاً: جدول الباص", "For example: bus times"), text: $name)
            Button(app.t("حفظ", "Save")) { app.finishLesson(name: name); name = "" }
            Button(app.t("إلغاء", "Cancel"), role: .cancel) {}
        }
    }
}

private struct MicButton: View {
    @Environment(AppModel.self) private var app
    private let live = Color(red: 0.36, green: 0.86, blue: 0.70)

    var body: some View {
        Button { app.toggleListening() } label: {
            Image(systemName: app.isListening ? "waveform" : "mic.fill")
                .font(.title2)
                .foregroundStyle(app.isListening ? Color.black : Color.white)
                .frame(width: 60, height: 60)
                .background(app.isListening ? live : Color.white.opacity(0.16), in: Circle())
                .background(Circle().fill(live.opacity(0.3)).scaleEffect(app.isListening ? 1 + CGFloat(app.level) * 0.5 : 1))
                .animation(.linear(duration: 0.08), value: app.level)
        }
        .accessibilityLabel(app.isListening ? app.t("وقف الاستماع", "Stop listening") : app.t("ابدأ الاستماع", "Start listening"))
    }
}

private struct ApprovalCard: View {
    @Environment(AppModel.self) private var app
    let question: String

    var body: some View {
        VStack(spacing: 12) {
            Text(question).multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button(app.t("موافق", "Go ahead")) { app.send(app.t("نعم", "Yes")) }.buttonStyle(.borderedProminent).tint(.green)
                Button(app.t("لا", "No")) { app.send(app.t("لا", "No")) }.buttonStyle(.bordered).tint(.white)
            }
            .controlSize(.large)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 14)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

private struct FeedView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if app.feed.isEmpty {
                        Text(app.mode == .phone ? app.t("جرّب: «افتح واتساب» أو «شو آخر إيميل وصلني؟»", "Try “Open WhatsApp” or “What’s my latest email?”") : app.t("جرّب: «شو أهم الأخبار اليوم؟» أو «كل يوم 8 لخصلي الأخبار»",
                                   "Try “What's in the news today?” or “Every day at 8 summarise the news”"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(app.feed) { item in row(item).id(item.id) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
            }
            .onChange(of: app.feed.last) { _, last in
                if let last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private func row(_ item: FeedItem) -> some View {
        switch item.kind {
        case .user: Text(item.text).foregroundStyle(.secondary)
        case .agent: Text(item.text).textSelection(.enabled)
        case .action: Label(item.text, systemImage: "hand.tap").font(.footnote).foregroundStyle(.teal)
        case .error: Label(item.text, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
        }
    }
}

private struct BrowserView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

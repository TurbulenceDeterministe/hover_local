import AppKit
import DiveKit
import SwiftUI

/// The setup window: a first-launch walk-through (welcome, terms, permissions, vault, speech, ready), and the same
/// pages as tabs in Settings (⌘,).
struct SetupRoot: View {
    @ObservedObject var model: SetupModel
    @Environment(\.palette) private var p

    /// The window is exactly this size. The view says so itself: a hosting window otherwise takes the
    /// content's minimum height at its narrowest width (every text wrapped a word a line) as its floor.
    static let size = CGSize(width: 720, height: 560)

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: 64)
            Group {
                if model.mode == .settings {
                    switch model.tab {
                    case .permissions: PermissionsPage(model: model, compact: true)
                    case .vault: VaultPage(model: model, compact: true).padding(.vertical, 8)
                    case .shortcuts: ShortcutsPage()
                    }
                } else {
                    switch model.page {
                    case .welcome: WelcomePage(start: { model.next() })
                    case .terms: TermsPage(model: model)
                    case .permissions: PermissionsPage(model: model, compact: false)
                    case .vault: VaultPage(model: model, compact: false)
                    case .speech: SpeechPage(model: model)
                    case .ready: ReadyPage()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .transition(.opacity)
            if model.mode == .onboarding && model.page != .welcome { footer.frame(height: 72) }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(p.ground)
    }

    @ViewBuilder private var header: some View {
        if model.mode == .settings {
            HStack(spacing: 26) {
                ForEach(SetupModel.Tab.allCases, id: \.self) { tab in
                    TabWord(title: tab.rawValue, current: model.tab == tab) { model.tab = tab }
                }
            }
            .padding(.top, 22)
        } else if model.page != .welcome {
            HStack(spacing: 22) {
                Step(number: 1, title: "Privacy", state: stepState(.terms))
                Step(number: 2, title: "Permissions", state: stepState(.permissions))
                Step(number: 3, title: "Model", state: stepState(.vault))
                Step(number: 4, title: "Voice", state: stepState(.speech))
                Step(number: 5, title: "Ready", state: stepState(.ready))
            }
            .padding(.top, 24)
        } else {
            Color.clear
        }
    }

    private func stepState(_ page: SetupModel.Page) -> Step.State {
        page == model.page ? .current : (page.rawValue < model.page.rawValue ? .done : .ahead)
    }

    private var footer: some View {
        HStack {
            if model.page != .welcome {
                Button("Back") { model.back() }.buttonStyle(LinkButton())
            }
            Spacer()
            switch model.page {
            case .welcome:
                Button("Get started") { model.next() }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
            case .terms:
                Button("Continue") { model.acceptTerms() }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                    .disabled(!model.agrees)
            case .permissions:
                if !model.permissionsReady {
                    Button("Later") { model.next() }.buttonStyle(LinkButton()).padding(.trailing, 14)
                }
                Button("Continue") { model.next() }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                    .disabled(!model.permissionsReady)
            case .vault:
                if model.hasModel {
                    Button("Continue") { model.next() }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                } else if !model.signingIn && !model.localEditing {
                    Button("Later") { model.next() }.buttonStyle(LinkButton())
                }
            case .speech:
                if model.hasVoice {
                    Button("Continue") { model.next() }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                } else if !model.elevenWaiting && !model.saving(Vault.elevenLabs.id) {
                    Button("Later") { model.next() }.buttonStyle(LinkButton())
                }
            case .ready:
                Button(model.startsTalking ? "Start talking" : "Open Hover") { model.finish() }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 32)
    }
}

/// A step of the walk-through: number in a ring (a check once done), its name.
struct Step: View {
    enum State { case done, current, ahead }
    @Environment(\.palette) private var p
    let number: Int
    let title: String
    let state: State
    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if state == .done {
                    StatusMark(kind: .granted, size: 18)
                } else {
                    Circle().strokeBorder(state == .current ? p.accent : p.hairline, lineWidth: 1.5)
                    Text("\(number)").font(SetupTheme.sans(10.5, .semibold)).foregroundStyle(state == .current ? p.accent : p.faint)
                }
            }
            .frame(width: 18, height: 18)
            Text(title).font(SetupTheme.sans(13, state == .current ? .semibold : .medium))
                .foregroundStyle(state == .ahead ? p.faint : p.ink)
        }
    }
}

/// A tab as a plain word, the current one with a still 2 pt bar under it.
struct TabWord: View {
    @Environment(\.palette) private var p
    let title: String
    let current: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Text(title).font(SetupTheme.sans(13.5, current ? .semibold : .medium))
                    .foregroundStyle(current ? p.ink : p.soft)
                Rectangle().fill(current ? p.accent : (hover ? p.hairline : .clear)).frame(height: current ? 2 : 1)
            }
            .fixedSize()
        }
        .buttonStyle(.plain)
        .clickCursor()
        .onHover { hover = $0 }
    }
}

// MARK: pages

struct PageTitle: View {
    @Environment(\.palette) private var p
    let title: String?
    let lead: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title { Text(title).font(SetupTheme.sans(24, .semibold)).foregroundStyle(p.ink) }
            Text(lead).font(SetupTheme.sans(14)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WelcomeAnchors: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

struct WelcomePage: View {
    @Environment(\.palette) private var p
    let start: () -> Void
    /// Snapshots freeze the agent's pointer at a moment of its loop.
    nonisolated(unsafe) static var cursorTime: Double?
    var body: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 40)
            // The logo's place: the living cursor rests here between its visits to the button.
            Color.clear.frame(width: 56, height: 56)
                .anchorPreference(key: WelcomeAnchors.self, value: .bounds) { ["home": $0] }
            Text("Hover").font(SetupTheme.sans(34, .semibold)).foregroundStyle(p.ink).arrive(0.05)
            Text("Talk to your Mac. It listens, looks at your screen\nand does the clicking while you watch.")
                .font(SetupTheme.sans(15)).foregroundStyle(p.soft).multilineTextAlignment(.center).lineSpacing(3)
                .arrive(0.1)
            Button("Get started", action: start)
                .buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                .anchorPreference(key: WelcomeAnchors.self, value: .bounds) { ["button": $0] }
                .padding(.top, 14)
                .arrive(0.15)
            Text("A few minutes: three permissions, your model and your voice.")
                .font(SetupTheme.sans(12.5)).foregroundStyle(p.faint).padding(.top, 18).arrive(0.2)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DotGrid())
        .overlayPreferenceValue(WelcomeAnchors.self) { anchors in
            GeometryReader { geo in
                if let home = anchors["home"], let button = anchors["button"] {
                    AgentCursor(home: geo[home], target: geo[button], fixedTime: Self.cursorTime).arrive(0)
                }
            }
        }
    }
}

/// What leaves the Mac, then the user's agreement. The sentences describe what the code does and sum up the Privacy Policy:
/// keep them in step with both, and change `Terms.version` when they change.
struct TermsPage: View {
    @ObservedObject var model: SetupModel
    @State private var reading: Terms.Document?
    @Environment(\.palette) private var p
    private let facts = [
        (
            "rectangle.dashed.badge.record", "Screen and requests",
            "When you type or speak, your words, screen images and screen text are sent to H’s servers. Images are deleted once processed, the rest after 30 days (90 outside the EEA). No training on your data."
        ),
        (
            "mic", "Voice",
            "ElevenLabs or Gradium: audio goes to them, under their privacy policy. On-device model: audio stays on your Mac. The mic can hear people nearby."
        ),
        (
            "laptopcomputer", "On your Mac",
            "Keys and logs stay here. Logs never include your words or screenshots. Hover checks GitHub for updates at launch and daily, which shares your IP. You can turn this off in Settings."
        ),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageTitle(title: "What Hover does with your data", lead: "Hover doesn’t look at your screen or listen before you accept.")
                .arrive(0)
            VStack(spacing: 0) {
                ForEach(Array(facts.enumerated()), id: \.offset) { i, fact in
                    if i > 0 { Rectangle().fill(p.hairline).frame(height: 1).padding(.leading, 62) }
                    HStack(spacing: 14) {
                        RowIcon(symbol: fact.0)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fact.1).font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                            Text(fact.2).font(SetupTheme.sans(12.5)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 11)
                }
            }
            .panel()
            .arrive(0.08)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    Toggle("I accept the Terms of Use and have read the Privacy Policy", isOn: $model.agrees)
                    Spacer(minLength: 0)
                    Button("Terms") { reading = .terms }
                    Button("Privacy Policy") { reading = .privacy }
                }
                .buttonStyle(LinkButton())
            }
            .toggleStyle(CheckBox())
            .padding(.horizontal, 14)
            .arrive(0.12)
        }
        .padding(.horizontal, 48).padding(.top, 4)
        .sheet(item: $reading) { document in Themed { LegalPage(document) } }
    }
}

struct PermissionsPage: View {
    @ObservedObject var model: SetupModel
    let compact: Bool
    @Environment(\.palette) private var p
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageTitle(
                title: compact ? nil : "Let Hover see, hear and act",
                lead: "macOS asks you to allow each one. Granting them sends nothing anywhere."
            )
            .arrive(0)
            VStack(spacing: 0) {
                ForEach(Array(PermissionKind.allCases.enumerated()), id: \.element) { i, kind in
                    if i > 0 { Rectangle().fill(p.hairline).frame(height: 1).padding(.leading, 62) }
                    PermissionRow(model: model, kind: kind)
                }
            }
            .panel()
            .arrive(0.08)
            if model.asked.contains(.screen) && !model.granted(.screen) {
                HStack(spacing: 12) {
                    Text("Once it is on, choose Quit & Reopen when macOS asks. If it does not ask, reopen Hover here.")
                        .font(SetupTheme.sans(13)).foregroundStyle(p.soft)
                    Spacer()
                    Button("Reopen Hover") { model.relaunch() }.buttonStyle(QuietButton())
                }
                .transition(.opacity)
            }
            if model.granted(.screen) && Self.asksToBypassPicker {
                Text("If macOS asks whether Hover may access your screen and audio directly, click Allow.")
                    .font(SetupTheme.sans(13)).foregroundStyle(p.soft)
                    .transition(.opacity)
            }
            if compact { UpdateRow(model: model).panel() }
        }
        .padding(.horizontal, 48).padding(.top, compact ? 8 : 4)
        .onAppear { model.startPolling() }
    }

    /// macOS 15 and later ask again before a capture ("bypass the system private window picker"); macOS 14 does not.
    static let asksToBypassPicker = ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 15, minorVersion: 0, patchVersion: 0))
}

struct RowIcon: View {
    let symbol: String
    @Environment(\.palette) private var p
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(p.raised)
            RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(p.hairline, lineWidth: 1)
            Image(systemName: symbol).font(.system(size: 15, weight: .regular)).foregroundStyle(p.ink)
        }
        .frame(width: 34, height: 34)
    }
}

struct PermissionRow: View {
    @ObservedObject var model: SetupModel
    let kind: PermissionKind
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 14) {
            RowIcon(symbol: kind.symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title).font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                Text(kind.why).font(SetupTheme.sans(12.5)).foregroundStyle(p.soft)
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, 14).frame(height: 64)
    }

    @ViewBuilder private var trailing: some View {
        if model.granted(kind) {
            HStack(spacing: 7) {
                StatusMark(kind: .granted, size: 16)
                Text("Allowed").font(SetupTheme.sans(13, .medium)).foregroundStyle(p.ink)
            }
        } else if model.states[kind] == .denied {
            Button("Open Settings") { NSWorkspace.shared.open(kind.settingsURL) }.buttonStyle(QuietButton())
        } else if model.asked.contains(kind) {
            HStack(spacing: 10) {
                StatusMark(kind: .waiting, size: 16)
                Button("Show me") { model.allow(kind) }.buttonStyle(QuietButton())
            }
        } else {
            Button("Allow") { model.allow(kind) }.buttonStyle(QuietButton())
        }
    }
}

/// In Settings: the switch of the automatic updates, and a button to restart when one is ready.
struct UpdateRow: View {
    @ObservedObject var model: SetupModel
    @Environment(\.palette) private var p
    private var explanation: String {
        guard Updater.available else { return "This build comes from the source: it does not update itself." }
        return model.updateReady.map { "Hover \($0) is installed when you quit." } ?? "Hover checks GitHub daily and updates when you quit."
    }
    var body: some View {
        HStack(spacing: 14) {
            RowIcon(symbol: "arrow.down.circle")
            VStack(alignment: .leading, spacing: 2) {
                Text("Automatic updates").font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                Text(explanation).font(SetupTheme.sans(12.5)).foregroundStyle(p.soft)
            }
            Spacer()
            if let version = model.updateReady {
                Button("Restart for \(version)") { model.onRestartToUpdate?() }.buttonStyle(QuietButton()).fixedSize()
                    .help("Install Hover \(version) and open it")
            }
            Toggle("Automatic updates", isOn: Binding(get: { model.checksForUpdates }, set: { model.setUpdateChecks($0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(p.accent).disabled(!Updater.available)
        }
        .padding(.horizontal, 14).frame(height: 64)
    }
}

struct VaultPage: View {
    @ObservedObject var model: SetupModel
    let compact: Bool
    @Environment(\.palette) private var p
    @State private var advanced = false
    @State private var local = false
    @State private var visionEndpoints = false

    var body: some View {
        Group {
            if compact || local || visionEndpoints {
                ScrollView { content.padding(.horizontal, 48) }
            } else {
                content.padding(.horizontal, 48)
            }
        }
        .frame(maxHeight: .infinity, alignment: (compact || local || visionEndpoints) ? .top : .center)
        .onAppear { if !compact { local = model.hasLocalModel && !model.hasHoloKey } }
        .onChange(of: model.hasHoloKey) { _, _ in advanced = false }
        .onDisappear {
            visionEndpoints = false; model.leaveVault()
        }
    }

    @ViewBuilder private var content: some View {
        VStack(spacing: compact ? 12 : 20) {
            if !compact { header }
            if !compact && local {
                LocalModelCard(model: model)
                Button("H account") {
                    local = false
                    model.cancelLocalEdit()
                }.buttonStyle(LinkButton())
            } else {
                hConnection
                if compact {
                    LocalModelCard(model: model)
                } else {
                    Button(model.hasLocalModel ? "Manage local model" : "Use a local model") {
                        advanced = false
                        local = true
                        model.editLocalModel()
                    }.buttonStyle(LinkButton())
                }
            }
            if compact || visionEndpoints {
                EndpointProfilesCard(profiles: model.endpointProfiles, role: .vision)
            } else {
                Button("Image recognition endpoints") { visionEndpoints = true }.buttonStyle(LinkButton())
            }
            if compact {
                EndpointProfilesCard(profiles: model.endpointProfiles, role: .stt)
                LocalVoiceCard(model: model)
                ForEach(Vault.items.filter { !$0.required }) { item in
                    SpeechConnectionCard(model: model, item: item)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var header: some View {
        VStack(spacing: 8) {
            if !local {
                HoloCursor(size: 76)
                    .background(RoundedRectangle(cornerRadius: 19, style: .continuous).fill(p.panel))
                    .background(DotGrid().frame(width: 350, height: 128))
                    .padding(.bottom, 12)
            }
            Text(
                local
                    ? (model.hasLocalModel ? "Your local model" : "Connect your local model")
                    : (model.hasHoloKey ? "Your H account" : "Connect your H account")
            )
            .font(SetupTheme.sans(24, .semibold)).foregroundStyle(p.ink)
            if local {
                Text("An OpenAI-compatible server on this Mac or your network. No H account needed.")
                    .font(SetupTheme.sans(14)).foregroundStyle(p.soft).multilineTextAlignment(.center)
            } else if model.hasHoloKey && !advanced {
                VaultStatus(model: model, item: Vault.hModels)
            } else if !model.hasHoloKey {
                Text("Use Holo models to answer questions and take action on your Mac.")
                    .font(SetupTheme.sans(14)).foregroundStyle(p.soft)
            }
        }
        .arrive(0)
    }

    @ViewBuilder private var hConnection: some View {
        if model.hasHoloKey && !compact && !advanced {
            Button("Manage connection") { advanced = true }.buttonStyle(LinkButton())
        } else if model.hasHoloKey || advanced {
            VaultCard(model: model, item: Vault.hModels)
            if advanced {
                Button(model.hasHoloKey ? "Back to account" : "Back to sign-in") {
                    advanced = false
                    model.replacing.remove(Vault.hModels.id)
                    model.drafts["HOLO_API_KEY"] = nil
                    if !model.hasHoloKey { model.checks["HOLO_API_KEY"] = nil }
                }.buttonStyle(LinkButton())
            }
        } else if compact {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("H account").font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                    loginDetail
                }
                Spacer()
                loginActions.disabled(model.elevenWaiting)
            }
            .padding(16).panel()
        } else {
            VStack(spacing: 14) {
                loginActions
                loginDetail.multilineTextAlignment(.center).frame(maxWidth: 420)
            }
        }
    }

    @ViewBuilder private var loginDetail: some View {
        if case .failed(let reason) = model.signIn {
            Text(reason).foregroundStyle(p.bad).font(SetupTheme.sans(13)).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Sign in with Google in your browser. Hover creates a key for this Mac and saves it there.")
                .font(SetupTheme.sans(12.5)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var loginActions: some View {
        if model.signingIn {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    StatusMark(kind: .waiting, size: 15)
                    Text(model.signIn == .waiting ? "Waiting for your browser…" : "Connecting to H…")
                        .font(SetupTheme.sans(13, .medium)).foregroundStyle(p.ink)
                }
                Button("Cancel") { model.cancelSignIn() }.buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
            }
        } else {
            VStack(spacing: 12) {
                Button(action: model.connect) {
                    HStack(spacing: 8) {
                        Text("Sign in with H")
                        Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold))
                    }
                    .frame(width: compact ? 144 : nil)
                }.buttonStyle(PrimaryButton()).keyboardShortcut(compact ? nil : .defaultAction)
                Button("Advanced") {
                    model.cancelSignIn()
                    model.cancelLocalEdit()
                    local = false
                    advanced = true
                }.buttonStyle(LinkButton()).help("Use an H API key")
            }
        }
    }
}

private struct LocalModelCard: View {
    @ObservedObject var model: SetupModel
    @Environment(\.palette) private var p
    @State private var confirmRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                RowIcon(symbol: "laptopcomputer")
                VStack(alignment: .leading, spacing: 4) {
                    Text("Local model").font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                    Text(summary)
                        .font(SetupTheme.sans(12.5)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if !model.localEditing {
                    Button(model.hasLocalModel ? "Replace" : "Connect") { model.editLocalModel() }
                        .buttonStyle(QuietButton()).fixedSize()
                }
            }
            if model.localEditing {
                form
            } else if model.hasLocalModel {
                configured
            }
        }
        .padding(16).panel()
    }

    private var summary: String {
        if model.localEditing { return "Connect an OpenAI-compatible server on this Mac or your network." }
        if model.hasLocalModel { return "\(model.localModel) · \(model.localEndpoint)" }
        return "On this Mac or your network. No H account needed."
    }

    @ViewBuilder private var form: some View {
        Text("Use the base URL, usually ending in /v1. /chat/completions is added automatically.")
            .font(SetupTheme.sans(12.5)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
        LocalModelField("Endpoint", placeholder: "http://127.0.0.1:11434/v1", text: $model.localEndpoint)
        LocalModelField("Model", placeholder: "qwen2.5-coder:7b", text: $model.localModel)
        LocalModelField("API key", placeholder: "Optional", text: $model.localAPIKey, secure: true) {
            model.saveLocalModel()
        }
        Text("Leaving the API key blank removes any key saved by Hover.")
            .font(SetupTheme.sans(12)).foregroundStyle(p.faint).fixedSize(horizontal: false, vertical: true)
        if let check = model.localCheck { LocalModelCheck(check: check) }
        HStack(spacing: 12) {
            Spacer()
            Button("Cancel") { model.cancelLocalEdit() }.buttonStyle(LinkButton())
            Button("Save") { model.saveLocalModel() }.buttonStyle(QuietButton())
                .disabled(
                    model.localEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || model.localModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder private var configured: some View {
        HStack(spacing: 12) {
            if model.localChecking {
                HStack(spacing: 7) {
                    StatusMark(kind: .waiting, size: 14)
                    Text("Checking").font(SetupTheme.sans(13)).foregroundStyle(p.soft)
                }
            } else {
                LocalModelCheck(check: model.localCheck ?? .ok("Configured"))
            }
            Spacer()
            Button("Check") { model.checkLocalModel() }.buttonStyle(LinkButton()).disabled(model.localChecking)
            Button("Remove") { confirmRemoval = true }.buttonStyle(LinkButton())
                .alert("Remove the local model?", isPresented: $confirmRemoval) {
                    Button("Remove", role: .destructive) { model.removeLocalModel() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Hover will use your H account if one is connected.")
                }
        }
    }
}

private struct LocalModelField: View {
    let title: String
    let placeholder: String
    let text: Binding<String>
    let secure: Bool
    let onSubmit: (() -> Void)?
    @Environment(\.palette) private var p

    init(_ title: String, placeholder: String, text: Binding<String>, secure: Bool = false, onSubmit: (() -> Void)? = nil) {
        self.title = title
        self.placeholder = placeholder
        self.text = text
        self.secure = secure
        self.onSubmit = onSubmit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(SetupTheme.sans(12, .medium)).foregroundStyle(p.soft)
            Group {
                if secure {
                    SecureField(placeholder, text: text).onSubmit { onSubmit?() }
                } else {
                    TextField(placeholder, text: text).onSubmit { onSubmit?() }
                }
            }
            .textFieldStyle(.plain)
            .font(SetupTheme.mono(13))
            .foregroundStyle(p.ink)
            .padding(.horizontal, 10).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.raised))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.hairline, lineWidth: 1))
        }
    }
}

private struct LocalModelCheck: View {
    let check: Vault.Check
    @Environment(\.palette) private var p
    private var status: (text: String, ok: Bool) {
        switch check {
        case .ok(let text): return (text, true)
        case .refused(let text), .unreachable(let text): return (text, false)
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            StatusMark(kind: status.ok ? .granted : .denied, size: 14)
            Text(status.text)
                .font(SetupTheme.sans(13, status.ok ? .medium : .regular))
                .foregroundStyle(status.ok ? p.ink : p.bad).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct EndpointProfilesCard: View {
    @ObservedObject var profiles: EndpointProfilesModel
    let role: EndpointRole
    @Environment(\.palette) private var p
    @State private var confirmRemoval = false
    @State private var removingID = ""

    private var title: String { role == .stt ? "Speech-to-text endpoints" : "Image recognition endpoints" }
    private var detail: String {
        role == .stt
            ? "Several OpenAI-compatible transcription servers. Choose one here or in the Speech menu."
            : "Image requests use the active profile; text-only requests stay on the chat model."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                    Text(detail).font(SetupTheme.sans(12.5)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Add") { profiles.beginAdd(role) }.buttonStyle(QuietButton()).fixedSize()
            }
            rows
            if profiles.editingRole == role { form }
        }
        .padding(16).panel()
        .alert("Remove endpoint?", isPresented: $confirmRemoval) {
            Button("Remove", role: .destructive) {
                if let profile = profiles.profiles(role).first(where: { $0.id == removingID }) { profiles.remove(profile) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The profile and the API key saved by Hover will be removed from this Mac.")
        }
    }

    @ViewBuilder private var rows: some View {
        if role == .vision { chatRow }
        let items = profiles.profiles(role)
        if items.isEmpty, profiles.editingRole != role {
            Text(role == .stt ? "No custom STT profile." : "No custom vision profile.")
                .font(SetupTheme.sans(12.5)).foregroundStyle(p.faint)
        }
        ForEach(items) { profile in
            Rectangle().fill(p.hairline).frame(height: 1)
            row(profile)
        }
    }

    private var chatRow: some View {
        Button(action: profiles.useChatForVision) {
            HStack(spacing: 9) {
                Image(systemName: profiles.activeVisionID == nil ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(profiles.activeVisionID == nil ? p.accent : p.faint)
                Text("Same as chat model").font(SetupTheme.sans(13, .medium)).foregroundStyle(p.ink)
                Spacer()
                if profiles.activeVisionID == nil {
                    Text("Active").font(SetupTheme.sans(12)).foregroundStyle(p.faint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Use the chat model for images")
    }

    private func row(_ profile: EndpointProfile) -> some View {
        let active = profiles.isActive(profile)
        let checking = profiles.checking.contains(profile.id)
        return HStack(spacing: 9) {
            Button {
                profiles.select(profile)
            } label: {
                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(active ? p.accent : p.faint)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Use \(profile.name)")
            .help("Use this endpoint")

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(profile.name).font(SetupTheme.sans(13, .semibold)).foregroundStyle(p.ink)
                    if active { Text("Active").font(SetupTheme.sans(11)).foregroundStyle(p.faint) }
                }
                Text("\(profile.model) · \(profile.baseURL)")
                    .font(SetupTheme.mono(11)).foregroundStyle(p.faint).lineLimit(1).truncationMode(.middle)
                if checking {
                    HStack(spacing: 6) {
                        StatusMark(kind: .waiting, size: 12)
                        Text("Checking").font(SetupTheme.sans(12)).foregroundStyle(p.soft)
                    }
                } else if let check = profiles.checks[profile.id] {
                    LocalModelCheck(check: check)
                }
            }
            Spacer(minLength: 4)
            Button("Check") { profiles.check(profile) }.buttonStyle(LinkButton()).disabled(checking).fixedSize()
            Button("Edit") { profiles.beginEdit(profile) }.buttonStyle(LinkButton()).fixedSize()
            Button("Remove") {
                removingID = profile.id; confirmRemoval = true
            }.buttonStyle(LinkButton()).fixedSize()
        }
        .padding(.vertical, 7)
    }

    @ViewBuilder private var form: some View {
        Rectangle().fill(p.hairline).frame(height: 1)
        LocalModelField("Name", placeholder: role == .stt ? "My Whisper server" : "My vision server", text: $profiles.name)
        LocalModelField(
            "Endpoint",
            placeholder: role == .stt ? "http://127.0.0.1:18004/v1" : "http://127.0.0.1:8000/v1",
            text: $profiles.endpoint)
        LocalModelField("Model", placeholder: role == .stt ? "whisper-large-v3" : "my-vision-model", text: $profiles.model)
        LocalModelField("API key", placeholder: "Optional", text: $profiles.apiKey, secure: true) { profiles.save() }
        Text("Leaving the API key blank removes any key saved by Hover for this profile.")
            .font(SetupTheme.sans(12)).foregroundStyle(p.faint).fixedSize(horizontal: false, vertical: true)
        if let error = profiles.formError {
            Text(error).font(SetupTheme.sans(12)).foregroundStyle(p.bad).fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 12) {
            Spacer()
            Button("Cancel") { profiles.cancelEditing() }.buttonStyle(LinkButton())
            Button("Save") { profiles.save() }.buttonStyle(QuietButton())
                .disabled(
                    profiles.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || profiles.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || profiles.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}

/// Setup's voice step: a model on this Mac, or ElevenLabs with the user's own account or key.
struct SpeechPage: View {
    @ObservedObject var model: SetupModel
    @State private var sttEndpoints = false

    var body: some View {
        Group {
            if sttEndpoints {
                ScrollView { content }
            } else {
                content
            }
        }
        .frame(maxHeight: .infinity, alignment: sttEndpoints ? .top : .center)
        .onDisappear {
            sttEndpoints = false; model.leaveVault()
        }
    }

    @ViewBuilder private var content: some View {
        VStack(spacing: 22) {
            PageTitle(title: "How should Hover hear you?", lead: "Choose what turns your voice into text. You can change it later in Settings.")
                .arrive(0)
            VStack(spacing: 12) {
                SpeechConnectionCard(model: model, item: Vault.elevenLabs)
                LocalVoiceCard(model: model)
                if sttEndpoints {
                    EndpointProfilesCard(profiles: model.endpointProfiles, role: .stt)
                } else {
                    Button("Speech-to-text endpoints") { sttEndpoints = true }.buttonStyle(LinkButton())
                }
            }
            .arrive(0.08)
        }
        .padding(.horizontal, 48).padding(.top, 4)
    }
}

/// Parakeet: what it is, its download, and its removal in Settings.
private struct LocalVoiceCard: View {
    @ObservedObject var model: SetupModel
    @Environment(\.palette) private var p
    @State private var confirmRemoval = false
    private var megabytes: Int { Int(ParakeetDownload.size / 1_000_000) }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("On this Mac").font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                    Text("Free, no account").font(SetupTheme.sans(12)).foregroundStyle(p.faint)
                }
                detail.font(SetupTheme.sans(12.5)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
                if case .downloading(let share) = model.localVoice {
                    Capsule().fill(p.hairline).frame(height: 4)
                        .overlay(alignment: .leading) {
                            GeometryReader { geo in Capsule().fill(p.accent).frame(width: max(4, geo.size.width * share)) }
                        }
                        .padding(.top, 6)
                        .accessibilityElement().accessibilityLabel("Voice model download").accessibilityValue("\(Int(share * 100)) percent")
                }
            }
            Spacer()
            action
        }
        .padding(16).panel()
    }

    @ViewBuilder private var detail: some View {
        switch model.localVoice {
        case .downloading(let share):
            Text("Downloading, \(Int(share * Double(megabytes))) of \(megabytes) MB. You can go on meanwhile.")
        case .preparing: Text("Getting it ready for this Mac. This takes up to a minute, once.")
        case .failed(let reason): Text(reason).foregroundStyle(p.bad)
        case .absent, .ready: Text("NVIDIA’s Parakeet hears English, French and eight more European languages here. Your audio never leaves this Mac.")
        }
    }

    @ViewBuilder private var action: some View {
        switch model.localVoice {
        case .absent, .failed:
            let title = model.localVoice == .absent ? "Download \(megabytes) MB" : "Try again"
            if model.mode == .onboarding {
                Button(title) { model.downloadVoice() }.buttonStyle(PrimaryButton())
            } else {
                Button(title) { model.downloadVoice() }.buttonStyle(QuietButton())
            }
        case .downloading: Button("Cancel") { model.cancelVoice() }.buttonStyle(LinkButton())
        case .preparing: StatusMark(kind: .waiting, size: 16)
        case .ready:
            HStack(spacing: 14) {
                HStack(spacing: 7) {
                    StatusMark(kind: .granted, size: 16)
                    Text("Ready").font(SetupTheme.sans(13, .medium)).foregroundStyle(p.ink)
                }
                if model.mode == .settings {
                    Button("Remove") { confirmRemoval = true }.buttonStyle(LinkButton())
                        .alert("Remove the voice model?", isPresented: $confirmRemoval) {
                            Button("Remove", role: .destructive) { model.removeVoice() }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("This frees \(megabytes) MB. You can download it again at any time.")
                        }
                }
            }
        }
    }
}

private struct SpeechConnectionCard: View {
    @ObservedObject var model: SetupModel
    let item: Vault.Item
    @Environment(\.palette) private var p
    private var eleven: Bool { item == Vault.elevenLabs }
    private var signedIn: Bool { eleven && model.elevenConnected }
    private var hasKey: Bool { model.inVault[item.id] == true || model.elsewhere[item.id] == true }

    var body: some View {
        if signedIn || hasKey || model.replacing.contains(item.id) {
            VaultCard(model: model, item: item)
        } else {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.title).font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                        if model.mode == .settings {
                            Text("Optional").font(SetupTheme.sans(12)).foregroundStyle(p.faint)
                        } else if eleven {
                            Text("Best quality").font(SetupTheme.sans(12)).foregroundStyle(p.faint)
                        }
                    }
                    if case .refused(let text) = model.checks[item.id] {
                        Text(text).font(SetupTheme.sans(12.5)).foregroundStyle(p.bad).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(
                            eleven
                                ? "Your voice is sent to ElevenLabs. Its sign-in asks for more than dictation; a key does not."
                                : "Gradium transcribes your audio in the cloud. Open Studio to create a key, then paste it here."
                        )
                        .font(SetupTheme.sans(12.5)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                VStack(spacing: 10) {
                    if eleven && model.elevenWaiting {
                        HStack(spacing: 7) {
                            StatusMark(kind: .waiting, size: 15)
                            Text("Waiting for your browser…").font(SetupTheme.sans(13, .medium)).foregroundStyle(p.ink)
                        }
                        Button("Cancel") { model.cancelSignIn() }.buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
                    } else {
                        if !eleven || ElevenLabsConnection.supported {
                            Button(action: connect) {
                                HStack(spacing: 7) {
                                    Text("Connect \(item.title)")
                                    Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                                }
                                .frame(width: 152)
                            }.buttonStyle(QuietButton()).disabled(model.signingIn || model.elevenWaiting)
                        }
                        Button(eleven && !ElevenLabsConnection.supported ? "Use API key" : "Advanced") {
                            manual()
                        }.buttonStyle(LinkButton()).help("Enter your \(item.title) API key")
                    }
                }
            }
            .padding(16).panel()
        }
    }

    private func manual() {
        model.checks[item.id] = nil
        model.replacing.insert(item.id)
    }

    private func connect() {
        if eleven {
            model.connectElevenLabs()
        } else {
            manual()
            if let link = item.link { NSWorkspace.shared.open(link) }
        }
    }
}

struct VaultCard: View {
    @ObservedObject var model: SetupModel
    let item: Vault.Item
    @Environment(\.palette) private var p

    @State private var confirmDisconnect = false
    private var signedIn: Bool { item == Vault.elevenLabs && model.elevenConnected }
    private var saved: Bool { signedIn || model.inVault[item.id] == true }
    private var elsewhere: Bool { model.elsewhere[item.id] == true }
    private var required: Bool { item.required && !(item == Vault.hModels && model.hasLocalModel) }
    private var editing: Bool { (!saved && !elsewhere) || model.replacing.contains(item.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.title).font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                if required || model.mode == .settings {
                    Text(required ? "Required" : "Optional").font(SetupTheme.sans(12)).foregroundStyle(p.faint)
                }
                Spacer()
                if !signedIn, let link = item.link {
                    Button(item.linkTitle) { NSWorkspace.shared.open(link) }.buttonStyle(LinkButton())
                }
            }
            if editing || required {
                Text(item.detail).font(SetupTheme.sans(12.5)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
            }
            if editing {
                HStack(spacing: 10) {
                    SecureField(item.placeholder, text: Binding(get: { model.drafts[item.id] ?? "" }, set: { model.drafts[item.id] = $0 }))
                        .textFieldStyle(.plain)
                        .font(SetupTheme.mono(13))
                        .foregroundStyle(p.ink)
                        .padding(.horizontal, 10).frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.raised))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.hairline, lineWidth: 1))
                        .disabled(model.saving(item.id))
                        .onSubmit { model.save(item.id) }
                    if model.saving(item.id) {
                        StatusMark(kind: .waiting, size: 15).accessibilityLabel("Checking connection")
                    } else {
                        Button("Save") { model.save(item.id) }.buttonStyle(QuietButton())
                            .disabled((model.drafts[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if model.replacing.contains(item.id) {
                        Button("Cancel") {
                            model.cancelEdit(item.id)
                        }.buttonStyle(LinkButton())
                    }
                }
                if case .refused(let text) = model.checks[item.id] {
                    Text(text).font(SetupTheme.sans(12)).foregroundStyle(p.bad)
                }
            } else {
                HStack(spacing: 10) {
                    VaultStatus(model: model, item: item)
                    Spacer()
                    Button("Check") { model.check(item.id) }.buttonStyle(LinkButton())
                        .disabled(model.checking.contains(item.id))
                    if !signedIn {
                        Button(saved ? "Replace" : "Save in Vault") { model.replacing.insert(item.id) }.buttonStyle(QuietButton())
                    }
                    if saved && (required || signedIn) {
                        Button("Disconnect") { confirmDisconnect = true }.buttonStyle(LinkButton())
                            .alert(signedIn ? "Disconnect ElevenLabs?" : "Disconnect H on this Mac?", isPresented: $confirmDisconnect) {
                                Button("Disconnect", role: .destructive) { model.remove(item.id) }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text(
                                    signedIn
                                        ? "This removes Hover’s ElevenLabs session from this Mac. Other apps stay signed in."
                                        : "This removes your key from this Mac. To revoke it on H Platform, use Manage keys.")
                            }
                    } else if saved {
                        Button("Remove") { model.remove(item.id) }.buttonStyle(LinkButton())
                    }
                }
            }
            if item == Vault.elevenLabs && !editing {
                Toggle(isOn: Binding(get: { model.useElevenLabs }, set: { model.setElevenLabs($0) })) {
                    Text("Use ElevenLabs for speech recognition").font(SetupTheme.sans(13)).foregroundStyle(p.ink)
                }
                .toggleStyle(.switch).controlSize(.small).tint(p.accent)
            }
        }
        .padding(16)
        .panel()
    }
}

private struct VaultStatus: View {
    @ObservedObject var model: SetupModel
    let item: Vault.Item
    @Environment(\.palette) private var p

    var body: some View {
        if model.checking.contains(item.id) {
            HStack(spacing: 7) {
                StatusMark(kind: .waiting, size: 14); Text("Checking").font(SetupTheme.sans(13)).foregroundStyle(p.soft)
            }
        } else if let check = model.checks[item.id] {
            switch check {
            case .ok(let text):
                HStack(spacing: 7) {
                    StatusMark(kind: .granted, size: 14); Text(text).font(SetupTheme.sans(13, .medium)).foregroundStyle(p.ink)
                }
            case .refused(let text), .unreachable(let text):
                HStack(spacing: 7) {
                    StatusMark(kind: .denied, size: 14); Text(text).font(SetupTheme.sans(13)).foregroundStyle(p.bad)
                }
            }
        } else {
            HStack(spacing: 7) {
                StatusMark(kind: .granted, size: 14)
                Text(
                    item == Vault.elevenLabs && model.elevenConnected
                        ? "Signed in with ElevenLabs" : model.inVault[item.id] == true ? "Saved on this Mac" : "Found in your environment"
                )
                .font(SetupTheme.sans(13, .medium)).foregroundStyle(p.ink)
            }
        }
    }
}

struct ReadyPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageTitle(title: "You're set", lead: "Say what you need, as you would to a person. Hover shows each step; your own clicks and keys interrupt it.")
                .arrive(0)
            ShortcutList().arrive(0.08)
        }
        .padding(.horizontal, 48).padding(.top, 4)
    }
}

struct ShortcutsPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageTitle(title: nil, lead: "They work from any app, while Hover is open.")
            ShortcutList()
        }
        .padding(.horizontal, 48).padding(.top, 8)
    }
}

struct ShortcutList: View {
    @Environment(\.palette) private var p
    let rows: [([String], String)] = [
        (["⌃", "H"], "Start or stop listening"),
        (["⌃", "⌘", "H"], "Type a request instead"),
        (["⌘", "⇧", "."], "Stop the task (or Esc twice)"),
    ]
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                if i > 0 { Rectangle().fill(p.hairline).frame(height: 1) }
                HStack {
                    Text(row.1).font(SetupTheme.sans(13.5)).foregroundStyle(p.ink)
                    Spacer()
                    HStack(spacing: 4) { ForEach(row.0, id: \.self) { KeyCap(text: $0) } }
                }
                .padding(.horizontal, 16).frame(height: 48)
            }
        }
        .panel()
    }
}

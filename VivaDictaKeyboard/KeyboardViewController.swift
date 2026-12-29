import SwiftUI
import UIKit

final class KeyboardViewController: UIInputViewController {
    private let channel = AppGroupCoordinator()
    private let state = KeyboardState()
    private var poll: Task<Void, Never>?
    private var inserted: UUID?

    override func viewDidLoad() {
        super.viewDidLoad()
        let keyboard = KeyboardPanel(state: state, action: { [weak self] in self?.handle($0) })
        let host = UIHostingController(rootView: keyboard)
        addChild(host)
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        let height = view.heightAnchor.constraint(equalToConstant: 282)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height, host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        poll?.cancel()
        state.reset()
        super.viewWillDisappear(animated)
    }

    override func textWillChange(_ textInput: (any UITextInput)?) { state.pending = nil }
    override func selectionWillChange(_ textInput: (any UITextInput)?) { state.pending = nil }

    private func refresh() {
        guard view.window != nil, textDocumentProxy.isSecureTextEntry != true,
            let current = channel.read(), current.id != inserted
        else {
            state.reset()
            return
        }
        if state.item != current { state.item = current }
        guard let request = state.pending else { return }
        let doc = textDocumentProxy.documentIdentifier
        if request.take != current.id || request.document != doc || current.phase == .failed {
            state.pending = nil
        } else if request.matches(current, document: doc) {
            insert(current)
        }
    }

    private func insert(_ item: Handoff) {
        let proxy = textDocumentProxy
        guard view.window != nil, proxy.isSecureTextEntry != true, item.phase == .result,
            !item.text.isEmpty, item.id != inserted, channel.read() == item
        else { return }
        let context = TextInsertionFormatter.getInsertionContext(from: proxy)
        inserted = item.id
        state.reset()
        proxy.insertText(TextInsertionFormatter.formatTextForInsertion(item.text, context: context))
    }

    private func handle(_ action: Key) {
        switch action {
        case .apply:
            guard let item = state.item, channel.read() == item else {
                refresh()
                return
            }
            if item.phase == .result {
                insert(item)
            } else if item.phase == .recording || item.phase == .decoding {
                state.pending =
                    state.pending == nil
                    ? InsertionRequest(take: item.id, document: textDocumentProxy.documentIdentifier) : nil
            }
        case .next:
            state.reset()
            advanceToNextInputMode()
        case .delete:
            state.pending = nil
            textDocumentProxy.deleteBackward()
        case .character(let value):
            state.pending = nil
            textDocumentProxy.insertText(value)
        }
    }
}

private enum Key {
    case character(String)
    case delete, next, apply
}

@MainActor @Observable
private final class KeyboardState {
    var item: Handoff?
    var pending: InsertionRequest?
    func reset() {
        item = nil
        pending = nil
    }
}

private struct KeyboardPanel: View {
    let state: KeyboardState
    let action: (Key) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL
    @State private var request: UUID?
    @State private var blocked = false
    @State private var shift = false
    @State private var numeric = false
    @State private var symbols = false
    private let digits = ["1234567890", "-/:;()€&@„“", ".,?!'"].map { $0.map(String.init) }
    private let extra = ["[]{}#%^*+=", "_\\|~<>$£¥•", ".,?!'"].map { $0.map(String.init) }

    private var rows: [[String]] {
        numeric ? (symbols ? extra : digits) : GermanLayout.iPhoneRows
    }

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                if state.item?.phase != .decoding {
                    let recording = state.item?.phase == .recording
                    Button {
                        blocked = false
                        request = UUID()
                        let command =
                            (recording ? state.item?.id : nil).map(AppGroupCoordinator.Command.stop) ?? .start
                        guard let url = AppGroupCoordinator().keyboardURL(for: command) else {
                            blocked = true
                            return
                        }
                        openURL(url) { accepted in
                            blocked = !accepted
                        }
                    } label: {
                        Label(
                            recording ? "Stopp" : "Diktieren", systemImage: recording ? "stop.fill" : "mic.fill"
                        )
                        .font(.subheadline.bold()).lineLimit(1)
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 40)
                        .foregroundStyle(.white)
                        .background(
                            recording ? Color.red : Color(red: 0.02, green: 0.42, blue: 0.41), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .task(id: request) {
                        guard request != nil else { return }
                        try? await Task.sleep(for: .seconds(3))
                        if !Task.isCancelled { blocked = true }
                    }
                }
                if blocked {
                    Text("Öffne WhisperLocal und versuche es erneut.").font(.footnote).lineLimit(2)
                } else if let item = state.item {
                    Text(
                        item.text.isEmpty
                            ? (item.phase == .recording ? "Ich höre zu …" : "Verarbeite …") : item.text
                    )
                    .lineLimit(2).truncationMode(.head).font(.footnote).privacySensitive()
                    Spacer(minLength: 0)
                    if item.phase != .failed {
                        Button(
                            item.phase == .result
                                ? "Einfügen" : state.pending == nil ? "Nach Stopp einfügen" : "Abbrechen"
                        ) { action(.apply) }
                        .buttonStyle(.borderedProminent).font(.footnote.bold()).lineLimit(1)
                        .minimumScaleFactor(0.75).layoutPriority(1)
                        .tint(Color(red: 0.02, green: 0.42, blue: 0.41))
                    }
                } else {
                    Text(request == nil ? "Diktat in WhisperLocal starten" : "Start angefordert …")
                        .font(.footnote).lineLimit(2).foregroundStyle(.secondary)
                }
            }.frame(height: 44).padding(.horizontal, 6)
                .onDisappear {
                    request = nil
                    blocked = false
                }
                .onChange(of: state.item?.phase) {
                    request = nil
                    blocked = false
                }
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                HStack(spacing: 4) {
                    if index == 2 {
                        if numeric {
                            Button(symbols ? "123" : "#+=") { symbols.toggle() }
                                .font(.callout).buttonStyle(KeyStyle(special: true)).frame(width: 50)
                        } else {
                            Button(
                                shift ? "Kleinbuchstaben" : "Großbuchstaben",
                                systemImage: shift ? "shift.fill" : "shift"
                            ) { shift.toggle() }
                            .labelStyle(.iconOnly).buttonStyle(KeyStyle(special: !shift)).frame(width: 44)
                        }
                    }
                    ForEach(row, id: \.self) { value in
                        let output = shift ? value.uppercased() : value
                        Button(output) {
                            action(.character(output))
                            shift = false
                        }
                    }
                    if index == 2 {
                        Button("Löschen", systemImage: "delete.left") { action(.delete) }
                            .buttonRepeatBehavior(.enabled)
                            .labelStyle(.iconOnly).buttonStyle(KeyStyle(special: true)).frame(width: 44)
                    }
                }.font(.system(size: shift ? 21 : 23))
            }
            HStack(spacing: 4) {
                Button(numeric ? "ABC" : "123") {
                    numeric.toggle()
                    shift = false
                    symbols = false
                }.frame(width: 48)
                Button("Tastatur wechseln", systemImage: "globe") { action(.next) }
                    .labelStyle(.iconOnly).frame(width: 36)
                Button("ß") { action(.character("ß")) }.buttonStyle(KeyStyle()).frame(width: 30)
                Button("Leerzeichen") { action(.character(" ")) }.buttonStyle(KeyStyle())
                Button(".") { action(.character(".")) }.buttonStyle(KeyStyle()).frame(width: 30)
                Button("Neue Zeile", systemImage: "return") { action(.character("\n")) }
                    .labelStyle(.iconOnly).frame(width: 60)
            }.font(.body).buttonStyle(KeyStyle(special: true))
        }
        .buttonStyle(KeyStyle()).padding(.horizontal, 4).padding(.bottom, 7)
        .background(
            scheme == .dark
                ? Color(red: 0.08, green: 0.19, blue: 0.20) : Color(red: 0.82, green: 0.92, blue: 0.92))
    }
}

private struct KeyStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    var special = false
    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        let key = dark ? Color(white: 0.32) : .white
        let function = dark ? Color(white: 0.21) : Color(red: 0.65, green: 0.78, blue: 0.79)
        configuration.label.lineLimit(1).minimumScaleFactor(0.65)
            .foregroundStyle(dark ? .white : .black)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background((special != configuration.isPressed) ? function : key, in: .rect(cornerRadius: 8))
            .shadow(color: .black.opacity(0.20), radius: 0.4, y: 1)
            .contentShape(.rect)
    }
}

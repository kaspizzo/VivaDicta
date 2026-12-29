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
    @State private var shift = false
    @State private var numeric = false
    private let digits = ["1234567890", "-/:;()€&@„“", ".,?!'#+"].map { $0.map(String.init) }

    var body: some View {
        VStack(spacing: 5) {
            HStack {
                if let item = state.item {
                    Text(
                        item.text.isEmpty
                            ? (item.phase == .recording ? "Aufnahme läuft …" : "Verarbeite …") : item.text
                    )
                    .lineLimit(2).truncationMode(.head).font(.footnote).privacySensitive()
                    Spacer()
                    if item.phase != .failed {
                        Button(
                            item.phase == .result
                                ? "Einfügen" : state.pending == nil ? "Nach Stopp einfügen" : "Abbrechen"
                        ) {
                            action(.apply)
                        }.buttonStyle(.borderedProminent).font(.footnote)
                    }
                } else {
                    Label("Diktat per Aktionstaste oder in WhisperLocal starten", systemImage: "waveform")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.frame(height: 52).padding(.horizontal, 6)
            ForEach((numeric ? digits : GermanLayout.iPhoneRows).enumerated(), id: \.offset) { index, row in
                HStack(spacing: 4) {
                    if index == 2 {
                        Button(
                            shift ? "Kleinbuchstaben" : "Großbuchstaben",
                            systemImage: shift ? "shift.fill" : "shift"
                        ) {
                            shift.toggle()
                        }.labelStyle(.iconOnly)
                    }
                    ForEach(row, id: \.self) { value in
                        let output = shift ? value.uppercased() : value
                        Button(output) {
                            action(.character(output))
                            shift = false
                        }
                    }
                    if index == 2 {
                        Button("Löschen", systemImage: "delete.left") { action(.delete) }.labelStyle(.iconOnly)
                    }
                }
            }
            HStack(spacing: 4) {
                Button("Tastatur wechseln", systemImage: "globe") { action(.next) }.labelStyle(.iconOnly)
                Button(numeric ? "ABC" : "123") {
                    numeric.toggle()
                    shift = false
                }
                Button("ß") { action(.character("ß")) }
                Button("Leerzeichen") { action(.character(" ")) }.frame(minWidth: 118)
                Button(".") { action(.character(".")) }
                Button("Neue Zeile", systemImage: "return") { action(.character("\n")) }.labelStyle(.iconOnly)
            }
        }.buttonStyle(KeyStyle()).tint(.teal).padding(5)
    }
}

private struct KeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.lineLimit(1).minimumScaleFactor(0.65)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background.opacity(configuration.isPressed ? 0.3 : 0.9), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
    }
}

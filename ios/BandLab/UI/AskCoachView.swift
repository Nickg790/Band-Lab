import SwiftUI

/// Ask the coach: a simple chat that sends your questions to Gemini and shows the answers.
/// Reached from More ▸ AI coach ▸ Ask the coach. The key lives in the Keychain (see CoachKeychain).
struct AskCoachView: View {
    @ObservedObject private var chat = CoachChat.shared
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if chat.messages.isEmpty { empty } else { transcript }
            composer
        }
        .screenBackground()
        .navigationTitle("Coach")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !chat.messages.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear") { chat.clear() }
                }
            }
        }
    }

    // MARK: Empty state

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(Theme.accent)
            if chat.hasKey {
                Text("Ask me anything").font(.headline)
                Text("Training, nutrition, recovery, supplements — I'll give you straight, evidence-based answers.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else {
                Text("Add your free Gemini key").font(.headline)
                Text("In More ▸ AI coach, paste a free key from aistudio.google.com/apikey. Then ask me anything about training, food or recovery.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Text("Answers come from Google's Gemini — don't include anything private.")
                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(chat.messages) { m in bubble(m).id(m.id) }
                    if chat.sending { typing.id("typing") }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
            }
            .onChange(of: chat.messages.count) { _, _ in scrollToEnd(proxy) }
            .onChange(of: chat.sending) { _, _ in scrollToEnd(proxy) }
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) {
            if chat.sending { proxy.scrollTo("typing", anchor: .bottom) }
            else if let last = chat.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
        }
    }

    private func bubble(_ m: CoachChat.Msg) -> some View {
        HStack {
            if m.role == .user { Spacer(minLength: 40) }
            Text(rendered(m.text))
                .font(.callout)
                .foregroundStyle(m.role == .user ? Color.white : Color.primary)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(m.role == .user ? Theme.accent : Theme.card,
                            in: RoundedRectangle(cornerRadius: 14))
                .textSelection(.enabled)
            if m.role == .coach { Spacer(minLength: 40) }
        }
    }

    private var typing: some View {
        HStack {
            ProgressView()
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            Spacer(minLength: 40)
        }
    }

    /// Light inline markdown (**bold**, _italic_, `code`), keeping the model's line breaks.
    private func rendered(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    // MARK: Composer

    private var composer: some View {
        VStack(spacing: 6) {
            if let e = chat.error {
                Text(e).font(.footnote).foregroundStyle(Theme.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask the coach…", text: $chat.input, axis: .vertical)
                    .lineLimit(1...5)
                    .padding(10)
                    .background(Theme.cardHigh, in: RoundedRectangle(cornerRadius: 12))
                    .focused($focused)
                Button {
                    focused = false
                    chat.send()
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title)
                }
                .disabled(chat.sending || chat.input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .background(Theme.bg)
    }
}

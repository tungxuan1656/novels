import SwiftUI

struct StudyPromptRow: View {
    let title: String
    let text: String
    let defaultText: String
    let maxChars: Int
    let onSave: (String, String) -> Bool

    @State private var isEditing = false

    var body: some View {
        Button {
            isEditing = true
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $isEditing) {
            StudyPromptEditorView(
                title: title,
                text: text,
                defaultText: defaultText,
                maxChars: maxChars,
                onSave: onSave
            )
        }
    }
}

private struct StudyPromptEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var initialText: String
    @State private var showSaveConflict = false

    let title: String
    let defaultText: String
    let maxChars: Int
    let onSave: (String, String) -> Bool

    init(title: String, text: String, defaultText: String, maxChars: Int, onSave: @escaping (String, String) -> Bool) {
        self.title = title
        _initialText = State(initialValue: text)
        self.defaultText = defaultText
        self.maxChars = maxChars
        self.onSave = onSave
        _draft = State(initialValue: text)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextEditor(text: $draft)
                    .font(.body)
                    .accessibilityLabel(Text(title))
                    .padding(12)
                    .onChange(of: draft) { _, value in
                        if value.count > maxChars {
                            draft = String(value.prefix(maxChars))
                        }
                    }

                Divider()
                editorFooter
            }
            .navigationTitle(title)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "common.cancel", defaultValue: "Hủy")) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "common.save", defaultValue: "Lưu")) {
                            if onSave(draft, initialText) {
                                dismiss()
                            } else {
                                showSaveConflict = true
                            }
                        }
                        .disabled(draft == initialText)
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 400)
        #endif
        .interactiveDismissDisabled(draft != initialText)
        .alert(
            String(localized: "settings.study.promptConflict.title", defaultValue: "Prompt đã thay đổi"),
            isPresented: $showSaveConflict
        ) {} message: {
            Text(String(
                localized: "settings.study.promptConflict.message",
                defaultValue: "Không ghi đè thay đổi mới. Bạn có thể sao chép bản nháp trước khi mở lại trình sửa."
            ))
        }
    }

    private var editorFooter: some View {
        HStack {
            Text("\(draft.count)/\(maxChars)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(draft.count >= maxChars ? .orange : .secondary)
            Spacer()
            Menu {
                Button(String(localized: "settings.ai.resetPreset", defaultValue: "Khôi phục mặc định")) {
                    draft = defaultText
                }
                .disabled(draft == defaultText)
            } label: {
                Label(
                    String(localized: "settings.study.promptActions", defaultValue: "Tùy chọn prompt"),
                    systemImage: "ellipsis.circle"
                )
                .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

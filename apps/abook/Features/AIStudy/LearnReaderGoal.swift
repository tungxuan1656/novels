import SwiftUI

struct LearnReaderGoal {
    let bookKey: String
    let importId: String
    let text: String
    let passage: PassageSelection?
    let unitIndex: Int

    func matches(_ attachment: BookAttachment) -> Bool {
        attachment.bookKey == bookKey && attachment.importId == importId
    }
}

extension EnvironmentValues {
    @Entry var startLearningFromReader: (@MainActor (LibraryItem, LearnReaderGoal?) async -> Bool)?
}

struct LearnReaderUnitUnlock: ViewModifier {
    @Binding var isPresented: Bool
    let goal: LearnReaderGoal?
    let viewModel: AIStudyViewModel
    let discard: (() -> Void)?

    func body(content: Content) -> some View {
        content.alert(
            String(localized: "learn.reader.unreadTitle", defaultValue: "Phần này chưa được đọc"),
            isPresented: $isPresented,
            presenting: goal
        ) { goal in
            Button(String(localized: "ai.spoiler.unlockConfirm", defaultValue: "Bật chế độ Cả quyển sách")) {
                Task { await viewModel.unlockReaderUnit(goal) }
            }
            Button(String(localized: "common.cancel", defaultValue: "Hủy"), role: .cancel) { discard?() }
        } message: { _ in
            Text(String(
                localized: "learn.reader.unreadMessage",
                defaultValue: "Chống tiết lộ đang chặn phần bạn chọn. Cho phép AI đọc cả sách?"
            ))
        }
    }
}

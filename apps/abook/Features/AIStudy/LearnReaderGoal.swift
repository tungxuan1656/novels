import SwiftUI

struct LearnReaderGoal {
    let text: String
    let passage: PassageSelection?
}

extension EnvironmentValues {
    @Entry var startLearningFromReader: ((LibraryItem, LearnReaderGoal) -> Void)?
}

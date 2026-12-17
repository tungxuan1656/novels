import Foundation

enum ReadingTheme: String, Codable, CaseIterable, Equatable, Identifiable {
    case sach
    case xanhDiu
    case xanhLam
    case dem
    case amoled

    var id: String {
        rawValue
    }

    var title: String {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .sach:
                return String(localized: "theme.sach", defaultValue: "Sách")
            case .xanhDiu:
                return String(localized: "theme.xanhDiu", defaultValue: "Xanh dịu")
            case .xanhLam:
                return String(localized: "theme.xanhLam", defaultValue: "Xanh lam")
            case .dem:
                return String(localized: "theme.dem", defaultValue: "Đêm")
            case .amoled:
                return String(localized: "theme.amoled", defaultValue: "AMOLED")
        }
        // swiftlint:enable switch_case_alignment
    }
}

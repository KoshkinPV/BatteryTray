import Foundation
import SwiftUI

enum DeviceCategory: String, CaseIterable, Sendable, Codable {
    case mouse
    case keyboard
    case headphones
    case trackpad
    case gamepad
    case other

    var symbolName: String {
        switch self {
        case .mouse: return "computermouse.fill"
        case .keyboard: return "keyboard.fill"
        case .headphones: return "headphones"
        case .trackpad: return "rectangle.and.hand.point.up.left.fill"
        case .gamepad: return "gamecontroller.fill"
        case .other: return "dot.radiowaves.left.and.right"
        }
    }

    var displayName: String {
        switch self {
        case .mouse: return "Мышь"
        case .keyboard: return "Клавиатура"
        case .headphones: return "Наушники"
        case .trackpad: return "Трекпад"
        case .gamepad: return "Геймпад"
        case .other: return "Устройство"
        }
    }

    var sortOrder: Int {
        switch self {
        case .mouse: return 0
        case .keyboard: return 1
        case .headphones: return 2
        case .trackpad: return 3
        case .gamepad: return 4
        case .other: return 5
        }
    }
}

struct BatterySubLevels: Equatable, Sendable {
    var left: Int?
    var right: Int?
    var `case`: Int?

    var hasAny: Bool {
        left != nil || right != nil || `case` != nil
    }
}

struct DeviceBattery: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let category: DeviceCategory
    let percentage: Int
    let transport: String?
    let subLevels: BatterySubLevels
    let isCharging: Bool
    let customSymbol: String?
    let isPercentageKnown: Bool
    let statusNote: String?

    init(
        id: String,
        name: String,
        category: DeviceCategory,
        percentage: Int,
        transport: String?,
        subLevels: BatterySubLevels = BatterySubLevels(),
        isCharging: Bool = false,
        customSymbol: String? = nil,
        isPercentageKnown: Bool = true,
        statusNote: String? = nil
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.percentage = percentage
        self.transport = transport
        self.subLevels = subLevels
        self.isCharging = isCharging
        self.customSymbol = customSymbol
        self.isPercentageKnown = isPercentageKnown
        self.statusNote = statusNote
    }

    var effectiveSymbolName: String {
        if let customSymbol { return customSymbol }
        return category.symbolName
    }

    var isLow: Bool {
        isPercentageKnown && percentage <= 20
    }

    var isCritical: Bool {
        isPercentageKnown && percentage <= 10
    }

    var accentColor: Color {
        guard isPercentageKnown else { return .secondary }
        if isCharging { return .cyan }
        if percentage <= 15 { return .red }
        if percentage <= 30 { return .orange }
        return .green
    }
}

enum TrayDisplayStyle: String, CaseIterable, Identifiable, Sendable {
    case iconsAndPercent = "icons_percent"
    case iconsAndBars = "icons_bars"
    case compact = "compact"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .iconsAndPercent: return "Иконки и %"
        case .iconsAndBars: return "Иконки и полоски"
        case .compact: return "Компактный"
        }
    }
}

enum RefreshInterval: Int, CaseIterable, Identifiable, Sendable {
    case thirtySeconds = 30
    case oneMinute = 60
    case twoMinutes = 120
    case fiveMinutes = 300

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .thirtySeconds: return "30 сек"
        case .oneMinute: return "1 мин"
        case .twoMinutes: return "2 мин"
        case .fiveMinutes: return "5 мин"
        }
    }
}

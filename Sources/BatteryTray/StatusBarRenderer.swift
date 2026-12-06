import AppKit

@MainActor
enum StatusBarRenderer {
    static func renderImage(
        devices: [DeviceBattery],
        style: TrayDisplayStyle,
        appearance: NSAppearance?
    ) -> NSImage {
        let effectiveAppearance = appearance ?? NSApp.effectiveAppearance
        var resultImage: NSImage!

        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let primaryColor: NSColor = isDark ? .white : .black

            // Filter to prioritize mouse, keyboard, headphones, trackpad; limit tray items to 4 so it stays clean.
            // Devices without a readable percentage (e.g. NuPhy over 2.4GHz) stay in the popover only.
            let trayDevices = Array(devices.filter(\.isPercentageKnown).prefix(4))

            if trayDevices.isEmpty {
                resultImage = renderEmptyState(primaryColor: primaryColor)
                return
            }

            switch style {
            case .iconsAndPercent:
                resultImage = renderIconsAndPercent(devices: trayDevices, primaryColor: primaryColor)
            case .iconsAndBars:
                resultImage = renderIconsAndBars(devices: trayDevices, primaryColor: primaryColor)
            case .compact:
                resultImage = renderCompact(devices: trayDevices, primaryColor: primaryColor)
            }
        }

        resultImage.isTemplate = false
        return resultImage
    }

    private static func renderEmptyState(primaryColor: NSColor) -> NSImage {
        let size = NSSize(width: 24, height: 22)
        let image = NSImage(size: size, flipped: false) { rect in
            if let symbol = sfSymbol("battery.100", pointSize: 13, weight: .medium, color: primaryColor.withAlphaComponent(0.75)) {
                let symSize = symbol.size
                let origin = NSPoint(
                    x: (rect.width - symSize.width) / 2,
                    y: (rect.height - symSize.height) / 2
                )
                symbol.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1.0)
            }
            return true
        }
        return image
    }

    private static func renderIconsAndPercent(devices: [DeviceBattery], primaryColor: NSColor) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        let itemSpacing: CGFloat = 9
        let iconTextGap: CGFloat = 3
        let horizontalPadding: CGFloat = 4

        struct ItemLayout {
            let symbol: NSImage?
            let text: NSAttributedString
            let textSize: NSSize
            let totalWidth: CGFloat
        }

        var layouts: [ItemLayout] = []
        for dev in devices {
            let tint = statusColor(for: dev, fallback: primaryColor)
            let symbol = sfSymbol(dev.effectiveSymbolName, pointSize: 12, weight: .semibold, color: primaryColor.withAlphaComponent(0.9))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: tint
            ]
            let attrStr = NSAttributedString(string: "\(dev.percentage)%", attributes: attrs)
            let textSize = attrStr.size()
            let symWidth = symbol?.size.width ?? 12
            let totalWidth = symWidth + iconTextGap + textSize.width
            layouts.append(ItemLayout(symbol: symbol, text: attrStr, textSize: textSize, totalWidth: totalWidth))
        }

        let totalWidth = horizontalPadding * 2
            + layouts.reduce(0) { $0 + $1.totalWidth }
            + CGFloat(max(0, layouts.count - 1)) * itemSpacing
        let height: CGFloat = 22

        return NSImage(size: NSSize(width: ceil(totalWidth), height: height), flipped: false) { _ in
            var x = horizontalPadding
            for (index, item) in layouts.enumerated() {
                if let sym = item.symbol {
                    let symY = (height - sym.size.height) / 2
                    sym.draw(at: NSPoint(x: x, y: symY), from: .zero, operation: .sourceOver, fraction: 1.0)
                    x += sym.size.width + iconTextGap
                }

                let textY = (height - item.textSize.height) / 2 - 0.5
                item.text.draw(at: NSPoint(x: x, y: textY))
                x += item.textSize.width

                if index < layouts.count - 1 {
                    x += itemSpacing
                }
            }
            return true
        }
    }

    private static func renderIconsAndBars(devices: [DeviceBattery], primaryColor: NSColor) -> NSImage {
        let itemSpacing: CGFloat = 8
        let horizontalPadding: CGFloat = 5
        let barWidth: CGFloat = 18
        let barHeight: CGFloat = 3.5

        var symbols: [NSImage?] = []
        var itemWidths: [CGFloat] = []

        for dev in devices {
            let sym = sfSymbol(dev.effectiveSymbolName, pointSize: 11.5, weight: .semibold, color: primaryColor.withAlphaComponent(0.92))
            symbols.append(sym)
            itemWidths.append(max(barWidth, sym?.size.width ?? 14))
        }

        let totalWidth = horizontalPadding * 2
            + itemWidths.reduce(0, +)
            + CGFloat(max(0, devices.count - 1)) * itemSpacing
        let height: CGFloat = 22

        return NSImage(size: NSSize(width: ceil(totalWidth), height: height), flipped: false) { _ in
            var x = horizontalPadding
            for (index, dev) in devices.enumerated() {
                let width = itemWidths[index]
                if let sym = symbols[index] {
                    let symX = x + (width - sym.size.width) / 2
                    let symY: CGFloat = 7
                    sym.draw(at: NSPoint(x: symX, y: symY), from: .zero, operation: .sourceOver, fraction: 1.0)
                }

                let barX = x + (width - barWidth) / 2
                let barY: CGFloat = 2.5
                let bgRect = NSRect(x: barX, y: barY, width: barWidth, height: barHeight)
                let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: barHeight / 2, yRadius: barHeight / 2)
                primaryColor.withAlphaComponent(0.22).setFill()
                bgPath.fill()

                let fillRatio = max(0.08, min(1.0, CGFloat(dev.percentage) / 100.0))
                let fillRect = NSRect(x: barX, y: barY, width: barWidth * fillRatio, height: barHeight)
                let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: barHeight / 2, yRadius: barHeight / 2)
                barColor(for: dev, fallback: primaryColor).setFill()
                fillPath.fill()

                x += width + itemSpacing
            }
            return true
        }
    }

    private static func renderCompact(devices: [DeviceBattery], primaryColor: NSColor) -> NSImage {
        let itemSpacing: CGFloat = 6
        let horizontalPadding: CGFloat = 5
        let barWidth: CGFloat = 3.5
        let barHeight: CGFloat = 12
        let gap: CGFloat = 2.5

        var symbols: [NSImage?] = []
        var itemWidths: [CGFloat] = []

        for dev in devices {
            let sym = sfSymbol(dev.effectiveSymbolName, pointSize: 12, weight: .semibold, color: primaryColor.withAlphaComponent(0.92))
            symbols.append(sym)
            itemWidths.append((sym?.size.width ?? 13) + gap + barWidth)
        }

        let totalWidth = horizontalPadding * 2
            + itemWidths.reduce(0, +)
            + CGFloat(max(0, devices.count - 1)) * itemSpacing
        let height: CGFloat = 22

        return NSImage(size: NSSize(width: ceil(totalWidth), height: height), flipped: false) { _ in
            var x = horizontalPadding
            for (index, dev) in devices.enumerated() {
                if let sym = symbols[index] {
                    let symY = (height - sym.size.height) / 2
                    sym.draw(at: NSPoint(x: x, y: symY), from: .zero, operation: .sourceOver, fraction: 1.0)
                    x += sym.size.width + gap
                }

                let barY = (height - barHeight) / 2
                let bgRect = NSRect(x: x, y: barY, width: barWidth, height: barHeight)
                let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: barWidth / 2, yRadius: barWidth / 2)
                primaryColor.withAlphaComponent(0.2).setFill()
                bgPath.fill()

                let fillRatio = max(0.1, min(1.0, CGFloat(dev.percentage) / 100.0))
                let fillH = barHeight * fillRatio
                let fillRect = NSRect(x: x, y: barY, width: barWidth, height: fillH)
                let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: barWidth / 2, yRadius: barWidth / 2)
                barColor(for: dev, fallback: primaryColor).setFill()
                fillPath.fill()

                x += barWidth + itemSpacing
            }
            return true
        }
    }

    // MARK: - Helpers

    private static func sfSymbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }

    private static func statusColor(for device: DeviceBattery, fallback: NSColor) -> NSColor {
        if device.isCharging { return NSColor.systemCyan }
        if device.percentage <= 15 { return NSColor.systemRed }
        if device.percentage <= 25 { return NSColor.systemOrange }
        return fallback.withAlphaComponent(0.92)
    }

    private static func barColor(for device: DeviceBattery, fallback: NSColor) -> NSColor {
        if device.isCharging { return NSColor.systemCyan }
        if device.percentage <= 15 { return NSColor.systemRed }
        if device.percentage <= 30 { return NSColor.systemOrange }
        return NSColor.systemGreen
    }
}

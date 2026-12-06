import SwiftUI

struct PopoverView: View {
    @ObservedObject var monitor: BatteryMonitor
    @State private var showSettings = false
    @State private var copiedDiagnostics = false

    private let popoverWidth: CGFloat = 336
    private let maxDeviceListHeight: CGFloat = 340

    var body: some View {
        VStack(spacing: 0) {
            headerView

            Divider()
                .opacity(0.4)

            if showSettings {
                settingsView
            } else if monitor.devices.isEmpty {
                emptyStateView
            } else {
                AutoSizingScrollView(
                    maxHeight: maxDeviceListHeight,
                    estimatedHeight: min(CGFloat(monitor.devices.count) * 92 + 28, maxDeviceListHeight)
                ) {
                    VStack(spacing: 10) {
                        ForEach(monitor.devices) { device in
                            DeviceCardView(device: device)
                        }
                    }
                    .padding(14)
                }
            }

            Divider()
                .opacity(0.4)

            footerView
        }
        .frame(width: popoverWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background(.ultraThinMaterial)
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(spacing: 8) {
            if showSettings {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)

                Text("Настройки")
                    .font(.system(size: 13.5, weight: .semibold))

                Spacer()

                Button("Готово") {
                    showSettings = false
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            } else {
                Image(systemName: "battery.100.bolt")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.green)

                Text("Заряд устройств")
                    .font(.system(size: 13.5, weight: .semibold))

                if monitor.isDemoMode {
                    Text("DEMO")
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.18), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }

                Spacer()

                if let updated = monitor.lastUpdated {
                    Text(updated, style: .time)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                Button {
                    Task { await monitor.refresh(reason: .manual) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .rotationEffect(.degrees(monitor.isManualRefreshing ? 360 : 0))
                        .animation(
                            monitor.isManualRefreshing ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default,
                            value: monitor.isManualRefreshing
                        )
                }
                .buttonStyle(.borderless)
                .help("Обновить сейчас")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Image(systemName: "wave.3.left.circle")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.secondary)

            Text("Нет подключённых устройств")
                .font(.system(size: 13, weight: .medium))

            Text("Подключите мышь, клавиатуру или наушники по Bluetooth, чтобы видеть их заряд здесь и в трее.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)

            HStack(spacing: 8) {
                Button("Обновить") {
                    Task { await monitor.refresh(reason: .manual) }
                }
                .controlSize(.small)

                Button(copiedDiagnostics ? "Скопировано!" : "Диагностика") {
                    copyDiagnostics()
                }
                .controlSize(.small)

                Button("Демо-режим") {
                    monitor.isDemoMode = true
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
    }

    // MARK: - Settings

    private var settingsView: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsSection(title: "Вид в трее") {
                VStack(spacing: 0) {
                    ForEach(Array(TrayDisplayStyle.allCases.enumerated()), id: \.element.id) { index, style in
                        if index > 0 {
                            Divider()
                                .opacity(0.35)
                                .padding(.leading, 50)
                        }
                        TrayStyleRow(
                            style: style,
                            isSelected: monitor.displayStyle == style
                        ) {
                            monitor.displayStyle = style
                        }
                    }
                }
            }

            SettingsSection(title: "Обновление") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("Интервал опроса")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                    }

                    Picker("", selection: $monitor.refreshInterval) {
                        ForEach(RefreshInterval.allCases) { interval in
                            Text(interval.title).tag(interval)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .labelsHidden()
                }
                .padding(11)
            }

            SettingsSection(title: "Дополнительно") {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 18)

                        VStack(alignment: .leading, spacing: 1) {
                            Text("Демо-режим")
                                .font(.system(size: 12, weight: .medium))
                            Text("Показать тестовые устройства")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Toggle("", isOn: $monitor.isDemoMode)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)

                    Divider()
                        .opacity(0.35)
                        .padding(.leading, 39)

                    Button {
                        copyDiagnostics()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: copiedDiagnostics ? "checkmark.circle.fill" : "doc.on.doc")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(copiedDiagnostics ? .green : .secondary)
                                .frame(width: 18)

                            Text(copiedDiagnostics ? "Диагностика скопирована" : "Скопировать диагностику USB/HID")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(copiedDiagnostics ? .green : .primary)

                            Spacer()

                            Text(copiedDiagnostics ? "Готово" : "В буфер")
                                .font(.system(size: 10.5))
                                .foregroundStyle(copiedDiagnostics ? .green : .secondary)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
    }

    // MARK: - Footer

    private var footerView: some View {
        HStack {
            Button {
                showSettings.toggle()
            } label: {
                if showSettings {
                    Label("К устройствам", systemImage: "chevron.left")
                        .font(.system(size: 11.5, weight: .medium))
                } else {
                    Label("Настройки", systemImage: "gearshape")
                        .font(.system(size: 11.5, weight: .medium))
                }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(showSettings ? Color.accentColor : .secondary)

            Spacer()

            Button("Выход") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func copyDiagnostics() {
        let report = BatteryMonitor.generateDiagnosticsReport()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        copiedDiagnostics = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            copiedDiagnostics = false
        }
    }
}

// MARK: - Layout & Settings Components

private struct ContentHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// ScrollView that sizes itself to its content height up to `maxHeight`,
/// allowing NSPopover to wrap content without clipping or leaving empty space.
private struct AutoSizingScrollView<Content: View>: View {
    let maxHeight: CGFloat
    let estimatedHeight: CGFloat
    @ViewBuilder let content: () -> Content

    @State private var contentHeight: CGFloat = 0

    private var resolvedHeight: CGFloat {
        let measured = contentHeight > 0 ? contentHeight : estimatedHeight
        return max(1, min(measured, maxHeight))
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: contentHeight > maxHeight) {
            content()
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: ContentHeightPreferenceKey.self, value: geo.size.height)
                    }
                )
        }
        .onPreferenceChange(ContentHeightPreferenceKey.self) { newHeight in
            if newHeight > 0 && abs(contentHeight - newHeight) > 0.5 {
                contentHeight = newHeight
            }
        }
        .frame(height: resolvedHeight)
    }
}

/// Grouped section container matching the popover's card aesthetic.
private struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            content()
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                        )
                )
        }
    }
}

/// Selectable row displaying a live miniature preview of a tray display style.
private struct TrayStyleRow: View {
    let style: TrayDisplayStyle
    let isSelected: Bool
    let action: () -> Void

    private var subtitle: String {
        switch style {
        case .iconsAndPercent: return "Значок устройства и точный заряд"
        case .iconsAndBars: return "Значок с полоской уровня под ним"
        case .compact: return "Мини-значок и вертикальная шкала"
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                TrayStylePreviewBadge(style: style)

                VStack(alignment: .leading, spacing: 1) {
                    Text(style.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.4))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct TrayStylePreviewBadge: View {
    let style: TrayDisplayStyle

    var body: some View {
        Group {
            switch style {
            case .iconsAndPercent:
                HStack(spacing: 2) {
                    Image(systemName: "computermouse.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("85%")
                        .font(.system(size: 9.5, weight: .semibold))
                        .monospacedDigit()
                }
            case .iconsAndBars:
                VStack(spacing: 2) {
                    Image(systemName: "computermouse.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.2))
                            .frame(width: 16, height: 2.5)
                        Capsule()
                            .fill(Color.green)
                            .frame(width: 12, height: 2.5)
                    }
                }
            case .compact:
                HStack(spacing: 2.5) {
                    Image(systemName: "computermouse.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    ZStack(alignment: .bottom) {
                        Capsule()
                            .fill(Color.primary.opacity(0.2))
                            .frame(width: 3, height: 10)
                        Capsule()
                            .fill(Color.green)
                            .frame(width: 3, height: 7)
                    }
                }
            }
        }
        .foregroundStyle(.primary.opacity(0.88))
        .frame(width: 42, height: 24)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - Device Card

private struct DeviceCardView: View {
    let device: DeviceBattery

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(device.accentColor.opacity(0.16))
                        .frame(width: 34, height: 34)

                    Image(systemName: device.effectiveSymbolName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(device.accentColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Text(device.category.displayName)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        if let transport = device.transport, !transport.isEmpty {
                            Text("•")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                            Text(transport)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                HStack(spacing: 3) {
                    if device.isCharging {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.cyan)
                    } else if device.isLow {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(device.accentColor)
                    }

                    Text(device.isPercentageKnown ? "\(device.percentage)%" : "—")
                        .font(.system(size: 15, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(device.isLow ? device.accentColor : .primary)
                }
            }

            if device.isPercentageKnown {
                // Smooth battery progress bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.1))

                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [device.accentColor.opacity(0.85), device.accentColor],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(6, geo.size.width * CGFloat(device.percentage) / 100.0))
                    }
                }
                .frame(height: 6)
            } else if let note = device.statusNote {
                Text(note)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Sub-levels for AirPods / TWS headphones
            if device.subLevels.hasAny {
                HStack(spacing: 6) {
                    if let left = device.subLevels.left {
                        SubLevelPill(label: "L", value: left)
                    }
                    if let right = device.subLevels.right {
                        SubLevelPill(label: "R", value: right)
                    }
                    if let caseLevel = device.subLevels.case {
                        SubLevelPill(label: "Кейс", value: caseLevel)
                    }
                    Spacer()
                }
                .padding(.top, 2)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                )
        )
    }
}

private struct SubLevelPill: View {
    let label: String
    let value: Int

    private var pillColor: Color {
        if value <= 15 { return .red }
        if value <= 30 { return .orange }
        return .secondary
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("\(value)%")
                .font(.system(size: 10.5, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(value <= 30 ? pillColor : .primary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

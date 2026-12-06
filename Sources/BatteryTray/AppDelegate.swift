import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private struct StatusBarRenderKey: Equatable {
        let devices: [DeviceBattery]
        let style: TrayDisplayStyle
        let isDark: Bool
    }

    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var monitor: BatteryMonitor!
    private var appearanceObserver: NSKeyValueObservation?
    private var themeObserver: NSObjectProtocol?
    private var lastRenderKey: StatusBarRenderKey?

    func applicationDidFinishLaunching(_ notification: Notification) {
        monitor = BatteryMonitor()
        monitor.onChange = { [weak self] in
            self?.updateStatusItem()
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.imagePosition = .imageOnly
        }

        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        let hostingController = NSHostingController(rootView: PopoverView(monitor: monitor))
        hostingController.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hostingController

        appearanceObserver = statusItem.button?.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.updateStatusItem()
            }
        }

        themeObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateStatusItem()
            }
        }

        updateStatusItem()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let themeObserver {
            DistributedNotificationCenter.default().removeObserver(themeObserver)
        }
        appearanceObserver?.invalidate()
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let isDark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let key = StatusBarRenderKey(devices: monitor.devices, style: monitor.displayStyle, isDark: isDark)
        guard key != lastRenderKey else { return }
        lastRenderKey = key

        let image = StatusBarRenderer.renderImage(
            devices: monitor.devices,
            style: monitor.displayStyle,
            appearance: button.effectiveAppearance
        )
        button.image = image
        button.toolTip = buildTooltip()
    }

    private func buildTooltip() -> String {
        guard !monitor.devices.isEmpty else {
            return "BatteryTray — нет подключённых устройств"
        }
        return monitor.devices
            .map { $0.isPercentageKnown ? "\($0.name): \($0.percentage)%" : "\($0.name): заряд недоступен" }
            .joined(separator: "\n")
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            monitor.isPopoverVisible = true
            Task { await monitor.refresh(reason: .manual) }
            popover.contentViewController?.view.layoutSubtreeIfNeeded()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        monitor.isPopoverVisible = false
    }
}

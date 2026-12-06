# AGENTS.md

Инструкции и контекст проекта **BatteryTray** для AI-агентов.

## О проекте

**BatteryTray** — нативное macOS-приложение для строки меню (menu bar), отображающее уровень заряда мыши, клавиатуры, наушников и других подключённых устройств. Написано на Swift 6 (AppKit + SwiftUI) без сторонних зависимостей, минимальная поддерживаемая версия — macOS 13.0 (`arm64`).

## Структура

- `Sources/BatteryTray/main.swift` — точка входа, запуск `NSApplication` в режиме `.accessory`.
- `Sources/BatteryTray/AppDelegate.swift` — управление `NSStatusItem`, `NSPopover`, реакция на смену светлой/тёмной темы (`AppleInterfaceThemeChangedNotification` и KVO `effectiveAppearance`).
- `Sources/BatteryTray/Models.swift` — `Sendable`-модели (`DeviceBattery`, `DeviceCategory`, `BatterySubLevels`, `TrayDisplayStyle`, `RefreshInterval`).
- `Sources/BatteryTray/BatteryMonitor.swift` — асинхронный сбор данных о заряде и диагностика устройств.
- `Sources/BatteryTray/BluetoothBatteryReader.swift` — чтение GATT Battery Service (`0x180F`/`0x2A19`) через `CoreBluetooth` у уже подключённых BLE-устройств (дополняет `system_profiler`).
- `Sources/BatteryTray/StatusBarRenderer.swift` — рендеринг векторного `NSImage` для строки меню (3 стиля: `iconsAndPercent`, `iconsAndBars`, `compact`).
- `Sources/BatteryTray/PopoverView.swift` — SwiftUI-интерфейс выпадающего окна (карточки устройств, пилюли `L`/`R`/`Кейс`, настройки, демо-режим, кнопка копирования диагностики).
- `build_app.sh` — сборка release-бинарника через `swiftc` и упаковка в `BatteryTray.app` (`LSUIElement = true`, ad-hoc `codesign`).
- `Package.swift` — манифест Swift Package (для совместимости с IDE/редакторами).

## Сборка и проверка

Для сборки `.app` бандла используйте скрипт в корне проекта:

```bash
./build_app.sh
```

Скрипт компилирует исходники напрямую через `swiftc -O -swift-version 6 -target arm64-apple-macosx13.0` с фреймворками `AppKit`, `SwiftUI`, `IOKit` и `CoreBluetooth`, создаёт `BatteryTray.app/Contents/Info.plist` и подписывает бандл (`codesign --force --deep --sign -`). После любых правок кода обязательно запускайте `./build_app.sh` и проверяйте, что сборка завершается с кодом `0`.

В `Info.plist` должны оставаться `NSBluetoothAlwaysUsageDescription` / `NSBluetoothPeripheralUsageDescription` — без них `CBCentralManager` не получит доступ к Bluetooth.

## Ключевые технические детали

1. **Swift 6 Concurrency**:
   - UI-классы (`AppDelegate`, `BatteryMonitor`, `StatusBarRenderer`) изолированы на `@MainActor`.
   - Тяжёлый опрос IOKit / HID / `system_profiler` выполняется в `nonisolated` методах внутри `Task.detached`.
   - Все модели в `Models.swift` соответствуют `Sendable`.
2. **Источники данных о батарее** (`BatteryMonitor.swift`):
   - `IOKit` реестр: `AppleDeviceManagementHIDEventService`, `IOHIDDevice`, `IOBluetoothHIDDriver` (ключи `BatteryPercent`, `BatteryLevel`, `BatteryPercentage`, `DeviceBatteryPercent`, `CurrentCapacity`/`MaxCapacity`).
   - `IOPowerSources` (`IOPSCopyPowerSourcesList`), с фильтрацией встроенной батареи Mac (`kIOPSInternalBatteryType`).
   - `system_profiler SPBluetoothDataType -json` для Bluetooth-наушников (включая `L` / `R` / `Кейс`).
   - `BluetoothBatteryReader` — прямой GATT-опрос `180F`/`2A19` у BLE-устройств, уже подключённых к системе (для клавиатур, которые macOS не показывает через `system_profiler`).
   - Прямой HID-опрос CompX (`VID 0x3554`, например LAMZU Pro 1K):
     - CX52850: 17-байтный Output Report (`0x08`, `0x04`, ..., `0x49`) + Input Report.
     - Aurora 4K/8K: 64-байтный Feature Report (`0x83`).
   - **Ограничение NuPhy** (Air75 V2 и др. на QMK): заряд измеряется RF-модулем и показывается только LED; в USB HID (провод) и через 2.4G-донгл он **не передаётся**. Доступен только по Bluetooth через BLE Battery Service. Поэтому `fetchNuPhyFallbackDevices()` (VID `0x19F5`) добавляет устройство с `isPercentageKnown = false` и подсказкой переключиться на BT; в трее такие устройства не рисуются.
3. **Диагностика**:
   - Метод `BatteryMonitor.generateDiagnosticsReport()` собирает список `IOHIDDevice`, `IOPowerSources`, результаты GATT-опроса Bluetooth и трассировку опроса `CompX 0x3554` для отладки новых устройств.

## Правила при доработке

- Не добавляйте внешние зависимости без явного запроса пользователя.
- Поддерживайте работу без окна в Dock (`LSUIElement = true` в `Info.plist`).
- При добавлении поддержки новых USB/HID-донгов добавляйте для них изолированный `query...` метод и блок трассировки в `generateDiagnosticsReport()`.
- Не ломайте адаптацию иконок под светлую и тёмную тему в `StatusBarRenderer.swift`.

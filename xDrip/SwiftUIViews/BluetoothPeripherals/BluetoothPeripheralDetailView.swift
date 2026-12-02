//
//  BluetoothPeripheralDetailView.swift
//  xdrip
//
//  Created by Paul Plant on 19/6/26.
//  Copyright © 2026 Johan Degraeve. All rights reserved.
//

import CoreBluetooth
import SwiftUI

/// Native detail screen for an existing or newly configured Bluetooth peripheral.
struct BluetoothPeripheralDetailView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var state: BluetoothPeripheralDetailState

    var body: some View {
        List {
            // The connection banner identifies this section for every peripheral type.
            Section {
                BluetoothPeripheralStatusBannerView(state: state)
                    .listRowInsets(ConstantsUI.bluetoothPeripheralStatusBannerRowInsets)
                    .listRowBackground(state.bluetoothAccessIsBlocked ? ConstantsUI.warningSectionBackgroundColor : state.connectionStatus.rowBackgroundColor)

                if !state.bluetoothAccessIsBlocked {
                    Button(action: state.connectButtonTapped) {
                        Text(state.connectButtonTitle)
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(connectButtonTint)
                    .disabled(!state.connectButtonIsEnabled)
                    .listRowInsets(ConstantsUI.bluetoothPeripheralStatusButtonRowInsets)
                    .listRowBackground(state.connectionStatus.rowBackgroundColor)
                }
            } footer: {
                if let statusFooterText = state.statusFooterText {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if let statusFooterSystemImage = state.statusFooterSystemImage {
                            Image(systemName: statusFooterSystemImage)
                                .foregroundStyle(state.statusFooterSymbolColor)
                        }

                        if state.directWatchIsEnabled {
                            TimelineView(.periodic(from: .now, by: 10)) { timeline in
                                let watchStatus = state.directWatchStatus(at: timeline.date)
                                Image(systemName: ConstantsDirectWatch.watchSymbol(for: watchStatus))
                                    .foregroundStyle(ConstantsDirectWatch.statusColor(for: watchStatus))
                                    .accessibilityLabel(watchStatus.title)
                            }
                        }

                        Text(statusFooterText)
                    }
                        .foregroundStyle(state.statusFooterIsWarning ? Color(.systemRed) : ConstantsUI.listSectionFooterTextColor)
                        .padding(.bottom, ConstantsUI.listSectionFooterBottomPadding)
                }
            }

            ForEach(state.sections) { section in
                Section {
                    ForEach(section.rows) { row in
                        BluetoothPeripheralDetailRowView(row: row)
                    }
                    if section.id == "dexcom-g6-bluetooth-slot" || section.id == "dexcom-g7-bluetooth-slot",
                       let context = state.directWatchSetupContext {
                        NavigationLink {
                            DirectWatchSetupView(context: context)
                        } label: {
                            HStack {
                                Text(TextsDirectWatch.title)
                                Spacer()
                                if state.directWatchIsEnabled {
                                    TimelineView(.periodic(from: .now, by: 10)) { timeline in
                                        let watchStatus = state.directWatchStatus(at: timeline.date)
                                        HStack(spacing: 7) {
                                            Image(systemName: ConstantsDirectWatch.watchSymbol(for: watchStatus))
                                                .font(.system(size: 16))
                                                .foregroundStyle(ConstantsDirectWatch.statusColor(for: watchStatus))
                                            Text(Texts_Common.enabled)
                                                .foregroundStyle(ConstantsAppColors.rowDetailText)
                                        }
                                        .accessibilityLabel("\(Texts_Common.enabled), \(watchStatus.title)")
                                    }
                                } else {
                                    Text(Texts_Common.disabled)
                                        .foregroundStyle(ConstantsAppColors.rowDetailText)
                                }
                            }
                        }
                    }
                } header: {
                    BluetoothPeripheralDetailSectionHeaderView(section: section)
                } footer: {
                    if !section.footerLines.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(section.footerLines) { footerLine in
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Image(systemName: footerLine.systemImage)
                                        .foregroundStyle(footerLine.symbolColor)
                                    Text(footerLine.text)
                                }
                                .foregroundStyle(footerLine.isActive ? ConstantsUI.listSectionFooterTextColor : Color(.colorTertiary))
                            }
                        }
                        .padding(.bottom, ConstantsUI.listSectionFooterBottomPadding)
                    } else if let footer = section.footer {
                        Text(footer)
                            .foregroundStyle(ConstantsUI.listSectionFooterTextColor)
                            .padding(.bottom, ConstantsUI.listSectionFooterBottomPadding)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(ConstantsUI.listBackGroundColor)
        .navigationTitle(state.screenTitle)
        .navigationBarTitleDisplayMode(.large)
        .colorScheme(.dark)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                OnlineHelpButton(topic: state.onlineHelpTopic)

                if state.canDeletePeripheral {
                    Button(action: state.deleteButtonTapped) {
                        Image(systemName: "trash")
                    }
                    .tint(ConstantsAppColors.toolbarDestructiveAction)
                }
            }
        }
        .alert(item: $state.pendingAlert, content: makeAlert)
        .onAppear {
            state.start()
            state.setSignalStrengthVisible(true)
        }
        .onDisappear { state.setSignalStrengthVisible(false) }
        .onReceive(NotificationCenter.default.publisher(for: DirectWatchSettings.changed)) { _ in
            state.refresh()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                state.refresh()
            }
            state.updateSignalStrengthPolling(active: phase == .active)
        }
        .frame(maxWidth: UIDevice.current.userInterfaceIdiom == .pad ? 780 : .infinity)
        .frame(maxWidth: .infinity)
    }

    private var connectButtonTint: Color {
        state.connectButtonTintColor.color
    }

    private func makeAlert(_ alert: BluetoothPeripheralDetailAlert) -> Alert {
        if let primaryAction = alert.primaryAction {
            let primaryTitle = alert.primaryButtonTitle ?? Texts_Common.Ok

            if let secondaryTitle = alert.secondaryButtonTitle {
                return Alert(
                    title: Text(alert.title),
                    message: Text(alert.message),
                    primaryButton: .default(Text(primaryTitle)) {
                        primaryAction()
                        state.pendingAlert = nil
                    },
                    secondaryButton: .cancel(Text(secondaryTitle)) {
                        alert.secondaryAction?()
                        state.pendingAlert = nil
                    }
                )
            }

            return Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text(primaryTitle)) {
                    primaryAction()
                    state.pendingAlert = nil
                }
            )
        }

        return Alert(
            title: Text(alert.title),
            message: Text(alert.message),
            dismissButton: .default(Text(Texts_Common.Ok)) {
                alert.secondaryAction?()
                state.pendingAlert = nil
            }
        )
    }
}

// Shared by the parent banner and signal screen so connection symbols and colours stay consistent.
extension BluetoothPeripheralDisplayStatus {
    var tintColor: Color {
        switch self {
        case .notScanning:
            return Color(.colorTertiary)
        case .discovering, .connecting, .reconnecting:
            return Color(.systemYellow)
        case .waitingForNextReading, .connected:
            return .green
        }
    }

    var rowBackgroundColor: Color {
        switch self {
        case .notScanning:
            return Color(.secondarySystemGroupedBackground)
        case .discovering, .connecting, .reconnecting:
            return ConstantsUI.connectingRowBackgroundColor
        case .waitingForNextReading, .connected:
            return ConstantsUI.activeRowBackgroundColor
        }
    }

    var antennaSystemImage: String {
        switch self {
        case .notScanning:
            return "antenna.radiowaves.left.and.right.slash"
        case .discovering, .connecting, .reconnecting, .waitingForNextReading, .connected:
            return "antenna.radiowaves.left.and.right"
        }
    }
}

private extension BluetoothPeripheralConnectButtonTintColor {
    var color: Color {
        switch self {
        case .disabledGray:
            return Color(.systemGray)
        case .neutral:
            return Color(.systemGray2)
        case .green:
            return .green
        case .blue:
            return .blue
        case .red:
            return .red
        }
    }
}

/// Current scan or connection state shown above the detail sections.
private struct BluetoothPeripheralStatusBannerView: View {
    @ObservedObject var state: BluetoothPeripheralDetailState

    var body: some View {
        if state.bluetoothAccessIsBlocked {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(.systemRed))
                    .accessibilityHidden(true)
                Text(Texts_BluetoothPeripheralView.bluetoothAccessNotEnabled)
                    .font(.headline)
            }
            .foregroundStyle(Color(.colorPrimary))
            .padding(.vertical, 3)
        } else {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: state.connectionStatus.antennaSystemImage)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(state.connectionStatus.tintColor)
                    .frame(width: 24)

                Text(state.connectionStatus.fullStatusText)
                    .foregroundStyle(Color(.colorPrimary))

                Spacer()

                if let connectionWaitStartedAt = state.connectionWaitStartedAt {
                    HStack(spacing: 4) {
                        Image(systemName: "clock")
                            .accessibilityHidden(true)

                        Text(connectionWaitStartedAt, style: .timer)
                            .monospacedDigit()
                    }
                        .foregroundStyle(Color(.colorSecondary))
                }
            }
            .padding(.vertical, 3)
        }
    }
}

/// Section title and optional transmitter status indicator.
private struct BluetoothPeripheralDetailSectionHeaderView: View {
    let section: BluetoothPeripheralDetailSection

    var body: some View {
        if section.title != nil || section.headerDetail != nil || section.headerSymbol != nil {
            HStack {
                if let title = section.title {
                    Text(title)
                        .foregroundStyle(ConstantsUI.tableViewHeaderTextColor)
                }

                Spacer()

                HStack(spacing: 4) {
                    if let headerDetail = section.headerDetail {
                        Text(headerDetail)
                            .foregroundStyle(ConstantsUI.tableViewHeaderTextColor)
                    }

                    if let headerSymbol = section.headerSymbol {
                        Image(systemName: headerSymbol.systemName)
                            .foregroundStyle(headerSymbol.color)
                            .imageScale(.medium)
                    }
                }
            }
        }
    }
}

/// Native text-entry destination requested by a peripheral detail row.
struct BluetoothPeripheralTextEntryView: View {
    let textEntry: BluetoothPeripheralTextEntry
    let close: () -> Void

    @State private var text: String
    @State private var validationMessage: String?
    @State private var hasSubmitted = false
    @State private var showsNearbyDexcomG7Sensors = false
    @State private var pickedNearbyDeviceName: String?

    init(textEntry: BluetoothPeripheralTextEntry, close: @escaping () -> Void) {
        self.textEntry = textEntry
        self.close = close
        _text = State(initialValue: textEntry.text ?? "")
    }

    var body: some View {
        Form {
            if let message = textEntry.message {
                Section {
                    Text(message)
                        .foregroundStyle(Color(.colorSecondary))
                }
            }

            Section {
                TextField(textEntry.placeholder ?? "", text: $text)
                    .keyboardType(textEntry.keyboardType)
                    .textInputAutocapitalization(textEntry.textInputAutocapitalization)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(submit)
            }

            if let validationMessage {
                Section {
                    Text(validationMessage)
                        .foregroundStyle(Color.red)
                }
            }

            if textEntry.offersNearbyDexcomG7Scan {
                Section {
                    Button {
                        showsNearbyDexcomG7Sensors = true
                    } label: {
                        Label(Texts_BluetoothPeripheralView.nearbySensorsScanButton, systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .disabled(hasSubmitted)
                } footer: {
                    Text(Texts_BluetoothPeripheralView.nearbySensorsScanFooter)
                        .foregroundStyle(ConstantsUI.listSectionFooterTextColor)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(ConstantsUI.listBackGroundColor)
        .sheet(isPresented: $showsNearbyDexcomG7Sensors, onDismiss: submitPickedNearbyDevice) {
            DexcomG7NearbySensorsView { deviceName in
                pickedNearbyDeviceName = deviceName
                showsNearbyDexcomG7Sensors = false
            }
        }
        .navigationTitle(textEntry.title ?? "")
        .navigationBarTitleDisplayMode(.large)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(textEntry.cancelTitle, action: close)
                    .foregroundStyle(ConstantsAppColors.toolbarNeutralAction)
            }

            ToolbarItem(placement: .confirmationAction) {
                Button(textEntry.actionTitle, action: submit)
                    .tint(ConstantsAppColors.toolbarAction)
                    .disabled(!actionIsEnabled || hasSubmitted)
            }
        }
        .colorScheme(.dark)
    }

    private var actionIsEnabled: Bool {
        textEntry.actionIsEnabled?(text) ?? true
    }

    private func submit() {
        guard actionIsEnabled, !hasSubmitted else { return }

        if let validationMessage = textEntry.inputValidator?(text) {
            self.validationMessage = validationMessage
            return
        }

        // Ignore another tap while the next screen is opening.
        hasSubmitted = true
        textEntry.actionHandler(text)
        if textEntry.dismissAfterSubmit {
            close()
        }
    }

    /// Submits the device picked from the nearby-sensor sheet once the sheet has finished dismissing.
    /// The full advertised name is stored as the transmitter id. BluetoothTransmitter matches expectedName with a
    /// case-insensitive "contains", so the full name pins exactly this sensor when several are in range.
    /// The manual-entry validator (DX prefix, max six characters) is intentionally skipped, as the name came from the sensor itself.
    private func submitPickedNearbyDevice() {
        guard let deviceName = pickedNearbyDeviceName, !hasSubmitted else { return }
        pickedNearbyDeviceName = nil
        text = deviceName
        validationMessage = nil
        hasSubmitted = true
        textEntry.actionHandler(deviceName)
        if textEntry.dismissAfterSubmit {
            close()
        }
    }
}

// MARK: - Dexcom G7 nearby-sensor picker

/// A Dexcom G7 / ONE+ / Stelo found while scanning for nearby sensors.
struct DiscoveredDexcomG7Device: Identifiable, Equatable {
    let id: UUID
    let name: String
    var rssi: Int
    var lastSeen: Date
}

/// Lightweight BLE scanner used only by the "Nearby Sensors" picker when adding a Dexcom G7 / ONE+ / Stelo.
/// It owns its own CBCentralManager, never connects, and only collects advertising DX-named devices.
/// The central manager uses the main queue, so delegate callbacks and published changes happen on the main thread.
final class DexcomG7NearbyDeviceScanner: NSObject, ObservableObject, CBCentralManagerDelegate {

    /// Dexcom G7 / ONE+ / Stelo advertise this service (the same advertisement uuid as CGMG7Transmitter)
    private static let advertisementServiceCBUUID = CBUUID(string: "FEBC")

    /// Devices sorted by signal strength, strongest first.
    @Published private(set) var devices: [DiscoveredDexcomG7Device] = []
    @Published private(set) var bluetoothState: CBManagerState = .unknown

    private var centralManager: CBCentralManager?
    private var devicesByIdentifier: [UUID: DiscoveredDexcomG7Device] = [:]

    /// Starts scanning. The central manager is created on the first call and scanning begins once Bluetooth is powered on.
    func startScanning() {
        if centralManager == nil {
            // nil queue: delegate callbacks arrive on the main queue
            centralManager = CBCentralManager(delegate: self, queue: nil)
        } else {
            startScanIfPoweredOn()
        }
    }

    /// Stops scanning and releases the central manager.
    func stopScanning() {
        if centralManager?.state == .poweredOn {
            centralManager?.stopScan()
        }
        centralManager?.delegate = nil
        centralManager = nil
    }

    private func startScanIfPoweredOn() {
        guard let centralManager, centralManager.state == .poweredOn, !centralManager.isScanning else { return }
        // Allow duplicates so RSSI keeps updating while the list is visible.
        centralManager.scanForPeripherals(
            withServices: [Self.advertisementServiceCBUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothState = central.state
        if central.state == .poweredOn {
            startScanIfPoweredOn()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        // Prefer the advertised local name, which is available before any connection.
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard let name = advertisedName ?? peripheral.name, name.uppercased().hasPrefix("DX") else { return }

        // CoreBluetooth reports 127 when RSSI is unavailable. Keep the previous value in that case.
        let rssiValue = RSSI.intValue
        let previousRssi = devicesByIdentifier[peripheral.identifier]?.rssi
        let rssi = (rssiValue == 127) ? (previousRssi ?? -127) : rssiValue

        devicesByIdentifier[peripheral.identifier] = DiscoveredDexcomG7Device(id: peripheral.identifier, name: name, rssi: rssi, lastSeen: Date())
        devices = devicesByIdentifier.values.sorted { $0.rssi > $1.rssi }
    }
}

/// Sheet showing a live list of nearby Dexcom G7 / ONE+ / Stelo sensors. Tapping one returns its advertised name.
struct DexcomG7NearbySensorsView: View {
    let onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var scanner = DexcomG7NearbyDeviceScanner()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if scanner.devices.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(statusText)
                                .foregroundStyle(ConstantsAppColors.rowDetailText)
                        }
                        .padding(.vertical, 4)
                    } else {
                        ForEach(scanner.devices) { device in
                            Button {
                                onSelect(device.name)
                            } label: {
                                deviceRow(device)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    if !scanner.devices.isEmpty {
                        HStack(spacing: 8) {
                            Text(Texts_BluetoothPeripheralView.nearbySensorsTapToChoose)
                            Spacer(minLength: 8)
                            // Scanning continues while the list is visible.
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                } footer: {
                    Text(Texts_BluetoothPeripheralView.nearbySensorsFooter)
                        .foregroundStyle(ConstantsUI.listSectionFooterTextColor)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(ConstantsUI.listBackGroundColor)
            .navigationTitle(Texts_BluetoothPeripheralView.nearbySensorsTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(Texts_Common.Cancel) { dismiss() }
                        .foregroundStyle(ConstantsAppColors.toolbarNeutralAction)
                }
            }
        }
        .colorScheme(.dark)
        .onAppear { scanner.startScanning() }
        .onDisappear { scanner.stopScanning() }
    }

    private var statusText: String {
        switch scanner.bluetoothState {
        case .poweredOff:
            return Texts_BluetoothPeripheralView.nearbySensorsBluetoothOff
        case .unauthorized:
            return Texts_BluetoothPeripheralView.bluetoothAccessNotEnabled
        default:
            return Texts_BluetoothPeripheralView.nearbySensorsSearching
        }
    }

    private func deviceRow(_ device: DiscoveredDexcomG7Device) -> some View {
        let band = BluetoothSignalStrength(rssi: device.rssi)?.band
        return HStack(spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .foregroundStyle(band?.color ?? ConstantsAppColors.secondaryText)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(device.name)
                .foregroundStyle(ConstantsAppColors.rowTitleText)
            Spacer(minLength: 8)
            Text("\(device.rssi) dBm")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(band?.color ?? ConstantsAppColors.secondaryText)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(.tertiaryLabel))
                .accessibilityHidden(true)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// Strings for the nearby-sensor picker. Kept here (same table as Texts_BluetoothPeripheralView) so the feature stays in one file.
extension Texts_BluetoothPeripheralView {
    static let nearbySensorsScanButton = NSLocalizedString("nearbySensorsScanButton", tableName: "BluetoothPeripheralView", bundle: Bundle.main, value: "Scan for Nearby Sensors", comment: "Dexcom G7 transmitter id entry. Button that opens a live list of nearby G7 / ONE+ / Stelo sensors")
    static let nearbySensorsScanFooter = NSLocalizedString("nearbySensorsScanFooter", tableName: "BluetoothPeripheralView", bundle: Bundle.main, value: "Choose your sensor from a live list of nearby Dexcom G7, ONE+ and Stelo devices instead of typing its name. Useful when several sensors are in range.", comment: "Dexcom G7 transmitter id entry. Footer under the Scan for Nearby Sensors button")
    static let nearbySensorsTitle = NSLocalizedString("nearbySensorsTitle", tableName: "BluetoothPeripheralView", bundle: Bundle.main, value: "Nearby Sensors", comment: "Title of the nearby Dexcom G7 / ONE+ / Stelo sensors picker")
    static let nearbySensorsSearching = NSLocalizedString("nearbySensorsSearching", tableName: "BluetoothPeripheralView", bundle: Bundle.main, value: "Searching for nearby sensors…", comment: "Nearby sensors picker. Shown while no sensor has been found yet")
    static let nearbySensorsBluetoothOff = NSLocalizedString("nearbySensorsBluetoothOff", tableName: "BluetoothPeripheralView", bundle: Bundle.main, value: "Bluetooth is turned off", comment: "Nearby sensors picker. Shown when Bluetooth is powered off")
    static let nearbySensorsTapToChoose = NSLocalizedString("nearbySensorsTapToChoose", tableName: "BluetoothPeripheralView", bundle: Bundle.main, value: "Tap the sensor you want to add", comment: "Nearby sensors picker. Section header above the list of found sensors")
    static let nearbySensorsFooter = NSLocalizedString("nearbySensorsFooter", tableName: "BluetoothPeripheralView", bundle: Bundle.main, value: "Sensors are sorted by signal strength. The closest sensor is usually at the top. Nothing connects until you choose a sensor and tap Scan.", comment: "Nearby sensors picker. Footer explaining the list order")
}

/// Native selection destination requested by a peripheral detail row.
struct BluetoothPeripheralSelectionListView: View {
    @State private var selectedRow: Int

    let selectionList: BluetoothPeripheralSelectionList
    let close: () -> Void
    private let initialSelectedRow: Int

    init(selectionList: BluetoothPeripheralSelectionList, close: @escaping () -> Void) {
        self.selectionList = selectionList
        self.close = close
        let initialSelectedRow = selectionList.selectedRow ?? 0
        self.initialSelectedRow = initialSelectedRow
        _selectedRow = State(initialValue: initialSelectedRow)
    }

    var body: some View {
        List {
            if let explanation = selectionList.explanation {
                Section {
                    Text(explanation)
                        .foregroundStyle(Color(.secondaryLabel))
                }
            }

            Section {
                ForEach(Array(selectionList.data.enumerated()), id: \.offset) { index, title in
                    Button {
                        select(index: index)
                    } label: {
                        HStack {
                            optionTitle(title)
                                .foregroundStyle(Color(.colorPrimary))

                            Spacer()

                            if index == selectedRow {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(ConstantsUI.plusButtonColor)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(ConstantsUI.listBackGroundColor)
        .navigationTitle(selectionList.title)
        .navigationBarTitleDisplayMode(.large)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(Texts_Common.Cancel, action: close)
                    .foregroundStyle(ConstantsAppColors.toolbarNeutralAction)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(Texts_Common.Ok, action: confirmSelection)
                    .tint(ConstantsAppColors.toolbarAction)
                    .disabled(selectedRow == initialSelectedRow)
            }
        }
        .colorScheme(.dark)
    }

    private func select(index: Int) {
        selectedRow = index
    }

    @ViewBuilder
    private func optionTitle(_ title: String) -> some View {
        if selectionList.emphasizesParenthesizedSuffix,
           let suffixRange = parenthesizedSuffixRange(in: title) {
            Text(String(title[..<suffixRange.lowerBound]))
                + Text(String(title[suffixRange])).bold()
        } else {
            Text(title)
        }
    }

    private func parenthesizedSuffixRange(in title: String) -> Range<String.Index>? {
        if title.hasSuffix(")"), let range = title.range(of: " (", options: .backwards) {
            return title.index(after: range.lowerBound)..<title.endIndex
        }
        if title.hasSuffix("）"), let range = title.range(of: "（", options: .backwards) {
            return range.lowerBound..<title.endIndex
        }
        return nil
    }

    private func confirmSelection() {
        guard selectedRow != initialSelectedRow else { return }
        selectionList.actionHandler(selectedRow)
        close()
    }
}

/// Renders the action, toggle, text, selection or information represented by one row model.
private struct BluetoothPeripheralDetailRowView: View {
    let row: BluetoothPeripheralDetailRow

    var body: some View {
        if let toggle = row.toggle {
            HStack(spacing: 12) {
                Text(row.title)
                    .foregroundStyle(row.isEnabled ? Color(.colorPrimary) : Color.gray)

                Spacer(minLength: 12)

                if let detailSymbol = row.detailSymbol {
                    Image(systemName: detailSymbol.systemName)
                        .foregroundStyle(row.isEnabled ? detailSymbol.color : .gray)
                        .imageScale(.medium)
                }

                Toggle("", isOn: Binding(get: {
                    toggle.isOn
                }, set: toggle.setValue))
                .labelsHidden()
            }
            .disabled(!row.isEnabled)
        } else if let action = row.action, row.isEnabled {
            Button(action: action) {
                BluetoothPeripheralSettingsRow(
                    title: row.title,
                    detail: row.detail,
                    detailIndicator: row.detailIndicator,
                    detailSymbol: row.detailSymbol,
                    detailLineLimit: row.detailLineLimit,
                    showsDisclosure: row.showsDisclosure,
                    isEnabled: row.isEnabled
                )
            }
            .buttonStyle(.plain)
        } else {
            BluetoothPeripheralSettingsRow(
                title: row.title,
                detail: row.detail,
                detailIndicator: row.detailIndicator,
                detailSymbol: row.detailSymbol,
                detailLineLimit: row.detailLineLimit,
                showsDisclosure: false,
                isEnabled: row.isEnabled
            )
        }
    }
}

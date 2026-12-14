import AppKit
import Carbon.HIToolbox
import SeethruCore
import SwiftUI

// MARK: - Settings Root

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General"
    case apps = "Apps"
    case hotkeys = "Hotkeys"
    case about = "About"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .apps: "pin"
        case .hotkeys: "keyboard"
        case .about: "info.circle"
        }
    }
}

@MainActor
private enum BundleIconCache {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(for bundleID: String) -> NSImage? {
        let key = bundleID as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(image, forKey: key)
        return image
    }
}

struct SettingsView: View {
    let model: AppModel
    @State var selectedTab: SettingsTab
    @Environment(\.colorScheme) private var colorScheme

    init(model: AppModel, initialTab: SettingsTab = .general) {
        self.model = model
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Rectangle().fill(MenuPalette.hairline).frame(height: 0.75)

            Group {
                switch selectedTab {
                case .general: GeneralTab(model: model)
                case .apps: RulesTab(model: model)
                case .hotkeys: HotkeysTab(model: model)
                case .about: AboutTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 560, height: 456)
        .tint(brand)
        .onAppear { model.refreshPermissions() }
        .onChange(of: selectedTab) { _, _ in model.setHotKeyRecording(false) }
        .onDisappear { model.setHotKeyRecording(false) }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
                Text("Settings")
                    .font(.system(size: 14, weight: .semibold))
            }

            Spacer(minLength: 10)

            HStack(spacing: 2) {
                ForEach(SettingsTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        withAnimation(.snappy(duration: 0.16)) { selectedTab = tab }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tab.systemImage)
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(tab.rawValue)
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSelected ? brand.opacity(colorScheme == .dark ? 0.18 : 0.14) : .clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(isSelected ? brand.opacity(0.38) : .clear, lineWidth: 0.75)
                        )
                        .foregroundStyle(isSelected ? MenuPalette.brandInk(colorScheme) : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MenuPalette.controlFill))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(MenuPalette.hairline, lineWidth: 0.75))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

// MARK: - General Tab

private struct GeneralTab: View {
    let model: AppModel
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var loginError: String?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SettingsSection(title: "Startup") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Open Seethru at login")
                                    .font(.system(size: 13, weight: .medium))
                                Text("Start quietly in the menu bar when you sign in to macOS.")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 12)
                            Toggle("", isOn: $launchAtLogin)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .onChange(of: launchAtLogin) { _, on in
                                    do {
                                        try LaunchAtLogin.setEnabled(on)
                                        loginError = nil
                                    } catch {
                                        loginError = error.localizedDescription
                                        launchAtLogin = LaunchAtLogin.isEnabled
                                    }
                                }
                        }
                        if let loginError {
                            Text(loginError)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.red)
                        }
                        if LaunchAtLogin.needsApproval {
                            Text("Approve Seethru under System Settings → General → Login Items.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.orange)
                        }
                    }
                }

                SettingsSection(
                    title: "Permissions",
                    trailing: {
                        Button {
                            bringToFront(openWindow, WindowID.onboarding)
                        } label: {
                            Text("Open setup…")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(MenuPalette.brandInk(colorScheme))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Capsule(style: .continuous).fill(brand.opacity(0.12)))
                                .overlay(Capsule(style: .continuous).strokeBorder(brand.opacity(0.30), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                    }
                ) {
                    VStack(spacing: 0) {
                        permissionRow(
                            title: "Screen Recording",
                            detail: "Renders the live see-through window layer and backdrop.",
                            granted: model.permissions.screenRecording
                        )
                        Rectangle().fill(MenuPalette.hairline).frame(height: 0.75).padding(.vertical, 10)
                        permissionRow(
                            title: "Accessibility",
                            detail: "Moves the original window aside for click-through and always-on-top.",
                            granted: model.permissions.accessibility
                        )
                    }
                }

                SettingsSection(title: "How it works") {
                    Text("Seethru composites a live see-through copy directly above each managed window while clicks, scrolling, and typing continue reaching the real window underneath. Everything runs locally on this Mac.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if model.recoveredWindows > 0 {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .foregroundStyle(MenuPalette.brandInk(colorScheme))
                        Text("Recovered \(model.recoveredWindows) window(s) left off-screen by a previous run.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MenuPalette.activeFill))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(MenuPalette.activeBorder, lineWidth: 0.75))
                }
            }
            .padding(18)
        }
    }

    private func permissionRow(title: String, detail: String, granted: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 11))
                Text(granted ? "Granted" : "Missing")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(granted ? MenuPalette.brandInk(colorScheme) : .orange)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(granted ? brand.opacity(colorScheme == .dark ? 0.16 : 0.12) : Color.orange.opacity(0.14))
            )
        }
    }
}

// MARK: - Apps / Rules Tab

private struct RulesTab: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SettingsSection(title: "Remembered apps", count: model.rules.rules.count) {
                    if model.rules.rules.isEmpty {
                        emptyCard(
                            icon: "pin",
                            title: "No remembered apps",
                            detail: "Enable “Remember” on an app in the menu bar popover. New windows of that app will open at its saved opacity."
                        )
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(model.rules.rules.enumerated()), id: \.element.id) { index, rule in
                                if index > 0 {
                                    Rectangle().fill(MenuPalette.hairline).frame(height: 0.75).padding(.vertical, 9)
                                }
                                RememberedRuleRow(model: model, rule: rule)
                            }
                        }
                    }
                }

                SettingsSection(title: "Never touched", count: model.rules.excluded.count) {
                    if model.rules.excluded.isEmpty {
                        emptyCard(
                            icon: "hand.raised",
                            title: "No excluded apps",
                            detail: "Apps you mark with “Never touch this app” from the menu appear here."
                        )
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(model.rules.excluded.enumerated()), id: \.element.id) { index, item in
                                if index > 0 {
                                    Rectangle().fill(MenuPalette.hairline).frame(height: 0.75).padding(.vertical, 8)
                                }
                                ExcludedAppRow(model: model, item: item)
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func emptyCard(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundStyle(.tertiary)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MenuPalette.controlFill))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct RememberedRuleRow: View {
    let model: AppModel
    let rule: AppRule

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                appIcon(for: rule.bundleID)

                VStack(alignment: .leading, spacing: 1) {
                    Text(rule.appName)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Text(rule.bundleID)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                OpacityScrubber(value: rule.opacity, label: rule.appName) { newValue in
                    var updated = rule
                    updated.opacity = newValue
                    model.updateRememberedRule(updated, debounced: true)
                }

                IconActionButton(systemImage: "trash", label: "Forget rule for \(rule.appName)") {
                    withAnimation(.snappy(duration: 0.16)) { model.forgetRule(bundleID: rule.bundleID) }
                }
                .help("Remove remembered rule")
            }

            if model.capabilities.contains(.alwaysOnTop) || model.capabilities.contains(.clickThrough) {
                HStack(spacing: 6) {
                    if model.capabilities.contains(.alwaysOnTop) {
                        OptionPill(
                            title: "On top",
                            systemImage: "square.stack.3d.up",
                            active: rule.alwaysOnTop
                        ) {
                            var updated = rule
                            updated.alwaysOnTop.toggle()
                            model.updateRememberedRule(updated)
                        }
                    }
                    if model.capabilities.contains(.clickThrough) {
                        OptionPill(
                            title: "Click-through",
                            systemImage: "cursorarrow.slash",
                            active: rule.clickThrough
                        ) {
                            var updated = rule
                            updated.clickThrough.toggle()
                            model.updateRememberedRule(updated)
                        }
                    }
                    Spacer()
                }
                .padding(.leading, 36)
            }
        }
    }

    @ViewBuilder
    private func appIcon(for bundleID: String) -> some View {
        if let img = BundleIconCache.icon(for: bundleID) {
            Image(nsImage: img).resizable().frame(width: 26, height: 26).accessibilityHidden(true)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
        }
    }
}

private struct ExcludedAppRow: View {
    let model: AppModel
    let item: ExcludedApp
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            if let img = BundleIconCache.icon(for: item.bundleID) {
                Image(nsImage: img).resizable().frame(width: 24, height: 24).accessibilityHidden(true)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(item.appName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(item.bundleID)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                withAnimation(.snappy(duration: 0.16)) { model.include(bundleID: item.bundleID) }
            } label: {
                Text("Allow again")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(MenuPalette.brandInk(colorScheme))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Capsule(style: .continuous).fill(brand.opacity(0.12)))
                    .overlay(Capsule(style: .continuous).strokeBorder(brand.opacity(0.30), lineWidth: 0.75))
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Hotkeys Tab

private struct HotkeysTab: View {
    let model: AppModel
    @State private var recordingAction: HotKeyAction?
    @State private var feedbackMessage: String?
    @State private var keyMonitor: Any?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let feedbackMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                        Text(feedbackMessage)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 4)
                        Button { self.feedbackMessage = nil } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MenuPalette.warningFill))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(MenuPalette.warningBorder, lineWidth: 0.75))
                }

                SettingsSection(
                    title: "Global shortcuts",
                    trailing: {
                        Button {
                            stopRecording()
                            feedbackMessage = nil
                            model.resetAllHotKeys()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("Reset defaults")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(model.hasCustomHotKeys ? brand.opacity(0.13) : MenuPalette.controlFill)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(model.hasCustomHotKeys ? brand.opacity(0.32) : .clear, lineWidth: 0.75)
                            )
                            .foregroundStyle(model.hasCustomHotKeys ? MenuPalette.brandInk(colorScheme) : .secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(!model.hasCustomHotKeys)
                        .opacity(model.hasCustomHotKeys ? 1 : 0.55)
                    }
                ) {
                    VStack(spacing: 0) {
                        ForEach(Array(model.hotKeys.enumerated()), id: \.element.action) { index, binding in
                            if index > 0 {
                                Rectangle().fill(MenuPalette.hairline).frame(height: 0.75).padding(.vertical, 10)
                            }
                            hotkeyRow(binding)
                        }
                    }
                }

                Text("Shortcuts work globally in any app without extra permission. Click a shortcut pill and press a new key combination including ⌘, ⌃, or ⌥. Press Esc to cancel.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .padding(.horizontal, 4)
            }
            .padding(18)
        }
        .onDisappear { stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stopRecording()
        }
    }

    private func hotkeyRow(_ binding: HotKeyBinding) -> some View {
        let isRecording = recordingAction == binding.action
        let hasConflict = model.failedHotKeys.contains(binding.action)
        let isCustomized = !model.isDefaultHotKey(binding.action)

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(binding.action.title)
                        .font(.system(size: 13, weight: .medium))
                    if hasConflict {
                        HStack(spacing: 3) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                            Text("In use")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(Color.orange.opacity(0.14)))
                        .help("Another app already uses this shortcut combination.")
                    }
                }
                Text(binding.action.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            HotKeyRecorderPill(
                display: binding.display,
                isRecording: isRecording,
                hasConflict: hasConflict
            ) {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording(binding.action)
                }
            }

            if isCustomized {
                IconActionButton(systemImage: "arrow.counterclockwise", label: "Reset shortcut for \(binding.action.title)") {
                    stopRecording()
                    feedbackMessage = nil
                    model.resetHotKey(binding.action)
                }
                .help("Reset to \(HotKeyBinding.defaultBinding(for: binding.action).display)")
            } else {
                Color.clear.frame(width: 24, height: 24)
            }
        }
    }

    private func startRecording(_ action: HotKeyAction) {
        stopRecording()
        feedbackMessage = nil
        recordingAction = action
        model.setHotKeyRecording(true)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = UInt32(event.keyCode)
            let mods = HotKeyBinding.carbonModifiers(from: event.modifierFlags)

            // Bare Escape cancels recording cleanly.
            if code == UInt32(kVK_Escape) && mods == 0 {
                stopRecording()
                return nil
            }
            // Ignore standalone modifier key presses until an actual key arrives.
            if HotKeyBinding.isModifierOnlyKey(code) {
                return nil
            }
            if let validationError = model.setHotKey(action: action, keyCode: code, modifiers: mods) {
                feedbackMessage = validationError.errorDescription
                return nil
            }
            feedbackMessage = nil
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if recordingAction != nil {
            recordingAction = nil
            model.setHotKeyRecording(false)
        }
    }
}

private struct HotKeyRecorderPill: View {
    let display: String
    let isRecording: Bool
    let hasConflict: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isRecording {
                    Circle()
                        .fill(brand)
                        .frame(width: 6, height: 6)
                    Text("Press shortcut…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(MenuPalette.brandInk(colorScheme))
                } else {
                    Text(display)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(hasConflict ? .orange : .primary)
                }
            }
            .frame(minWidth: isRecording ? 114 : 78, minHeight: 28)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isRecording
                            ? brand.opacity(colorScheme == .dark ? 0.18 : 0.13)
                            : (isHovered ? Color.primary.opacity(0.09) : MenuPalette.controlFill)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isRecording
                            ? brand.opacity(0.65)
                            : (hasConflict ? Color.orange.opacity(0.55) : (isHovered ? Color.primary.opacity(0.22) : MenuPalette.hairline)),
                        lineWidth: isRecording ? 1.2 : 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(isRecording ? "Press a new shortcut, or Esc to cancel" : "Click to record a new shortcut")
    }
}

// MARK: - About Tab

private struct AboutTab: View {
    @Environment(\.colorScheme) private var colorScheme

    private var version: String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else { return "dev" }
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "v\(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 72, height: 72)
                    .shadow(color: brand.opacity(0.22), radius: 12, y: 4)

                VStack(spacing: 5) {
                    Text("Seethru")
                        .font(.system(size: 20, weight: .semibold))
                    Text(version)
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(MenuPalette.brandInk(colorScheme))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(brand.opacity(0.12)))
                        .overlay(Capsule(style: .continuous).strokeBorder(brand.opacity(0.28), lineWidth: 0.75))
                }

                Text("Make any macOS app window see-through while keeping real mouse, scroll, and keyboard input intact.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                    .padding(.top, 2)
            }

            VStack(spacing: 0) {
                aboutRow("Privacy", value: "100% local — no network, telemetry, or accounts")
                Rectangle().fill(MenuPalette.hairline).frame(height: 0.75).padding(.vertical, 8)
                aboutRow("macOS APIs", value: "Uses private interfaces for parked mode; OS updates may affect it")
                Rectangle().fill(MenuPalette.hairline).frame(height: 0.75).padding(.vertical, 8)
                aboutRow("License", value: "MIT License")
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(MenuPalette.controlFill))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(MenuPalette.hairline, lineWidth: 0.75))
            .frame(maxWidth: 460)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func aboutRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 82, alignment: .leading)
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Section Container

private struct SettingsSection<Trailing: View, Content: View>: View {
    let title: String
    var count: Int? = nil
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let content: () -> Content

    init(
        title: String,
        count: Int? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.count = count
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                if let count {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 8)
                trailing()
            }
            .padding(.horizontal, 4)

            content()
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.045)))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(MenuPalette.hairline, lineWidth: 0.75))
        }
    }
}

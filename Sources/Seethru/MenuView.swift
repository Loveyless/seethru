import AppKit
import SeethruCore
import SwiftUI

let brand = Color(red: 0.12, green: 0.75, blue: 0.62)

// MARK: - Design Tokens

enum MenuPalette {
    static let activeFill = brand.opacity(0.085)
    static let activeBorder = brand.opacity(0.28)
    static let hoverFill = Color.primary.opacity(0.05)
    static let controlFill = Color.primary.opacity(0.06)
    static let hairline = Color.primary.opacity(0.09)
    static let trackFillActiveStart = brand.opacity(0.30)
    static let trackFillActiveEnd = brand.opacity(0.54)
    static let trackFillOpaque = Color.primary.opacity(0.04)
    static let warningFill = Color.orange.opacity(0.11)
    static let warningBorder = Color.orange.opacity(0.28)

    /// Deeper optical teal in Light Mode for crisp WCAG contrast on translucent surfaces.
    static func brandInk(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? brand : Color(red: 0.05, green: 0.54, blue: 0.44)
    }
}

@MainActor
private enum AppIconCache {
    private static let cache = NSCache<NSNumber, NSImage>()

    static func icon(for pid: Int32) -> NSImage? {
        let key = NSNumber(value: pid)
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = NSRunningApplication(processIdentifier: pid)?.icon else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

// MARK: - Popover Root

struct MenuView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @State private var expanded: Set<Int32> = []
    @State private var query = ""

    private var filteredGroups: [AppGroup] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return model.groups }
        return model.groups.filter { group in
            group.name.localizedCaseInsensitiveContains(trimmed)
                || group.windows.contains { $0.displayTitle.localizedCaseInsensitiveContains(trimmed) }
        }
    }

    private var activeGroups: [AppGroup] {
        filteredGroups.filter(isActive)
    }

    private var inactiveGroups: [AppGroup] {
        filteredGroups.filter { !isActive($0) }
    }

    private var showsSearch: Bool {
        model.groups.count >= 6 || !query.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.missingPermissions.isEmpty {
                if let error = model.lastError {
                    errorBanner(error)
                }
                if showsSearch {
                    searchBar
                }
                hairlineDivider
                windowList
            } else {
                hairlineDivider
                permissionGate
            }
            hairlineDivider
            footer
        }
        .frame(width: 372)
        .tint(brand)
        .onAppear { model.refreshPermissions() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text("Seethru")
                    .font(.system(size: 14, weight: .semibold))
                HStack(spacing: 5) {
                    Circle()
                        .fill(model.activeCount > 0 ? brand : Color.secondary.opacity(0.35))
                        .frame(width: 6, height: 6)
                    Text(statusText)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            Button {
                withAnimation(.snappy(duration: 0.16)) { model.resetAll() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10, weight: .semibold))
                    Text("Reset all")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    Capsule(style: .continuous)
                        .fill(model.activeCount > 0 ? brand.opacity(0.14) : MenuPalette.controlFill)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(model.activeCount > 0 ? brand.opacity(0.35) : .clear, lineWidth: 0.75)
                )
                .foregroundStyle(model.activeCount > 0 ? MenuPalette.brandInk(colorScheme) : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(model.activeCount == 0)
            .opacity(model.activeCount == 0 ? 0.55 : 1)
            .keyboardShortcut("r")
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, showsSearch || model.lastError != nil ? 8 : 11)
    }

    private var statusText: String {
        switch model.activeCount {
        case 0: "All windows opaque"
        case 1: "1 transparent window"
        case let n: "\(n) transparent windows"
        }
    }

    // MARK: Search

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
            TextField("Filter apps or windows…", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear filter")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MenuPalette.controlFill))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(MenuPalette.hairline, lineWidth: 0.75))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    // MARK: Error Banner

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 11.5))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button { model.clearError() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss message")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MenuPalette.warningFill))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(MenuPalette.warningBorder, lineWidth: 0.75))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    // MARK: Permission Gate

    /// Seethru does nothing until both permissions are granted, so nothing can half-work later.
    private var permissionGate: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color.orange.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.orange)
            }

            VStack(spacing: 4) {
                Text("Permissions required")
                    .font(.system(size: 13.5, weight: .semibold))
                Text("Grant both macOS permissions so Seethru can render transparent windows.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 270)
            }

            HStack(spacing: 8) {
                permissionBadge("Screen Recording", granted: model.permissions.screenRecording)
                permissionBadge("Accessibility", granted: model.permissions.accessibility)
            }

            Button("Set up permissions…") { bringToFront(openWindow, WindowID.onboarding) }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 16)
    }

    private func permissionBadge(_ title: String, granted: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 11))
                .foregroundStyle(granted ? brand : .orange)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(granted ? .primary : .secondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule(style: .continuous).fill(MenuPalette.controlFill))
    }

    // MARK: Window List

    private var windowList: some View {
        Group {
            if model.groups.isEmpty {
                emptyState(
                    icon: "macwindow.on.rectangle",
                    title: "No open windows",
                    detail: "Open any app window and it will appear here."
                )
            } else if filteredGroups.isEmpty {
                emptyState(
                    icon: "magnifyingglass",
                    title: "No matching windows",
                    detail: "Try a different app or window title."
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if !activeGroups.isEmpty {
                            if !inactiveGroups.isEmpty {
                                sectionHeader("Transparent", count: activeGroups.count)
                            }
                            ForEach(activeGroups) { group in
                                AppRow(model: model, group: group, isActive: true, expanded: binding(for: group))
                            }
                        }

                        if !inactiveGroups.isEmpty {
                            if !activeGroups.isEmpty {
                                sectionHeader("Open windows", count: inactiveGroups.count)
                                    .padding(.top, 6)
                            }
                            ForEach(inactiveGroups) { group in
                                AppRow(model: model, group: group, isActive: false, expanded: binding(for: group))
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .frame(height: listHeight)
            }
        }
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 6)
        .padding(.top, 2)
        .padding(.bottom, 1)
    }

    private func emptyState(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 20)
    }

    private var listHeight: CGFloat {
        let activeHeight = activeGroups.reduce(CGFloat(0)) { total, group in
            let children = expanded.contains(group.id) && group.windows.count > 1 ? CGFloat(group.windows.count) * 34 + 6 : 0
            return total + 82 + children
        }
        let inactiveHeight = inactiveGroups.reduce(CGFloat(0)) { total, group in
            let children = expanded.contains(group.id) && group.windows.count > 1 ? CGFloat(group.windows.count) * 34 + 6 : 0
            return total + 50 + children
        }
        let headers: CGFloat = (!activeGroups.isEmpty && !inactiveGroups.isEmpty) ? 46 : 0
        let total = activeHeight + inactiveHeight + headers + 16
        return min(max(total, 84), 430)
    }

    private func isActive(_ group: AppGroup) -> Bool {
        group.windows.contains { w in
            model.opacity(of: w.id) < 0.999 || model.windowOptions(of: w.id) != .none
        }
    }

    private func binding(for group: AppGroup) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(group.id) },
            set: { if $0 { expanded.insert(group.id) } else { expanded.remove(group.id) } }
        )
    }

    // MARK: Footer

    private var footer: some View {
        let less = model.hotKey(for: .moreTransparent).display
        let more = model.hotKey(for: .moreOpaque).display
        let reset = model.hotKey(for: .reset).display
        return HStack(spacing: 8) {
            HStack(spacing: 4) {
                keycap(less)
                keycap(more)
                keycap(reset)
            }
            .help("Frontmost window: \(less) more transparent, \(more) more opaque, \(reset) reset")

            Spacer(minLength: 4)

            FooterActionButton(title: "Settings", systemImage: "gearshape") {
                bringToFront(openWindow, WindowID.settings)
            }
            .keyboardShortcut(",")

            FooterActionButton(title: "Quit", systemImage: "power") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func keycap(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2.5)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(MenuPalette.controlFill))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(MenuPalette.hairline, lineWidth: 0.6))
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(MenuPalette.hairline)
            .frame(height: 0.75)
    }
}

// MARK: - App Row

struct AppRow: View {
    let model: AppModel
    let group: AppGroup
    let isActive: Bool
    @Binding var expanded: Bool
    @State private var isHovered = false

    private var isSingle: Bool { group.windows.count == 1 }
    private var value: Double { group.windows.map { model.opacity(of: $0.id) }.min() ?? 1 }
    private var rule: AppRule? { model.rule(for: group) }
    private var options: WindowOptions { group.windows.first.map { model.windowOptions(of: $0.id) } ?? .none }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            mainRow

            if isActive {
                quickControlsBar
            }

            if expanded && !isSingle {
                VStack(spacing: 2) {
                    ForEach(group.windows) { w in
                        WindowSubRow(model: model, window: w)
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, 6)
                .padding(.leading, 22)
                .padding(.trailing, 8)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isActive ? MenuPalette.activeFill : (isHovered ? MenuPalette.hoverFill : .clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isActive ? MenuPalette.activeBorder : .clear, lineWidth: 0.75)
        )
        .onHover { isHovered = $0 }
    }

    private var mainRow: some View {
        HStack(spacing: 8) {
            disclosureButton

            appIcon

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(group.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    if rule != nil && !isActive {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(brand)
                            .help("Remembered for this app")
                    }
                }
                if isSingle {
                    Text(group.windows[0].displayTitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("\(group.windows.count) windows")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard !isSingle else { return }
                withAnimation(.snappy(duration: 0.16)) { expanded.toggle() }
            }

            Spacer(minLength: 6)

            OpacityScrubber(value: value, label: group.name) {
                model.setOpacity(app: group, $0)
            }

            if isActive {
                IconActionButton(systemImage: "arrow.counterclockwise", label: "Reset \(group.name)") {
                    withAnimation(.snappy(duration: 0.16)) { model.reset(app: group) }
                }
                .help("Reset this app to 100%")
            } else {
                overflowMenu
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
    }

    @ViewBuilder
    private var disclosureButton: some View {
        if !isSingle {
            Button {
                withAnimation(.snappy(duration: 0.16)) { expanded.toggle() }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 14, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "Hide windows of \(group.name)" : "Show windows of \(group.name)")
        } else {
            Color.clear.frame(width: 14, height: 22)
        }
    }

    @ViewBuilder
    private var appIcon: some View {
        if let img = AppIconCache.icon(for: group.id) {
            Image(nsImage: img)
                .resizable()
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "macwindow")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        }
    }

    private var quickControlsBar: some View {
        HStack(spacing: 5) {
            if let bundleID = group.bundleID {
                OptionPill(
                    title: "Remember",
                    systemImage: rule != nil ? "pin.fill" : "pin",
                    active: rule != nil
                ) {
                    if rule != nil { model.forgetRule(bundleID: bundleID) } else { model.remember(app: group) }
                }
            }

            if model.capabilities.contains(.alwaysOnTop) {
                OptionPill(
                    title: "On top",
                    systemImage: "square.stack.3d.up",
                    active: options.alwaysOnTop
                ) {
                    model.setOptions(app: group, WindowOptions(alwaysOnTop: !options.alwaysOnTop, clickThrough: options.clickThrough))
                }
            }

            if model.capabilities.contains(.clickThrough) {
                OptionPill(
                    title: "Click-through",
                    systemImage: "cursorarrow.slash",
                    active: options.clickThrough
                ) {
                    model.setOptions(app: group, WindowOptions(alwaysOnTop: options.alwaysOnTop, clickThrough: !options.clickThrough))
                }
            }

            Spacer(minLength: 4)

            overflowMenu
        }
        .padding(.leading, 30)
        .padding(.trailing, 8)
        .padding(.bottom, 7)
    }

    private var overflowMenu: some View {
        Menu {
            if group.bundleID != nil {
                Toggle("Remember for this app", isOn: Binding(
                    get: { rule != nil },
                    set: { on in on ? model.remember(app: group) : model.forgetRule(bundleID: group.bundleID!) }
                ))
            }
            if model.capabilities.contains(.alwaysOnTop) {
                Toggle("Always on top", isOn: Binding(
                    get: { options.alwaysOnTop },
                    set: { model.setOptions(app: group, WindowOptions(alwaysOnTop: $0, clickThrough: options.clickThrough)) }
                ))
            }
            if model.capabilities.contains(.clickThrough) {
                Toggle("Click-through", isOn: Binding(
                    get: { options.clickThrough },
                    set: { model.setOptions(app: group, WindowOptions(alwaysOnTop: options.alwaysOnTop, clickThrough: $0)) }
                ))
            }
            Divider()
            Button("Reset this app") { model.reset(app: group) }
                .disabled(!isActive)
            if group.bundleID != nil {
                Button("Never touch this app") { model.exclude(app: group) }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(.secondary)
        .frame(width: 24, height: 24)
        .accessibilityLabel("More options for \(group.name)")
    }
}

// MARK: - Child Window Row

private struct WindowSubRow: View {
    let model: AppModel
    let window: WindowInfo

    private var opacity: Double { model.opacity(of: window.id) }
    private var isTransparent: Bool { opacity < 0.999 }

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1)
                .fill(isTransparent ? brand.opacity(0.6) : MenuPalette.hairline)
                .frame(width: 2, height: 18)

            Text(window.displayTitle)
                .font(.system(size: 11.5))
                .foregroundStyle(isTransparent ? .primary : .secondary)
                .lineLimit(1)

            Spacer(minLength: 6)

            OpacityScrubber(value: opacity, label: window.displayTitle) {
                model.setOpacity(window, $0)
            }

            if isTransparent {
                IconActionButton(systemImage: "arrow.counterclockwise", label: "Reset \(window.displayTitle)") {
                    withAnimation(.snappy(duration: 0.16)) { model.reset(window.id) }
                }
                .help("Reset window to 100%")
            } else {
                Color.clear.frame(width: 24, height: 24)
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Optical Opacity Scrubber

struct OpacityScrubber: View {
    let value: Double
    let label: String
    let onChange: (Double) -> Void

    @State private var isHovered = false
    @State private var isDragging = false

    private static let minOpacity = OpacityStepper.minimum
    private static let maxOpacity = OpacityStepper.maximum

    private var normalized: Double {
        let clamped = OpacityStepper.clamp(value)
        return (clamped - Self.minOpacity) / (Self.maxOpacity - Self.minOpacity)
    }

    private var isTransparent: Bool { value < 0.999 }
    private var percent: Int { Int((OpacityStepper.clamp(value) * 100).rounded()) }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let fillWidth = max(4, width * normalized)

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(MenuPalette.controlFill)

                // Optical scale ticks (25% / 50%) kept clear of the right-side percentage readout.
                ZStack(alignment: .leading) {
                    tickMark.offset(x: width * 0.25)
                    tickMark.offset(x: width * 0.50)
                }
                .opacity(isHovered || isDragging ? 0.55 : (isTransparent ? 0.28 : 0.16))

                // Flat-ended fill clipped by the outer capsule so the optical needle aligns razor-sharp.
                Rectangle()
                    .fill(
                        isTransparent
                            ? AnyShapeStyle(LinearGradient(
                                colors: [MenuPalette.trackFillActiveStart, MenuPalette.trackFillActiveEnd],
                                startPoint: .leading,
                                endPoint: .trailing
                            ))
                            : AnyShapeStyle(MenuPalette.trackFillOpaque)
                    )
                    .frame(width: fillWidth)

                // Crisp indicator hairline at the active split point.
                if isTransparent || isHovered || isDragging {
                    Capsule(style: .continuous)
                        .fill(isTransparent ? brand : Color.primary.opacity(0.45))
                        .frame(width: 2.5, height: 14)
                        .offset(x: max(2, min(width - 4.5, fillWidth - 2.5)))
                }

                // Right-aligned tabular percentage readout.
                HStack {
                    Spacer(minLength: 0)
                    Text("\(percent)%")
                        .font(.system(size: 11, weight: isTransparent ? .semibold : .medium).monospacedDigit())
                        .foregroundStyle(isTransparent ? .primary : .secondary)
                        .padding(.trailing, 7)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isDragging
                            ? brand.opacity(0.70)
                            : (isTransparent ? brand.opacity(0.34) : (isHovered ? Color.primary.opacity(0.18) : MenuPalette.hairline)),
                        lineWidth: isDragging ? 1 : 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        isDragging = true
                        onChange(opacity(forX: drag.location.x, width: width))
                    }
                    .onEnded { drag in
                        onChange(opacity(forX: drag.location.x, width: width))
                        isDragging = false
                    }
            )
        }
        .frame(width: 126, height: 24)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Opacity of \(label)")
        .accessibilityValue("\(percent) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(OpacityStepper.step(value, .moreOpaque))
            case .decrement: onChange(OpacityStepper.step(value, .moreTransparent))
            @unknown default: break
            }
        }
    }

    private var tickMark: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.35))
            .frame(width: 1, height: 6)
    }

    private func opacity(forX x: CGFloat, width: CGFloat) -> Double {
        let ratio = min(1, max(0, Double(x / width)))
        if ratio <= 0.02 { return Self.minOpacity }
        if ratio >= 0.97 { return Self.maxOpacity }
        let raw = Self.minOpacity + ratio * (Self.maxOpacity - Self.minOpacity)
        return OpacityStepper.clamp((raw * 100).rounded() / 100)
    }
}

// MARK: - Supporting Controls

struct OptionPill: View {
    let title: String
    let systemImage: String
    let active: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3.5)
            .background(
                Capsule(style: .continuous)
                    .fill(active ? brand.opacity(colorScheme == .dark ? 0.18 : 0.14) : (isHovered ? Color.primary.opacity(0.08) : MenuPalette.controlFill))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(active ? brand.opacity(0.45) : .clear, lineWidth: 0.75)
            )
            .foregroundStyle(active ? MenuPalette.brandInk(colorScheme) : .secondary)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

struct IconActionButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? MenuPalette.hoverFill : .clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(label)
    }
}

private struct FooterActionButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .medium))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(isHovered ? .primary : .secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? MenuPalette.hoverFill : .clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

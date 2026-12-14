import Carbon.HIToolbox
import Foundation
import Testing
@testable import SeethruCore

@MainActor
final class FakeHotKeyRegistrar: HotKeyRegistering {
    var registered: [HotKeyBinding] = []
    var unregisterCount = 0
    var failActions: Set<HotKeyAction> = []

    @discardableResult
    func register(_ bindings: [HotKeyBinding], handler: @escaping @MainActor (HotKeyAction) -> Void) -> [HotKeyAction] {
        registered = bindings
        return bindings.filter { !$0.isAlias && failActions.contains($0.action) }.map(\.action)
    }

    func unregisterAll() {
        unregisterCount += 1
        registered = []
    }
}

@Suite struct HotKeysTests {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("seethru-hk-\(UUID().uuidString)/hotkeys.json")
    }

    @Test func validatesModifierRequirementAndRejectsBareKeys() {
        #expect(HotKeyBinding.validate(keyCode: UInt32(kVK_ANSI_A), modifiers: 0) == .missingPrimaryModifier)
        #expect(HotKeyBinding.validate(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(shiftKey)) == .missingPrimaryModifier)
        #expect(HotKeyBinding.validate(keyCode: UInt32(kVK_Command), modifiers: UInt32(cmdKey)) == .modifierOnly)
        #expect(HotKeyBinding.validate(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(cmdKey)) == nil)
        #expect(HotKeyBinding.validate(keyCode: UInt32(kVK_DownArrow), modifiers: UInt32(controlKey | optionKey)) == nil)
    }

    @Test func formatsReadableKeyDisplaysMatchingDefaults() {
        let cmdShift = UInt32(cmdKey | shiftKey)
        #expect(HotKeyBinding.formatDisplay(keyCode: UInt32(kVK_ANSI_Equal), modifiers: cmdShift) == "⌘⇧+")
        #expect(HotKeyBinding.formatDisplay(keyCode: UInt32(kVK_ANSI_Minus), modifiers: cmdShift) == "⌘⇧-")
        #expect(HotKeyBinding.formatDisplay(keyCode: UInt32(kVK_ANSI_0), modifiers: cmdShift) == "⌘⇧0")
        #expect(HotKeyBinding.formatDisplay(keyCode: UInt32(kVK_DownArrow), modifiers: UInt32(controlKey | optionKey)) == "⌃⌥↓")
        #expect(HotKeyBinding.formatDisplay(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | optionKey)) == "⌘⌥K")
    }

    @Test func effectiveBindingsDropNumpadAliasesOnlyForCustomizedActions() {
        var custom = HotKeyBinding.defaults
        let idx = custom.firstIndex { $0.action == .moreTransparent }!
        custom[idx] = HotKeyBinding(
            action: .moreTransparent,
            keyCode: UInt32(kVK_DownArrow),
            modifiers: UInt32(controlKey | optionKey),
            display: "⌃⌥↓"
        )
        let effective = HotKeyBinding.effectiveBindings(from: custom)
        let aliases = effective.filter(\.isAlias)
        #expect(aliases.map(\.action).contains(.moreOpaque))
        #expect(aliases.map(\.action).contains(.reset))
        #expect(!aliases.map(\.action).contains(.moreTransparent))
    }

    @Test func storeRoundTripsRejectsDuplicatesAndResets() throws {
        let url = tempURL()
        let a = HotKeyStore(url: url)
        #expect(a.isDefault)

        // Assigning the exact combo used by .reset to .moreTransparent must be rejected.
        let resetDefault = HotKeyBinding.defaultBinding(for: .reset)
        let dup = HotKeyBinding(
            action: .moreTransparent,
            keyCode: resetDefault.keyCode,
            modifiers: resetDefault.modifiers,
            display: resetDefault.display
        )
        #expect(throws: HotKeyValidationError.duplicate(.reset)) {
            try a.set(dup)
        }

        // Valid custom shortcut persists to disk and reloads cleanly.
        let custom = HotKeyBinding(
            action: .moreTransparent,
            keyCode: UInt32(kVK_ANSI_LeftBracket),
            modifiers: UInt32(cmdKey | optionKey),
            display: "⌘⌥["
        )
        try a.set(custom)
        #expect(!a.isDefault)
        #expect(!a.isDefault(.moreTransparent))

        let b = HotKeyStore(url: url)
        b.load()
        #expect(b.binding(for: .moreTransparent) == custom)
        #expect(b.binding(for: .moreOpaque) == HotKeyBinding.defaultBinding(for: .moreOpaque))

        try b.reset(.moreTransparent)
        #expect(b.isDefault)
    }

    @MainActor
    @Test func appModelPausesHotKeysDuringRecordingAndReportsConflicts() {
        let ws = FakeWindows()
        let backend = FakeBackend()
        let registrar = FakeHotKeyRegistrar()
        let hkStore = HotKeyStore(url: tempURL())
        let rulesURL = FileManager.default.temporaryDirectory.appendingPathComponent("seethru-r-\(UUID().uuidString)/rules.json")
        let m = AppModel(
            windows: ws,
            store: RulesStore(url: rulesURL),
            backend: backend,
            hotKeyStore: hkStore,
            hotKeyRegistrar: registrar,
            permissionProvider: { PermissionStatus(accessibility: true, screenRecording: true) }
        )
        m.start()
        defer { m.shutdown() }
        #expect(!registrar.registered.isEmpty)

        // Recording pauses global hotkeys so Carbon does not intercept the user's keypress.
        m.setHotKeyRecording(true)
        #expect(registrar.registered.isEmpty)

        // Releasing recording re-registers immediately.
        m.setHotKeyRecording(false)
        #expect(!registrar.registered.isEmpty)

        // Setting a custom shortcut updates observable state and surfaces registrar conflicts.
        registrar.failActions = [.reset]
        let err = m.setHotKey(action: .reset, keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(cmdKey | optionKey))
        #expect(err == nil)
        #expect(m.hotKey(for: .reset).display == "⌘⌥R")
        #expect(m.failedHotKeys == [.reset])
        #expect(m.hasCustomHotKeys)

        registrar.failActions = []
        m.resetAllHotKeys()
        #expect(!m.hasCustomHotKeys)
        #expect(m.failedHotKeys.isEmpty)
        #expect(m.hotKey(for: .reset) == HotKeyBinding.defaultBinding(for: .reset))
    }
}

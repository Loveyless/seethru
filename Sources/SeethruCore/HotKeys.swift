import AppKit
import Carbon.HIToolbox
import Foundation

public enum HotKeyAction: UInt32, CaseIterable, Codable, Hashable, Sendable {
    case moreOpaque = 1
    case moreTransparent
    case reset

    public var title: String {
        switch self {
        case .moreOpaque: "More opaque"
        case .moreTransparent: "More transparent"
        case .reset: "Reset window"
        }
    }

    public var subtitle: String {
        switch self {
        case .moreOpaque: "Increase frontmost window opacity by 10%"
        case .moreTransparent: "Decrease frontmost window opacity by 10%"
        case .reset: "Restore frontmost window to 100% opaque"
        }
    }
}

public enum HotKeyValidationError: Error, Equatable, LocalizedError, Sendable {
    case modifierOnly
    case missingPrimaryModifier
    case duplicate(HotKeyAction)

    public var errorDescription: String? {
        switch self {
        case .modifierOnly:
            "Press a key together with ⌘, ⌃, or ⌥."
        case .missingPrimaryModifier:
            "Include at least one modifier key (⌘, ⌃, or ⌥)."
        case .duplicate(let other):
            "Already assigned to “\(other.title)”."
        }
    }
}

public struct HotKeyBinding: Equatable, Hashable, Codable, Sendable {
    public var action: HotKeyAction
    public var keyCode: UInt32
    public var modifiers: UInt32
    public var display: String
    /// Extra spelling of the same shortcut (the numpad has its own keys). Not shown in Settings.
    public var isAlias: Bool

    public init(action: HotKeyAction, keyCode: UInt32, modifiers: UInt32, display: String, isAlias: Bool = false) {
        self.action = action
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.display = display
        self.isAlias = isAlias
    }

    private enum CodingKeys: String, CodingKey {
        case action, keyCode, modifiers, display, isAlias
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decode(HotKeyAction.self, forKey: .action)
        keyCode = try c.decode(UInt32.self, forKey: .keyCode)
        modifiers = try c.decode(UInt32.self, forKey: .modifiers)
        display = try c.decode(String.self, forKey: .display)
        isAlias = try c.decodeIfPresent(Bool.self, forKey: .isAlias) ?? false
    }

    /// ⌘⇧ + key. Carbon hotkeys need no extra permission. "+" is Shift and the "=" key, so no extra Shift is needed.
    public static let defaults: [HotKeyBinding] = {
        let mods = UInt32(cmdKey | shiftKey)
        return [
            HotKeyBinding(action: .moreTransparent, keyCode: UInt32(kVK_ANSI_Minus), modifiers: mods, display: "⌘⇧-"),
            HotKeyBinding(action: .moreOpaque, keyCode: UInt32(kVK_ANSI_Equal), modifiers: mods, display: "⌘⇧+"),
            HotKeyBinding(action: .reset, keyCode: UInt32(kVK_ANSI_0), modifiers: mods, display: "⌘⇧0"),
        ]
    }()

    /// The same shortcuts on the numpad keys. Not shown in Settings.
    public static let aliases: [HotKeyBinding] = {
        let mods = UInt32(cmdKey | shiftKey)
        return [
            HotKeyBinding(action: .moreOpaque, keyCode: UInt32(kVK_ANSI_KeypadPlus), modifiers: mods, display: "⌘⇧ numpad +", isAlias: true),
            HotKeyBinding(action: .moreTransparent, keyCode: UInt32(kVK_ANSI_KeypadMinus), modifiers: mods, display: "⌘⇧ numpad -", isAlias: true),
            HotKeyBinding(action: .reset, keyCode: UInt32(kVK_ANSI_Keypad0), modifiers: mods, display: "⌘⇧ numpad 0", isAlias: true),
        ]
    }()

    public static func defaultBinding(for action: HotKeyAction) -> HotKeyBinding {
        defaults.first { $0.action == action }!
    }

    /// Combines primary bindings with numpad aliases only for actions that still use their default combo.
    public static func effectiveBindings(from primary: [HotKeyBinding]) -> [HotKeyBinding] {
        let activeAliases = aliases.filter { alias in
            let def = defaultBinding(for: alias.action)
            guard let cur = primary.first(where: { $0.action == alias.action }) else { return false }
            return cur.keyCode == def.keyCode && cur.modifiers == def.modifiers
        }
        return primary + activeAliases
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        return result
    }

    public static func isModifierOnlyKey(_ keyCode: UInt32) -> Bool {
        let modifierKeys: Set<Int> = [
            kVK_Command, kVK_RightCommand,
            kVK_Shift, kVK_RightShift,
            kVK_Option, kVK_RightOption,
            kVK_Control, kVK_RightControl,
            kVK_CapsLock, kVK_Function,
        ]
        return modifierKeys.contains(Int(keyCode))
    }

    public static func hasRequiredModifier(_ modifiers: UInt32) -> Bool {
        (modifiers & UInt32(cmdKey | controlKey | optionKey)) != 0
    }

    public static func validate(keyCode: UInt32, modifiers: UInt32) -> HotKeyValidationError? {
        if isModifierOnlyKey(keyCode) { return .modifierOnly }
        if !hasRequiredModifier(modifiers) { return .missingPrimaryModifier }
        return nil
    }

    /// Formats a shortcut using the same compact symbol order as Seethru's defaults (⌘ ⌃ ⌥ ⇧ + key).
    public static func formatDisplay(keyCode: UInt32, modifiers: UInt32) -> String {
        var out = ""
        if (modifiers & UInt32(cmdKey)) != 0 { out += "⌘" }
        if (modifiers & UInt32(controlKey)) != 0 { out += "⌃" }
        if (modifiers & UInt32(optionKey)) != 0 { out += "⌥" }
        if (modifiers & UInt32(shiftKey)) != 0 { out += "⇧" }
        out += keySymbol(for: keyCode, modifiers: modifiers)
        return out
    }

    private static func keySymbol(for keyCode: UInt32, modifiers: UInt32) -> String {
        let shiftOnly = (modifiers & UInt32(shiftKey)) != 0 && (modifiers & UInt32(optionKey | controlKey)) == 0
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Equal: return shiftOnly ? "+" : "="
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_ANSI_Keypad0: return "Num 0"
        case kVK_ANSI_Keypad1: return "Num 1"
        case kVK_ANSI_Keypad2: return "Num 2"
        case kVK_ANSI_Keypad3: return "Num 3"
        case kVK_ANSI_Keypad4: return "Num 4"
        case kVK_ANSI_Keypad5: return "Num 5"
        case kVK_ANSI_Keypad6: return "Num 6"
        case kVK_ANSI_Keypad7: return "Num 7"
        case kVK_ANSI_Keypad8: return "Num 8"
        case kVK_ANSI_Keypad9: return "Num 9"
        case kVK_ANSI_KeypadPlus: return "Num +"
        case kVK_ANSI_KeypadMinus: return "Num -"
        case kVK_ANSI_KeypadMultiply: return "Num *"
        case kVK_ANSI_KeypadDivide: return "Num /"
        case kVK_ANSI_KeypadEnter: return "⌤"
        default: return "Key\(keyCode)"
        }
    }
}

private struct HotKeysFile: Codable {
    static let currentVersion = 1
    var version: Int = HotKeysFile.currentVersion
    var bindings: [HotKeyBinding]
}

/// Persists custom global hotkeys separately from `rules.json` (preserving rules schema v1).
public final class HotKeyStore {
    public let url: URL
    public private(set) var bindings: [HotKeyBinding]

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Seethru", isDirectory: true)
            .appendingPathComponent("hotkeys.json")
    }

    public init(url: URL = HotKeyStore.defaultURL) {
        self.url = url
        self.bindings = HotKeyBinding.defaults
    }

    public var isDefault: Bool {
        bindings == HotKeyBinding.defaults
    }

    public func isDefault(_ action: HotKeyAction) -> Bool {
        binding(for: action) == HotKeyBinding.defaultBinding(for: action)
    }

    public func binding(for action: HotKeyAction) -> HotKeyBinding {
        bindings.first { $0.action == action } ?? HotKeyBinding.defaultBinding(for: action)
    }

    public func load() {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(HotKeysFile.self, from: data),
              file.version <= HotKeysFile.currentVersion else {
            bindings = HotKeyBinding.defaults
            return
        }
        var merged = HotKeyBinding.defaults
        for saved in file.bindings where HotKeyBinding.validate(keyCode: saved.keyCode, modifiers: saved.modifiers) == nil {
            if let idx = merged.firstIndex(where: { $0.action == saved.action }) {
                var clean = saved
                clean.isAlias = false
                clean.display = HotKeyBinding.formatDisplay(keyCode: saved.keyCode, modifiers: saved.modifiers)
                merged[idx] = clean
            }
        }
        bindings = merged
    }

    public func set(_ binding: HotKeyBinding) throws {
        if let err = HotKeyBinding.validate(keyCode: binding.keyCode, modifiers: binding.modifiers) {
            throw err
        }
        if let conflict = bindings.first(where: {
            $0.action != binding.action && $0.keyCode == binding.keyCode && $0.modifiers == binding.modifiers
        }) {
            throw HotKeyValidationError.duplicate(conflict.action)
        }
        var normalized = binding
        normalized.isAlias = false
        normalized.display = HotKeyBinding.formatDisplay(keyCode: binding.keyCode, modifiers: binding.modifiers)
        if let idx = bindings.firstIndex(where: { $0.action == binding.action }) {
            bindings[idx] = normalized
        } else {
            bindings.append(normalized)
        }
        try save()
    }

    public func reset(_ action: HotKeyAction) throws {
        try set(HotKeyBinding.defaultBinding(for: action))
    }

    public func resetAll() throws {
        bindings = HotKeyBinding.defaults
        try save()
    }

    public func save() throws {
        if isDefault {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(HotKeysFile(bindings: bindings)).write(to: url, options: .atomic)
    }
}

@MainActor
public protocol HotKeyRegistering: AnyObject {
    @discardableResult
    func register(_ bindings: [HotKeyBinding], handler: @escaping @MainActor (HotKeyAction) -> Void) -> [HotKeyAction]
    func unregisterAll()
}

@MainActor
public final class HotKeyCenter: HotKeyRegistering {
    public static let shared = HotKeyCenter()
    private var refs: [EventHotKeyRef] = []
    private var handler: (@MainActor (HotKeyAction) -> Void)?
    private var actionsByID: [UInt32: HotKeyAction] = [:]
    private var installed: EventHandlerRef?
    private static let signature: OSType = 0x5345_4554 // 'SEET'

    /// Returns the actions whose key combo could not be registered (already taken by another app).
    @discardableResult
    public func register(_ bindings: [HotKeyBinding] = HotKeyBinding.defaults + HotKeyBinding.aliases,
                         handler: @escaping @MainActor (HotKeyAction) -> Void) -> [HotKeyAction] {
        unregisterAll()
        self.handler = handler
        installHandlerIfNeeded()
        var failed: [HotKeyAction] = []
        actionsByID = [:]
        for (index, b) in bindings.enumerated() {
            var ref: EventHotKeyRef?
            let number = UInt32(index + 1)
            actionsByID[number] = b.action
            let id = EventHotKeyID(signature: Self.signature, id: number)
            let status = RegisterEventHotKey(b.keyCode, b.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref) } else if !b.isAlias { failed.append(b.action) }
        }
        return failed
    }

    public func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
    }

    private func installHandlerIfNeeded() {
        guard installed == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            let s = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                      nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            guard s == noErr, hk.signature == 0x5345_4554 else { return OSStatus(eventNotHandledErr) }
            let number = hk.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let center = HotKeyCenter.shared
                    if let action = center.actionsByID[number] { center.handler?(action) }
                }
            }
            return noErr
        }, 1, &spec, nil, &installed)
    }
}

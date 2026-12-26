import Testing
import CoreGraphics
import Foundation
@testable import Napoleon

@MainActor
@Suite struct SettingsStoreTests {
    private static let suiteName = "napoleon.test.SettingsStoreTests"

    private func makeSuite() -> (UserDefaults, String) {
        let defaults = UserDefaults(suiteName: Self.suiteName)!
        defaults.removePersistentDomain(forName: Self.suiteName)
        return (defaults, Self.suiteName)
    }

    @Test func persistsShowDelayMsAcrossInstances() {
        let (defaults, name) = makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store1 = SettingsStore(defaults: defaults)
        store1.showDelayMs = 250

        let store2 = SettingsStore(defaults: defaults)
        #expect(store2.showDelayMs == 250)
    }

    @Test func scopeSwitchesPersistIndependently() {
        let (defaults, name) = makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let settings = SettingsStore(defaults: defaults)
        settings.scope.includeMinimized = true
        #expect(SettingsStore(defaults: defaults).scope == .init(includeMinimized: true))
        settings.scope.includeHiddenApps = true
        settings.scope.includeOtherSpaces = true
        #expect(SettingsStore(defaults: defaults).scope == .init(
            includeOtherSpaces: true, includeMinimized: true, includeHiddenApps: true
        ))
        settings.scope.includeMinimized = false
        #expect(SettingsStore(defaults: defaults).scope == .init(includeOtherSpaces: true, includeHiddenApps: true))
    }

    @Test func persistsAllWindowsChordAcrossInstances() {
        let (defaults, name) = makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store1 = SettingsStore(defaults: defaults)
        let newChord = Chord(keyCode: 49, modifiers: UInt(CGEventFlags([.maskCommand, .maskShift]).rawValue))
        store1.allWindowsChord = newChord

        let store2 = SettingsStore(defaults: defaults)
        #expect(store2.allWindowsChord == newChord)
    }

    @Test func defaultsMatchSpec() {
        let (defaults, name) = makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        #expect(store.allWindowsChord == Chord(keyCode: 48, modifiers: UInt(CGEventFlags.maskCommand.rawValue)))
        #expect(store.currentAppChord == Chord(keyCode: 50, modifiers: UInt(CGEventFlags.maskCommand.rawValue)))
        #expect(store.scope == .init(includeOtherSpaces: false))
        #expect(store.showDelayMs == 100)
        #expect(store.thumbnailMaxCacheBytes == 32 * 1024 * 1024)
        #expect(store.pinyinSearchEnabled == true)
        #expect(store.groupWindowsByApplication == false)
        #expect(!store.edgeTilingEnabled)
        #expect(store.edgeTilingMarginPixels == 8)
        // Task 21 新增项的默认值：显示窗口标题（用户要求默认开）、中等卡片、不跟随系统明暗
        // （= 始终深色，保持 Phase 5 起验证过的观感）。
        #expect(store.showWindowTitle == true)
        #expect(store.cardSize == .medium)
        #expect(store.followSystemAppearance == false)
    }

    @Test func edgeTilingRemembersMarginWhenDisabled() {
        let (defaults, name) = makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.edgeTilingEnabled = true
        store.edgeTilingMarginPixels = 13
        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.edgeTilingEnabled)
        #expect(reloaded.edgeTilingMarginPixels == 13)

        reloaded.edgeTilingEnabled = false
        let disabled = SettingsStore(defaults: defaults)
        #expect(!disabled.edgeTilingEnabled)
        #expect(disabled.edgeTilingMarginPixels == 13)
    }

    @Test func edgeTilingMarginClampsOnReadAndWrite() {
        let (defaults, name) = makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let key = "napoleon.edgeTilingMarginPixels"
        for (input, expected) in [(Int.min, 1), (1, 1), (20, 20), (Int.max, 20)] {
            defaults.set(input, forKey: key)
            #expect(SettingsStore(defaults: defaults).edgeTilingMarginPixels == expected)
            defaults.removeObject(forKey: key)
            let store = SettingsStore(defaults: defaults)
            store.edgeTilingMarginPixels = input
            #expect(store.edgeTilingMarginPixels == expected)
            #expect(defaults.integer(forKey: key) == expected)
        }
        defaults.set("bad value", forKey: key)
        #expect(SettingsStore(defaults: defaults).edgeTilingMarginPixels == 8)
    }

    @Test func resetsAndPersistsBothHotkeysToDefaults() {
        let (defaults, name) = makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.allWindowsChord = Chord(
            keyCode: 49,
            modifiers: UInt(CGEventFlags([.maskCommand, .maskAlternate]).rawValue)
        )
        store.currentAppChord = Chord(
            keyCode: 50,
            modifiers: UInt(CGEventFlags([.maskControl, .maskAlternate]).rawValue)
        )

        #expect(store.hotkeysAreDefault == false)
        store.resetHotkeysToDefaults()
        #expect(store.hotkeysAreDefault == true)

        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.allWindowsChord == SettingsStore.defaultAllWindowsChord)
        #expect(reloaded.currentAppChord == SettingsStore.defaultCurrentAppChord)
    }

    @Test func persistsShowWindowTitleAndCardSizeAcrossInstances() {
        let (defaults, name) = makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store1 = SettingsStore(defaults: defaults)
        store1.showWindowTitle = false
        store1.cardSize = .large
        store1.followSystemAppearance = true
        store1.groupWindowsByApplication = true

        let store2 = SettingsStore(defaults: defaults)
        #expect(store2.showWindowTitle == false)
        #expect(store2.cardSize == .large)
        #expect(store2.followSystemAppearance == true)
        #expect(store2.groupWindowsByApplication == true)
    }

    @Test func unknownPersistedCardSizeFallsBackToDefault() {
        let (defaults, name) = makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        // 手改 plist / 降级安装留下的未知档位值不能让卡片尺寸崩坏——回落默认档。
        defaults.set("gigantic", forKey: "napoleon.cardSize")
        #expect(SettingsStore(defaults: defaults).cardSize == .medium)
    }
}

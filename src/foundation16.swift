// iOS 16 Foundation / CoreMedia / UIKit Swift-overlay APIs that Spotify calls
// unguarded (its deployment target is 16.1), reimplemented on iOS 15 API.
//
// Each function is an extension member with the same signature as the original,
// exported under the original's mangled name via @_silgen_name, so the Swift
// calling convention matches by construction (self in x20, indirect results in
// x8, generic metadata/witness tables last).
//
// iOS 16 Foundation types that are new (Locale.Language, URL.DirectoryHint, ...)
// are resilient, so Spotify only handles them through their metadata and the
// functions below. The SF* stand-ins are therefore free to use their own layout;
// this module is built with -enable-library-evolution so they are passed
// indirectly exactly like the originals. Their metadata accessors, nominal type
// descriptors and conformances are aliased to the original names in
// src/aliases.txt.

import CoreMedia
import Foundation
import UIKit

// MARK: - Stand-in types

/// URL.DirectoryHint. Case order matches Foundation (tag 3 = inferFromPath).
public enum SFDirectoryHint {
    case isDirectory
    case notDirectory
    case checkFileSystem
    case inferFromPath
}

/// Locale.IdentifierType. Case order matches Foundation (tag 1 = bcp47).
public enum SFLocaleIdentifierType {
    case icu
    case bcp47
    case cldr
}

/// Locale.Language, e.g. "en-US" / "zh-Hant-TW".
public struct SFLanguage {
    var identifier: String
}

/// Locale.LanguageCode, e.g. "en".
public struct SFLanguageCode {
    var identifier: String
}

/// Locale.Region, e.g. "US".
public struct SFRegion {
    var identifier: String
}

/// Locale.Script, e.g. "Hant".
public struct SFScript {
    var identifier: String
}

/// SwiftUI.UIHostingControllerSizingOptions.
public struct SFSizingOptions: OptionSet {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
}

// MARK: - URL

extension URL {
    // URL.appending(queryItems:)
    @_silgen_name("$s10Foundation3URLV9appending10queryItemsACSayAA12URLQueryItemVG_tF")
    public func spotifill_appending(queryItems: [URLQueryItem]) -> URL {
        guard !queryItems.isEmpty,
              var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        components.queryItems = (components.queryItems ?? []) + queryItems
        return components.url ?? self
    }

    // URL.append(queryItems:)
    @_silgen_name("$s10Foundation3URLV6append10queryItemsySayAA12URLQueryItemVG_tF")
    public mutating func spotifill_append(queryItems: [URLQueryItem]) {
        self = spotifill_appending(queryItems: queryItems)
    }

    // URL.appending<S: StringProtocol>(path:directoryHint:)
    @_silgen_name("$s10Foundation3URLV9appending4path13directoryHintACx_AC09DirectoryF0OtSyRzlF")
    public func spotifill_appending<S: StringProtocol>(path: S, directoryHint: SFDirectoryHint) -> URL {
        let path = String(path)
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.isEmpty else { return self }
        var url = self
        for (i, part) in parts.enumerated() {
            let isLast = i == parts.count - 1
            guard isLast else {
                url = url.appendingPathComponent(String(part), isDirectory: true)
                continue
            }
            switch directoryHint {
            case .isDirectory: url = url.appendingPathComponent(String(part), isDirectory: true)
            case .notDirectory: url = url.appendingPathComponent(String(part), isDirectory: false)
            case .checkFileSystem: url = url.appendingPathComponent(String(part))
            case .inferFromPath: url = url.appendingPathComponent(String(part), isDirectory: path.hasSuffix("/"))
            }
        }
        return url
    }

    // URL.host(percentEncoded:)
    @_silgen_name("$s10Foundation3URLV4host14percentEncodedSSSgSb_tF")
    public func spotifill_host(percentEncoded: Bool) -> String? {
        guard percentEncoded else { return host }
        return URLComponents(url: self, resolvingAgainstBaseURL: false)?.percentEncodedHost ?? host
    }

    // static URL.applicationSupportDirectory
    public static var spotifill_applicationSupportDirectory: URL {
        @_silgen_name("$s10Foundation3URLV27applicationSupportDirectoryACvgZ")
        get {
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        }
    }
}

// MARK: - Locale

private func bcp47(_ identifier: String) -> String {
    // "en_US@calendar=..." -> "en-US"
    let base = identifier.split(separator: "@", maxSplits: 1).first.map(String.init) ?? identifier
    return base.replacingOccurrences(of: "_", with: "-")
}

extension Locale {
    // Locale.identifier(_: Locale.IdentifierType) -> String
    @_silgen_name("$s10Foundation6LocaleV10identifierySSAC14IdentifierTypeOF")
    public func spotifill_identifier(_ type: SFLocaleIdentifierType) -> String {
        switch type {
        case .bcp47: return bcp47(identifier)
        case .icu, .cldr: return identifier
        }
    }

    // Locale.language
    public var spotifill_language: SFLanguage {
        @_silgen_name("$s10Foundation6LocaleV8languageAC8LanguageVvg")
        get {
            let parts = [languageCode, scriptCode, regionCode].compactMap { $0 }
            return SFLanguage(identifier: parts.isEmpty ? bcp47(identifier) : parts.joined(separator: "-"))
        }
    }

    // Locale.region
    public var spotifill_region: SFRegion? {
        @_silgen_name("$s10Foundation6LocaleV6regionAC6RegionVSgvg")
        get { regionCode.map(SFRegion.init(identifier:)) }
    }

    // Locale.init(languageCode:script:languageRegion:)
    // Exported as $s10Foundation6LocaleV12languageCode6script0C6RegionA2C08LanguageD0VSg_AC6ScriptVSgAC0F0VSgtcfC via src/aliases.txt
    // (@_silgen_name is ignored on initializers).
    public init(spotifill_languageCode languageCode: SFLanguageCode?, script: SFScript?, languageRegion: SFRegion?) {
        var components: [String: String] = [:]
        if let languageCode { components[NSLocale.Key.languageCode.rawValue] = languageCode.identifier }
        if let script { components[NSLocale.Key.scriptCode.rawValue] = script.identifier }
        if let languageRegion { components[NSLocale.Key.countryCode.rawValue] = languageRegion.identifier }
        self.init(identifier: Locale.identifier(fromComponents: components))
    }
}

extension SFLanguage {
    // Locale.Language.init(identifier:)
    // Exported as $s10Foundation6LocaleV8LanguageV10identifierAESS_tcfC via src/aliases.txt
    // (@_silgen_name is ignored on initializers).
    public init(spotifill_identifier identifier: String) {
        self.identifier = bcp47(identifier)
    }

    // Locale.Language.languageCode
    public var spotifill_languageCode: SFLanguageCode? {
        @_silgen_name("$s10Foundation6LocaleV8LanguageV12languageCodeAC0cE0VSgvg")
        get { Locale(identifier: identifier).languageCode.map(SFLanguageCode.init(identifier:)) }
    }

    // Locale.Language.characterDirection
    public var spotifill_characterDirection: Locale.LanguageDirection {
        @_silgen_name("$s10Foundation6LocaleV8LanguageV18characterDirectionSo08NSLocalecE0Vvg")
        get { Locale.characterDirection(forLanguage: Locale(identifier: identifier).languageCode ?? identifier) }
    }
}

extension SFLanguageCode {
    // Locale.LanguageCode.identifier
    public var spotifill_identifier: String {
        @_silgen_name("$s10Foundation6LocaleV12LanguageCodeV10identifierSSvg")
        get { identifier }
    }
}

extension SFRegion {
    // Locale.Region.identifier
    public var spotifill_identifier: String {
        @_silgen_name("$s10Foundation6LocaleV6RegionV10identifierSSvg")
        get { identifier }
    }
}

// Locale.Components / Locale.Language.Components (iOS 16)
public struct SFLocaleComponents {
    var identifier: String
}

public struct SFLanguageComponents {
    var identifier: String
}

extension SFLocaleComponents {
    // Exported as $s10Foundation6LocaleV10ComponentsV10identifierAESS_tcfC via src/aliases.txt.
    public init(spotifill_identifier identifier: String) {
        self.identifier = identifier
    }

    public var spotifill_languageComponents: SFLanguageComponents {
        @_silgen_name("$s10Foundation6LocaleV10ComponentsV08languageC0AC8LanguageVADVvg")
        get { SFLanguageComponents(identifier: identifier) }
    }
}

extension SFLanguageComponents {
    public var spotifill_languageCode: SFLanguageCode? {
        @_silgen_name("$s10Foundation6LocaleV8LanguageV10ComponentsV12languageCodeAC0cF0VSgvg")
        get { Locale(identifier: identifier).languageCode.map(SFLanguageCode.init(identifier:)) }
    }

    public var spotifill_script: SFScript? {
        @_silgen_name("$s10Foundation6LocaleV8LanguageV10ComponentsV6scriptAC6ScriptVSgvg")
        get { Locale(identifier: identifier).scriptCode.map(SFScript.init(identifier:)) }
    }
}

extension SFScript {
    public var spotifill_identifier: String {
        @_silgen_name("$s10Foundation6LocaleV6ScriptV10identifierSSvg")
        get { identifier }
    }
}

extension Locale {
    // static Locale.identifier(_: IdentifierType, from: String) -> String
    @_silgen_name("$s10Foundation6LocaleV10identifier_4fromSSAC14IdentifierTypeO_SStFZ")
    public static func spotifill_identifier(_ type: SFLocaleIdentifierType, from string: String) -> String {
        switch type {
        case .bcp47: return bcp47(string)
        case .icu, .cldr: return string.replacingOccurrences(of: "-", with: "_")
        }
    }
}

extension URL {
    // static URL.temporaryDirectory
    public static var spotifill_temporaryDirectory: URL {
        @_silgen_name("$s10Foundation3URLV18temporaryDirectoryACvgZ")
        get { URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true) }
    }
}

// MARK: - CoreMedia

extension CMTime {
    // CMTime.hash(into:) (CMTime: Hashable is new in the iOS 16 overlay)
    @_silgen_name("$sSo6CMTimea9CoreMediaE4hash4intoys6HasherVz_tF")
    public func spotifill_hash(into hasher: inout Hasher) {
        hasher.combine(value)
        hasher.combine(timescale)
        hasher.combine(flags.rawValue)
        hasher.combine(epoch)
    }
}

// MARK: - UIKit overlay

extension UIApplication {
    // static UIApplication.openNotificationSettingsURLString: iOS 15 can only
    // open the app's own Settings page, which also holds its notification toggle.
    public static var spotifill_openNotificationSettingsURLString: String {
        @_silgen_name("$sSo13UIApplicationC5UIKitE33openNotificationSettingsURLStringSSvgZ")
        get { UIApplication.openSettingsURLString }
    }
}

extension UISheetPresentationController.Detent {
    // static Detent.custom(identifier:resolver:): no custom detents on iOS 15,
    // so fall back to .medium() (custom detents are typically partial-height).
    // The resolver's context parameter is an @objc protocol existential, i.e.
    // one object pointer, so AnyObject has the same layout.
    @_silgen_name("$sSo35UISheetPresentationControllerDetentC5UIKitE6custom10identifier8resolverABSo0abcD10IdentifieraSg_12CoreGraphics7CGFloatVSgSo0abcD17ResolutionContext_pctFZ")
    public static func spotifill_custom(identifier: UISheetPresentationController.Detent.Identifier?,
                                        resolver: @escaping (AnyObject) -> CGFloat?) -> UISheetPresentationController.Detent {
        .medium()
    }
}

extension UIMenu {
    // UIMenu.init(title:subtitle:image:identifier:options:preferredElementSize:children:)
    // preferredElementSize (UIMenu.ElementSize, an NSInteger enum) is iOS 16 only; ignore it.
    // Exported as $sSo6UIMenuC5UIKitE5title8subtitle5image10identifier7options20preferredElementSize8childrenABSS_SSSgSo7UIImageCSgSo0A10IdentifieraSgSo0A7OptionsVSo0aiJ0VSaySo0aI0CGtcfC via src/aliases.txt
    // (@_silgen_name is ignored on initializers).
    public convenience init(spotifill_title title: String, subtitle: String?, image: UIImage?,
                            identifier: UIMenu.Identifier?, options: UIMenu.Options,
                            preferredElementSize: Int, children: [UIMenuElement]) {
        self.init(title: title, subtitle: subtitle, image: image, identifier: identifier,
                  options: options, children: children)
    }
}

extension UIContentView {
    // Default implementation of UIContentView.supports(_:) (iOS 16).
    @_silgen_name("$s5UIKit13UIContentViewPAAE8supportsySbAA0B13Configuration_pF")
    public func spotifill_supports(_ configuration: UIContentConfiguration) -> Bool { true }
}

// MARK: - SwiftUI

extension SFSizingOptions {
    // static UIHostingControllerSizingOptions.preferredContentSize / .intrinsicContentSize
    public static var spotifill_preferredContentSize: SFSizingOptions {
        @_silgen_name("$s7SwiftUI32UIHostingControllerSizingOptionsV20preferredContentSizeACvgZ")
        get { SFSizingOptions(rawValue: 1 << 0) }
    }

    public static var spotifill_intrinsicContentSize: SFSizingOptions {
        @_silgen_name("$s7SwiftUI32UIHostingControllerSizingOptionsV20intrinsicContentSizeACvgZ")
        get { SFSizingOptions(rawValue: 1 << 1) }
    }
}

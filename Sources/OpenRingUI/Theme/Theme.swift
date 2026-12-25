import Foundation
import SwiftUI
import OpenRingCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Canonical OpenRing app version, release tag, and GitHub links.
public enum OpenRingVersion: Sendable {
    public static let appVersion = "1.0.0"
    public static let releaseTag = "v1.0"
    public static let githubRepoURL = URL(string: "https://github.com/AMathur20/OpenRing")!
    public static let githubReleaseURL = URL(string: "https://github.com/AMathur20/OpenRing/releases/tag/v1.0")!
}

/// User-selectable daily step goal preference persisted in `UserDefaults` (DEC-022, v0.7).
public enum DailyStepGoalPreference: Sendable {
    public static let defaultsKey = "org.openring.preferences.dailyStepGoal"
    public static let defaultGoal: Int = 8_000
    public static let presets: [Int] = [4_000, 5_000, 6_000, 7_000, 8_000, 10_000, 12_000, 15_000, 20_000]

    public static var current: Int {
        let stored = UserDefaults.standard.integer(forKey: defaultsKey)
        return stored > 0 ? stored : defaultGoal
    }

    public static func formattedGoal(_ steps: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: steps)) ?? "\(steps)"
    }
}

/// User-configurable age and optional manual Max HR override driving 5-zone workout heart rate bands (`v0.8`).
public enum HeartRateZonePreference: Sendable {
    public static let ageDefaultsKey = "org.openring.preferences.userAgeYears"
    public static let manualMaxHrOverrideDefaultsKey = "org.openring.preferences.maxHeartRateOverrideBpm"
    public static let defaultAge: Int = 30
    public static let validAgeRange: ClosedRange<Int> = 13...100
    public static let validMaxHrRange: ClosedRange<Int> = 120...220

    public static var currentAge: Int {
        let stored = UserDefaults.standard.integer(forKey: ageDefaultsKey)
        guard stored > 0 else { return defaultAge }
        return min(validAgeRange.upperBound, max(validAgeRange.lowerBound, stored))
    }

    public static var manualMaxHeartRateOverride: Int? {
        let stored = UserDefaults.standard.integer(forKey: manualMaxHrOverrideDefaultsKey)
        guard stored > 0 else { return nil }
        return min(validMaxHrRange.upperBound, max(validMaxHrRange.lowerBound, stored))
    }

    public static var tanakaMaxHeartRate: Int {
        SignalProcessor.defaultMaxHeartRate(ageYears: currentAge)
    }

    public static var effectiveMaxHeartRate: Int {
        manualMaxHeartRateOverride ?? tanakaMaxHeartRate
    }
}

/// User-selectable display unit for skin temperature readings and nocturnal deviations (defaults to US °F).
public enum TemperatureUnit: String, CaseIterable, Sendable, Equatable {
    case fahrenheit = "F"
    case celsius = "C"

    public static let defaultsKey = "org.openring.preferences.temperatureUnit"

    public static var current: TemperatureUnit {
        guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
              let unit = TemperatureUnit(rawValue: raw) else {
            return .fahrenheit
        }
        return unit
    }

    public var symbol: String { self == .fahrenheit ? "°F" : "°C" }
    public var displayName: String { self == .fahrenheit ? "°F" : "°C" }
    public var baselineZeroLabel: String { self == .fahrenheit ? "Baseline: 0.00 °F" : "Baseline: 0.00 °C" }

    public func convertAbsolute(_ celsius: Double) -> Double {
        self == .fahrenheit ? (celsius * 9.0 / 5.0) + 32.0 : celsius
    }

    public func convertDelta(_ deltaCelsius: Double) -> Double {
        self == .fahrenheit ? deltaCelsius * 9.0 / 5.0 : deltaCelsius
    }

    public func formatAbsolute(_ celsius: Double) -> String {
        String(format: "%.1f %@", convertAbsolute(celsius), symbol)
    }

    public func formatDelta(_ deltaCelsius: Double) -> String {
        String(format: "%+.2f %@", convertDelta(deltaCelsius), symbol)
    }

    public func formatDistance(meters: Double) -> String {
        let unit: DistanceUnit = self == .fahrenheit ? .miles : .kilometers
        return unit.formatDistance(meters: meters)
    }
}

/// User-selectable display unit for walking/activity distance (defaults to US miles).
public enum DistanceUnit: String, CaseIterable, Sendable, Equatable {
    case miles = "mi"
    case kilometers = "km"

    public static let defaultsKey = "org.openring.preferences.distanceUnit"

    public static var current: DistanceUnit {
        guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
              let unit = DistanceUnit(rawValue: raw) else {
            return .miles
        }
        return unit
    }

    public var symbol: String { rawValue }
    public var displayName: String { rawValue }

    public func formatDistance(meters: Double) -> String {
        let clampedMeters = max(0.0, meters)
        switch self {
        case .miles:
            return String(format: "%.2f mi", clampedMeters / 1609.344)
        case .kilometers:
            return String(format: "%.2f km", clampedMeters / 1000.0)
        }
    }
}

/// Semantic styling tokens, physiological recovery color hierarchy, and adaptive surfaces (DEC-018).
public enum Theme {
    
    // MARK: - Dynamic Surface Colors (System-Adaptive Light/Dark Mode)
    
    public static var background: Color {
        #if canImport(UIKit)
        return Color(uiColor: .systemBackground)
        #elseif canImport(AppKit)
        return Color(nsColor: .windowBackgroundColor)
        #else
        return Color.black
        #endif
    }
    
    public static var secondaryBackground: Color {
        #if canImport(UIKit)
        return Color(uiColor: .secondarySystemBackground)
        #elseif canImport(AppKit)
        return Color(nsColor: .controlBackgroundColor)
        #else
        return Color(white: 0.12)
        #endif
    }
    
    public static var tertiaryBackground: Color {
        #if canImport(UIKit)
        return Color(uiColor: .tertiarySystemBackground)
        #elseif canImport(AppKit)
        return Color(nsColor: .underPageBackgroundColor)
        #else
        return Color(white: 0.18)
        #endif
    }
    
    public static var cardBorder: Color {
        #if canImport(UIKit)
        return Color(uiColor: .separator).opacity(0.3)
        #elseif canImport(AppKit)
        return Color(nsColor: .separatorColor).opacity(0.3)
        #else
        return Color.white.opacity(0.1)
        #endif
    }
    
    // MARK: - Physiological Recovery Palette
    
    /// Optimal autonomic recovery and sleep restoration (Score >= 85)
    public static let optimal = Color(red: 16/255, green: 185/255, blue: 129/255) // Emerald #10B981
    
    /// Nominal physiological readiness and sleep quality (Score 70-84)
    public static let nominal = Color(red: 14/255, green: 165/255, blue: 233/255) // Sky Blue #0EA5E9
    
    /// Moderate physiological strain or mild sleep fragmentation (Score 55-69)
    public static let strain = Color(red: 245/255, green: 158/255, blue: 11/255) // Amber #F59E0B
    
    /// Marked autonomic strain or acute recovery deficit (Score < 55)
    public static let critical = Color(red: 239/255, green: 68/255, blue: 68/255) // Coral #EF4444
    
    // MARK: - Sleep Architecture Stage Palette
    
    /// Deep restorative slow-wave sleep (N3)
    public static let deepSleep = Color(red: 99/255, green: 102/255, blue: 241/255) // Indigo #6366F1
    
    /// REM cognitive and neurological restoration
    public static let remSleep = Color(red: 168/255, green: 85/255, blue: 247/255) // Purple #A855F7
    
    /// Light transitional sleep (N1/N2)
    public static let lightSleep = Color(red: 20/255, green: 184/255, blue: 166/255) // Teal #14B8A6
    
    /// Nocturnal awakenings and latency
    public static let awake = Color(red: 156/255, green: 163/255, blue: 175/255) // Gray #9CA3AF
    
    // MARK: - Score Mapping Helpers
    
    public static func scoreColor(for score: Int) -> Color {
        switch score {
        case 85...100: return optimal
        case 70...84: return nominal
        case 55...69: return strain
        default: return critical
        }
    }
    
    public static func scoreTierTitle(for score: Int) -> String {
        switch score {
        case 85...100: return "Optimal Recovery"
        case 70...84: return "Good Recovery"
        case 55...69: return "Moderate Strain"
        default: return "Critical Recovery"
        }
    }
    
    public static func sleepTierTitle(for score: Int) -> String {
        switch score {
        case 85...100: return "Optimal Sleep"
        case 70...84: return "Good Rest"
        case 55...69: return "Fair Rest"
        default: return "Fragmented Sleep"
        }
    }

    // MARK: - Workout Heart Rate Zone Palette (v0.8)

    public static func hrZoneColor(for zone: HeartRateZone) -> Color {
        switch zone {
        case .zone1: return awake
        case .zone2: return nominal
        case .zone3: return optimal
        case .zone4: return strain
        case .zone5: return critical
        }
    }

    public static func hrZoneColor(forZoneNumber zoneNumber: Int) -> Color {
        HeartRateZone(rawValue: zoneNumber).map { hrZoneColor(for: $0) } ?? awake
    }

    // MARK: - Daytime Stress & Overnight SpO2 Palette (v0.9, DEC-005 Non-Diagnostic)

    public static func daytimeStressColor(for state: DaytimeStressState) -> Color {
        switch state {
        case .restored: return optimal
        case .relaxed: return nominal
        case .engaged: return strain
        case .stressed: return critical
        }
    }

    public static func breathingRegularityColor(for tier: BreathingRegularityTier) -> Color {
        switch tier {
        case .optimal: return optimal
        case .good: return nominal
        case .fair: return strain
        case .variationsNoted: return critical
        }
    }
}


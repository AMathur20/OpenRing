import Foundation
import OpenRingCore

/// Generator of realistic synthetic Oura Ring telemetry streams for headless testing,
/// simulator development, and protocol verification.
public final class MockDataGenerator: Sendable {
    
    /// Default ring uptime base in deciseconds (100,000 seconds) used when generating synthetic streams.
    public static let defaultBaseDeciseconds: UInt32 = 1_000_000
    
    /// Computes the default Unix start timestamp (seconds) for a 7-hour sleep session
    /// ending at today's 07:00 morning wake window (00:00–07:00 in `calendar`).
    public static func defaultNightStartUnixSeconds(
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> UInt32 {
        let wakeDate = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: referenceDate) ?? referenceDate
        let startDate = wakeDate.addingTimeInterval(-7 * 3600)
        return UInt32(max(0, Int64(startDate.timeIntervalSince1970)))
    }
    
    public init() {}
    
    /// Creates a simulated 15-byte random challenge nonce for app-level authentication.
    public func generateAuthChallengeNonce() -> Data {
        var nonce = Data(count: 15)
        for i in 0..<15 {
            nonce[i] = UInt8.random(in: 0...255)
        }
        return nonce
    }
    
    /// Generates a synthetic time-sync anchor packet (Tag 0x42).
    /// Payload layout is 8 bytes: `[4-byte LE ringDeciseconds, 4-byte LE unixSeconds]`.
    public func generateTimeSyncPacket(
        timestampDeciseconds: UInt32 = MockDataGenerator.defaultBaseDeciseconds,
        unixSeconds: UInt32 = UInt32(Date().timeIntervalSince1970)
    ) -> Packet {
        var payload = Data(capacity: 8)
        var leDeciseconds = timestampDeciseconds.littleEndian
        var leUnix = unixSeconds.littleEndian
        withUnsafeBytes(of: &leDeciseconds) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &leUnix) { payload.append(contentsOf: $0) }
        return Packet(tag: 0x42, payload: payload)
    }
    
    /// Generates a synthetic 5-minute HRV history event packet (Tag 0x5D).
    public func generateHrvEventPacket(timestampDeciseconds: UInt32, avgHeartRate: UInt8 = 52, avgRmssd: UInt8 = 65) -> Packet {
        var payload = Data(capacity: 6)
        var leTimestamp = timestampDeciseconds.littleEndian
        withUnsafeBytes(of: &leTimestamp) { payload.append(contentsOf: $0) }
        payload.append(avgHeartRate)
        payload.append(avgRmssd)
        return Packet(tag: 0x5D, payload: payload)
    }
    
    /// Generates a synthetic nocturnal temperature packet (Tag 0x46) with samples in centi-Celsius.
    public func generateTemperatureEventPacket(timestampDeciseconds: UInt32, temperaturesCelsius: [Double] = [33.45, 33.52, 33.60, 33.48]) -> Packet {
        var payload = Data(capacity: 4 + (temperaturesCelsius.count * 2))
        var leTimestamp = timestampDeciseconds.littleEndian
        withUnsafeBytes(of: &leTimestamp) { payload.append(contentsOf: $0) }
        
        for temp in temperaturesCelsius {
            var rawInt16 = Int16(round(temp * 100.0)).littleEndian
            withUnsafeBytes(of: &rawInt16) { payload.append(contentsOf: $0) }
        }
        return Packet(tag: 0x46, payload: payload)
    }
    
    /// Generates a synthetic sleep phase hypnogram packet (Tag 0x4B) containing 2-bit stage codes
    /// packed 4 stages per byte (bits 0..1, 2..3, 4..5, 6..7) matching Oura Gen 3 firmware.
    /// Pass a multiple of 4 stages to avoid trailing 2-bit zero (`.deep`) padding in the final byte.
    public func generateSleepPhasePacket(
        timestampDeciseconds: UInt32,
        stages: [SleepStage] = [.light, .deep, .rem, .awake]
    ) -> Packet {
        var payload = Data(capacity: 4 + (stages.count + 3) / 4)
        var leTimestamp = timestampDeciseconds.littleEndian
        withUnsafeBytes(of: &leTimestamp) { payload.append(contentsOf: $0) }
        
        // Pack 4 stages per byte (2 bits per stage: bits 0..1, 2..3, 4..5, 6..7)
        var currentByte: UInt8 = 0
        var bitOffset = 0
        
        for stage in stages {
            let code: UInt8
            switch stage {
            case .deep: code = 0
            case .light: code = 1
            case .rem: code = 2
            case .awake: code = 3
            case .unknown: code = 1
            }
            currentByte |= (code << bitOffset)
            bitOffset += 2
            
            if bitOffset == 8 {
                payload.append(currentByte)
                currentByte = 0
                bitOffset = 0
            }
        }
        if bitOffset > 0 {
            payload.append(currentByte)
        }
        
        return Packet(tag: 0x4B, payload: payload)
    }
    
    /// Returns a physiologically realistic 7-hour (84 five-minute epochs) sleep hypnogram across
    /// 4 sleep cycles: 5 Awake (25m), 39 Light (195m), 20 Deep (100m, front-loaded), and 20 REM (100m, back-loaded).
    public func generateRealisticNightSleepStages() -> [SleepStage] {
        var stages: [SleepStage] = []
        stages.reserveCapacity(84)
        
        // Cycle 1 (20 epochs = 100 min): onset awake -> light -> deep -> light -> short REM
        stages.append(contentsOf: Array(repeating: .awake, count: 2))
        stages.append(contentsOf: Array(repeating: .light, count: 4))
        stages.append(contentsOf: Array(repeating: .deep, count: 10))
        stages.append(contentsOf: Array(repeating: .light, count: 2))
        stages.append(contentsOf: Array(repeating: .rem, count: 2))
        
        // Cycle 2 (20 epochs = 100 min): light -> deep -> light -> REM
        stages.append(contentsOf: Array(repeating: .light, count: 4))
        stages.append(contentsOf: Array(repeating: .deep, count: 8))
        stages.append(contentsOf: Array(repeating: .light, count: 4))
        stages.append(contentsOf: Array(repeating: .rem, count: 4))
        
        // Cycle 3 (20 epochs = 100 min): brief arousal -> light -> short deep -> light -> longer REM
        stages.append(.awake)
        stages.append(contentsOf: Array(repeating: .light, count: 9))
        stages.append(contentsOf: Array(repeating: .deep, count: 2))
        stages.append(contentsOf: Array(repeating: .light, count: 2))
        stages.append(contentsOf: Array(repeating: .rem, count: 6))
        
        // Cycle 4 (24 epochs = 120 min): light -> extended morning REM -> wake
        stages.append(contentsOf: Array(repeating: .light, count: 14))
        stages.append(contentsOf: Array(repeating: .rem, count: 8))
        stages.append(contentsOf: Array(repeating: .awake, count: 2))
        
        return stages
    }
    
    /// Generates a synthetic overnight SpO2 event packet (Tag `0x6F`) using the real Gen 3 multi-sample layout
    /// `[4B LE ts][headerFlags][per-second SpO2 values 70...100, optional 0xFF pad]`.
    public func generateSpO2EventPacket(
        timestampDeciseconds: UInt32,
        headerFlags: UInt8 = 0x12,
        spo2Values: [UInt8] = [98, 97, 98, 98, 97, 98, 0xFF]
    ) -> Packet {
        var payload = Data(capacity: 5 + spo2Values.count)
        var leTimestamp = timestampDeciseconds.littleEndian
        withUnsafeBytes(of: &leTimestamp) { payload.append(contentsOf: $0) }
        payload.append(headerFlags)
        payload.append(contentsOf: spo2Values)
        return Packet(tag: 0x6F, payload: payload)
    }

    /// Generates a complete synthetic 7-hour night session stream of concatenated packets:
    /// - 1 `0x42` time-sync anchor packet linking `baseTimestamp` deciseconds to `anchorUnixSeconds`
    ///   (defaulting to today's 00:00–07:00 local morning wake window).
    /// - 84 `0x5D` HRV packets (one per 5-minute epoch).
    /// - 84 `0x46` temperature packets (one per 5-minute epoch).
    /// - 21 `0x4B` sleep-phase packets, each packing 4 real 5-minute stages per byte (84 epochs total).
    /// - Optionally (when `includeSpO2 == true`), 14 `0x6F` overnight SpO2 packets (every 30 minutes).
    public func generateFullNightStream(
        baseTimestamp: UInt32 = MockDataGenerator.defaultBaseDeciseconds,
        anchorUnixSeconds: UInt32? = nil,
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        includeSpO2: Bool = false
    ) -> Data {
        var streamData = Data()
        let startUnixSeconds = anchorUnixSeconds ?? Self.defaultNightStartUnixSeconds(
            referenceDate: referenceDate,
            calendar: calendar
        )
        
        // 1. Time sync anchor event (8-byte payload: ring deciseconds + Unix seconds)
        let timeSyncPacket = generateTimeSyncPacket(
            timestampDeciseconds: baseTimestamp,
            unixSeconds: startUnixSeconds
        )
        streamData.append(timeSyncPacket.encode())
        
        // 2. Series of 5-minute intervals across 7 hours (84 intervals)
        let sleepStages = generateRealisticNightSleepStages()
        
        for i in 0..<84 {
            let deciseconds = baseTimestamp + UInt32(i * 3000) // 3000 deciseconds = 300 seconds = 5 min
            
            // HRV (5-minute epoch)
            let hr = UInt8(50 + (i % 8))
            let rmssd = UInt8(68 - (i % 12))
            let hrvPacket = generateHrvEventPacket(timestampDeciseconds: deciseconds, avgHeartRate: hr, avgRmssd: rmssd)
            streamData.append(hrvPacket.encode())
            
            // Temperature (5-minute epoch)
            let tempDeviation = 33.2 + (Double(i % 5) * 0.1)
            let tempPacket = generateTemperatureEventPacket(timestampDeciseconds: deciseconds, temperaturesCelsius: [tempDeviation])
            streamData.append(tempPacket.encode())
            
            // Sleep stages: emit one 4-stage-per-byte packet every 4 epochs (21 packets x 4 = 84 epochs)
            if i % 4 == 0 {
                let slice = Array(sleepStages[i..<min(i + 4, sleepStages.count)])
                let sleepPacket = generateSleepPhasePacket(timestampDeciseconds: deciseconds, stages: slice)
                streamData.append(sleepPacket.encode())
            }

            // Overnight SpO2: when enabled, emit one multi-sample 0x6F packet every 6 epochs (30 min -> 14 packets)
            if includeSpO2 && i % 6 == 0 {
                let basePct: UInt8 = (i == 36) ? 95 : (i % 12 == 0 ? 98 : 97)
                let values: [UInt8] = [basePct, min(100, basePct + 1), basePct, max(94, basePct - 1), basePct, 0xFF]
                let spo2Packet = generateSpO2EventPacket(timestampDeciseconds: deciseconds &+ 5, headerFlags: 0x12, spo2Values: values)
                streamData.append(spo2Packet.encode())
            }
        }
        
        return streamData
    }

    /// Generates a synthetic Gen 3 Exercise HR spectral trace packet (Tag `0x73`).
    public func generateEhrTracePacket(
        timestampDeciseconds: UInt32,
        sequence: UInt8,
        channel: EhrTraceChannel = .ppg,
        peaks: [EhrSpectralPeak]
    ) -> Packet {
        var payload = Data(capacity: 6 + peaks.count * 3)
        var leTs = timestampDeciseconds.littleEndian
        withUnsafeBytes(of: &leTs) { payload.append(contentsOf: $0) }
        payload.append(sequence)
        payload.append(channel.rawValue)
        for peak in peaks {
            payload.append(peak.bpmStart)
            payload.append(peak.bpmEnd)
            payload.append(peak.amplitude)
        }
        return Packet(tag: 0x73, payload: payload)
    }

    /// Generates a realistic Gen 3 Exercise HR `0x73` PPG trace pair (plus optional ACM cadence packet)
    /// centered on `targetBpm` for live workout micro-poll simulation.
    public func generateWorkoutEhrTracePair(
        timestampDeciseconds: UInt32,
        baseSequence: UInt8,
        targetBpm: UInt8,
        includeMotionArtifact: Bool = false
    ) -> [Packet] {
        let clampedBpm = min(200, max(45, targetBpm))
        let harmonicBpm = UInt8(min(220, Int(clampedBpm) * 2))
        let lowNoise = UInt8(max(45, Int(clampedBpm) - 22))
        let ppg1 = generateEhrTracePacket(
            timestampDeciseconds: timestampDeciseconds,
            sequence: baseSequence,
            channel: .ppg,
            peaks: [
                EhrSpectralPeak(bpmStart: clampedBpm, bpmEnd: clampedBpm, amplitude: 14),
                EhrSpectralPeak(bpmStart: harmonicBpm, bpmEnd: harmonicBpm, amplitude: 4),
                EhrSpectralPeak(bpmStart: lowNoise, bpmEnd: lowNoise, amplitude: 3),
                EhrSpectralPeak(bpmStart: min(210, clampedBpm &+ 18), bpmEnd: min(210, clampedBpm &+ 18), amplitude: 1)
            ]
        )
        let ppg2 = generateEhrTracePacket(
            timestampDeciseconds: timestampDeciseconds &+ 1,
            sequence: baseSequence &+ 1,
            channel: .ppg,
            peaks: [
                EhrSpectralPeak(bpmStart: min(220, clampedBpm &+ 35), bpmEnd: min(220, clampedBpm &+ 35), amplitude: 0)
            ]
        )
        if includeMotionArtifact {
            let acm = generateEhrTracePacket(
                timestampDeciseconds: timestampDeciseconds &+ 2,
                sequence: baseSequence &+ 2,
                channel: .accelerometer,
                peaks: [
                    EhrSpectralPeak(bpmStart: lowNoise, bpmEnd: lowNoise, amplitude: 55)
                ]
            )
            return [ppg1, ppg2, acm]
        }
        return [ppg1, ppg2]
    }
}

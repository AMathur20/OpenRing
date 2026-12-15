import Foundation
import OpenRingCore
import OpenRingMock

// Disable stdout buffering so live BLE connection logs flush immediately in terminals & Xcode.
setbuf(stdout, nil)

let mock = OuraRingMock()

print("=================================================================")
print("   OpenRing Virtual BLE Peripheral & Telemetry Harness (Gen 3)   ")
print("=================================================================")
print("Device Name:    Oura Ring Gen3 Mock")
print("Active AES Key: \(mock.activeAuthKeyHex)")
print("GATT Service:   \(GATTConstants.serviceUUID)")
print("Write Char:     \(GATTConstants.writeUUID)")
print("Notify Char:    \(GATTConstants.notifyUUID)")
print("-----------------------------------------------------------------")
print("Supported Opcodes:")
print("  - 0x2F / 0x2B & 0x2D : AES-128-ECB-PKCS#7 Challenge-Response Auth")
print("  - 0x24               : Factory Key Provisioning (updates active key)")
print("  - 0x12               : Host Wall-Clock & Timezone Sync (ACK)")
print("  - 0x0C               : Battery Status (\(OuraRingMock.defaultBatteryPercent)%)")
print("  - 0x08               : Firmware Version (\(OuraRingMock.defaultFirmwareVersion.map(String.init).joined(separator: ".")))")
print("  - 0x10               : MTU-Chunked History Sync (requires auth)")
print("-----------------------------------------------------------------")
print("How to Test:")
print("  1. Pre-Paired Key Flow: Enter key '\(mock.activeAuthKeyHex)'")
print("     in OpenRing Settings -> Import Key, then Scan & Connect.")
print("  2. Factory Provisioning Flow: Connect and send Packet 0x24 with a")
print("     new 16-byte key; the newly provisioned key hex will be logged.")
print("  3. Live BLE state, MTU negotiation, auth, and chunked sync logs")
print("     appear below. Press Ctrl+C to stop.")
print("=================================================================")

mock.start()

RunLoop.main.run()

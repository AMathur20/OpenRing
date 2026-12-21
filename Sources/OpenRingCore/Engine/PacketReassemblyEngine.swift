import Foundation

/// Swift 6 isolated actor responsible for deframing, reassembling, and buffering
/// incoming BLE chunks from the Oura Ring with bounded buffer protection and desync recovery.
public actor PacketReassemblyEngine {
    public let maxBufferBytes: Int
    private let logger: DiagnosticLogger

    private var buffer = Data()
    private var totalBytesIngested: Int = 0
    private var totalPacketsExtracted: Int = 0
    private var totalEventsExtracted: Int = 0
    public private(set) var desyncDropCount: Int = 0
    
    public init(maxBufferBytes: Int = 4096, logger: DiagnosticLogger = .shared) {
        self.maxBufferBytes = max(16, maxBufferBytes)
        self.logger = logger
    }
    
    /// Ingests a new raw data chunk from a CoreBluetooth notification and extracts all complete packets.
    /// Enforces `maxBufferBytes` and recovers cleanly from impossible TLV headers or stream desyncs.
    public func ingestChunk(_ chunk: Data) -> [Packet] {
        buffer.append(chunk)
        totalBytesIngested += chunk.count
        
        var extractedPackets: [Packet] = []
        var droppedBytesThisCall = 0
        
        // Pass 1: Extract valid packets and skip obviously impossible headers (tag == 0x00 or frame > maxBufferBytes).
        extractPackets(into: &extractedPackets, droppedBytes: &droppedBytesThisCall)
        
        // Pass 2: Enforce hard maxBufferBytes cap on any remaining unparsed bytes while attempting resync.
        while buffer.count > maxBufferBytes {
            buffer.removeFirst()
            droppedBytesThisCall += 1
            desyncDropCount += 1
            extractPackets(into: &extractedPackets, droppedBytes: &droppedBytesThisCall)
        }
        
        if droppedBytesThisCall > 0 {
            logger.logAsync(
                .ble,
                level: .warning,
                "PacketReassemblyEngine desync recovery dropped \(droppedBytesThisCall) byte(s) (totalDrops=\(desyncDropCount), bufferCount=\(buffer.count)/\(maxBufferBytes))"
            )
        }
        
        return extractedPackets
    }
    
    private func extractPackets(into extractedPackets: inout [Packet], droppedBytes: inout Int) {
        var index = buffer.startIndex
        
        while index + 2 <= buffer.endIndex {
            let tag = buffer[index]
            let declaredLen = Int(buffer[index + 1])
            let frameLength = 2 + declaredLen
            
            // Tag 0x00 is never a valid Oura frame tag, and a frame larger than maxBufferBytes can never fit.
            if tag == 0x00 || frameLength > maxBufferBytes {
                index += 1
                droppedBytes += 1
                desyncDropCount += 1
                continue
            }
            
            let payloadStart = index + 2
            let frameEnd = payloadStart + declaredLen
            
            // Check if the full declared frame has arrived
            guard frameEnd <= buffer.endIndex else {
                // Incomplete frame, wait for additional chunks
                break
            }
            
            let payload = buffer.subdata(in: payloadStart..<frameEnd)
            let packet = Packet(tag: tag, payload: payload)
            extractedPackets.append(packet)
            totalPacketsExtracted += 1
            
            index = frameEnd
        }
        
        // Remove processed/skipped bytes from buffer
        if index > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<index)
        }
    }
    
    /// Ingests a raw chunk and directly returns all parsed history events.
    public func ingestAndExtractEvents(_ chunk: Data) -> [RingEvent] {
        let packets = ingestChunk(chunk)
        let events = packets.compactMap { packet -> RingEvent? in
            guard packet.isHistoryEvent else { return nil }
            return RingEvent.from(packet: packet)
        }
        totalEventsExtracted += events.count
        return events
    }
    
    /// Clears any unparsed remnants in the reassembly buffer (e.g. on disconnection).
    public func reset() {
        buffer.removeAll()
    }
    
    /// Returns current buffer metrics for diagnostics and testing.
    public func metrics() -> (bufferCount: Int, bytesIngested: Int, packetsExtracted: Int, eventsExtracted: Int) {
        return (buffer.count, totalBytesIngested, totalPacketsExtracted, totalEventsExtracted)
    }
}


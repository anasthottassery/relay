public enum RelayMediaEvent: String, Sendable {
    case datagramsReceived, invalidDatagrams, expiredReassemblies
    case latePackets, duplicatePackets, concealedPackets, resynchronizations
    case senderDroppedPackets, skippedDeadlines
    case renderedFrames, renderSilenceFrames
    case timestampedDatagrams, datagramsWithoutReceiveTimestamp
    case intentionallyPausedPackets
}

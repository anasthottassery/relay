public enum RelayMediaEvent: String, Sendable {
    case datagramsReceived, invalidDatagrams, expiredReassemblies
    case copiedChannelPackets, copiedSilentPackets, distinctStereoPackets
    case latePackets, duplicatePackets, concealedPackets, resynchronizations
    case senderDroppedPackets, skippedDeadlines, invalidMediaPayload
    case playoutTargetAdjustments, playoutAddedDelayPackets
    case renderedFrames, renderSilenceFrames
    case lateRepairSubmissions, repairedWholePackets, repairedPartialPackets
    case repairedTailPackets, repairedTailFrames
    case continuationSlotsQueued, fadeSlotsQueued
    case timestampedDatagrams, datagramsWithoutReceiveTimestamp
    case intentionallyPausedPackets
    case mediaGrantsReceived, mediaGrantSendFailures, senderWithoutFreshGrant
    case acceleratedMediaGrants
    case staleMediaFragments, staleMediaOutputs
    case expiryRescueAttempts, expiryRescueFreshOutputs, expiryRescueEscalations
    case backlogRecoveries, backlogProbeReplies, backlogProbesSent, earlyVideoProbeReplies
    case catchUpPackets
}

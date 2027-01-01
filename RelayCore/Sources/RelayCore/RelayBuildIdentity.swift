/// Identifies this scratch implementation in device reports and diagnostics.
/// This is an implementation label, not a Git revision or a release version.
public enum RelayBuildIdentity {
    #if os(iOS) && DEBUG
    public static let current = "video-session-observation-v1"
    #elseif os(iOS)
    public static let current = "video-repair-reserve"
    #elseif DEBUG
    public static let current = "video-grant-delivery-v1"
    #else
    public static let current = "video-receive-schedule-v1"
    #endif
}

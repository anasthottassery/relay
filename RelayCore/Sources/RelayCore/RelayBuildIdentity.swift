/// Identifies this scratch implementation in device reports and diagnostics.
/// This is an implementation label, not a Git revision or a release version.
public enum RelayBuildIdentity {
    #if DEBUG
    public static let current = "video-packet-journey-v1"
    #else
    public static let current = "video-receive-schedule-v1"
    #endif
}

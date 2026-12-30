import Foundation

public enum TrackSummary {
    public static func format(count: Int, totalDurationMs: Int) -> String {
        guard count > 0 else { return "" }
        let songLabel = count == 1 ? "1 song" : "\(count) songs"
        guard totalDurationMs > 0 else { return songLabel }
        let totalMinutes = totalDurationMs / 60_000
        if totalMinutes < 1 {
            return "\(songLabel) · <1 min"
        }
        if totalMinutes < 60 {
            return "\(songLabel) · \(totalMinutes) min"
        }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if minutes == 0 {
            return "\(songLabel) · \(hours) hr"
        }
        return "\(songLabel) · \(hours) hr \(minutes) min"
    }
}

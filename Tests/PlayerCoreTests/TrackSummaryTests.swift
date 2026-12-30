import Testing
import PlayerCore

@Suite struct TrackSummaryFormatting {
    @Test func emptyAndNonPositiveCountReturnsEmptyString() {
        #expect(TrackSummary.format(count: 0, totalDurationMs: 0) == "")
        #expect(TrackSummary.format(count: 0, totalDurationMs: 180_000) == "")
        #expect(TrackSummary.format(count: -2, totalDurationMs: 180_000) == "")
    }

    @Test func zeroOrNegativeDurationOmitsDuration() {
        #expect(TrackSummary.format(count: 1, totalDurationMs: 0) == "1 song")
        #expect(TrackSummary.format(count: 4, totalDurationMs: 0) == "4 songs")
        #expect(TrackSummary.format(count: 2, totalDurationMs: -1_000) == "2 songs")
    }

    @Test func subMinuteDurationShowsLessThanOneMinute() {
        #expect(TrackSummary.format(count: 1, totalDurationMs: 1_000) == "1 song · <1 min")
        #expect(TrackSummary.format(count: 2, totalDurationMs: 59_999) == "2 songs · <1 min")
    }

    @Test func minutesOnlyFormatsSingularAndPluralCounts() {
        #expect(TrackSummary.format(count: 1, totalDurationMs: 60_000) == "1 song · 1 min")
        #expect(TrackSummary.format(count: 12, totalDurationMs: 42 * 60_000 + 30_000) == "12 songs · 42 min")
        #expect(TrackSummary.format(count: 15, totalDurationMs: 59 * 60_000 + 59_999) == "15 songs · 59 min")
    }

    @Test func exactHoursOmitsZeroMinutes() {
        #expect(TrackSummary.format(count: 18, totalDurationMs: 60 * 60_000) == "18 songs · 1 hr")
        #expect(TrackSummary.format(count: 40, totalDurationMs: 120 * 60_000 + 45_000) == "40 songs · 2 hr")
    }

    @Test func hoursAndMinutesFormatsBothUnits() {
        #expect(TrackSummary.format(count: 25, totalDurationMs: (60 + 1) * 60_000) == "25 songs · 1 hr 1 min")
        #expect(TrackSummary.format(count: 64, totalDurationMs: (180 + 27) * 60_000) == "64 songs · 3 hr 27 min")
    }
}

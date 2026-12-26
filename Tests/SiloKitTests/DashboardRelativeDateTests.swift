import Foundation
import Testing
@testable import SiloKit

@MainActor
struct DashboardRelativeDateTests {
    /// A play date stamped a moment after the view's clock reads "now" reads as "now", never as "in 0 seconds".
    @Test func futurePlayDateReadsAsNow() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        #expect(DashboardView.relative(now.addingTimeInterval(0.4), now: now) == DashboardView.relative(now, now: now))
    }
}

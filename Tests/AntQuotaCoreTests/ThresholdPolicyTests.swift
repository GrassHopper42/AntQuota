import Testing

@testable import AntQuotaCore

@Suite("ThresholdPolicy")
struct ThresholdPolicyTests {
    @Test("defaults are warning 70 and critical 90")
    func defaults() {
        #expect(ThresholdPolicy.defaults.warning == 0.70)
        #expect(ThresholdPolicy.defaults.critical == 0.90)
    }

    @Test("threshold values must be inside 0...1")
    func rejectsOutOfRangeValues() {
        #expect(throws: ThresholdPolicyError.valueOutOfRange) {
            _ = try ThresholdPolicy(warning: -0.1, critical: 0.9)
        }
        #expect(throws: ThresholdPolicyError.valueOutOfRange) {
            _ = try ThresholdPolicy(warning: 0.7, critical: 1.1)
        }
    }

    @Test("warning threshold must be below critical")
    func rejectsInvalidOrder() {
        #expect(throws: ThresholdPolicyError.warningMustBeBelowCritical) {
            _ = try ThresholdPolicy(warning: 0.9, critical: 0.9)
        }
        #expect(throws: ThresholdPolicyError.warningMustBeBelowCritical) {
            _ = try ThresholdPolicy(warning: 0.95, critical: 0.9)
        }
    }
}

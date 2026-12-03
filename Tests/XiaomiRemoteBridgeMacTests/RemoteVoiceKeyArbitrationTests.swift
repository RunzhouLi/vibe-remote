import Testing
@testable import XiaomiRemoteBridgeMac

@Suite("RC003 device lifecycle")
struct RemoteDeviceLifecycleTests {
    @Test func openPipelineIsAHealthyWatcherWithNoDevice() {
        var lifecycle = RemoteDeviceLifecycle()
        #expect(!lifecycle.pipelineReady)
        lifecycle.openPipeline()
        #expect(lifecycle.pipelineReady)
        #expect(!lifecycle.devicePresent)
        #expect(lifecycle.activeGeneration == nil)
    }

    @Test func matchWhilePipelineClosedIsIgnored() {
        var lifecycle = RemoteDeviceLifecycle()
        #expect(lifecycle.matched(openSucceeded: true) == .ignored)
        #expect(!lifecycle.devicePresent)
    }

    @Test func matchOpenFailureIsUnreadableAndNeverPresent() {
        var lifecycle = RemoteDeviceLifecycle()
        lifecycle.openPipeline()
        #expect(lifecycle.matched(openSucceeded: false) == .unreadable)
        #expect(!lifecycle.devicePresent)
        #expect(lifecycle.pipelineReady)
    }

    @Test func removalInvalidatesGenerationThenReconnectMintsANewOne() {
        var lifecycle = RemoteDeviceLifecycle()
        lifecycle.openPipeline()
        guard case let .present(gen1) = lifecycle.matched(openSucceeded: true) else {
            Issue.record("first match should yield a generation")
            return
        }
        #expect(lifecycle.accepts(generation: gen1))
        #expect(lifecycle.removed() == gen1)
        #expect(!lifecycle.devicePresent)
        #expect(!lifecycle.accepts(generation: gen1))       // stale report dropped
        #expect(lifecycle.removed() == nil)                 // idempotent removal
        guard case let .present(gen2) = lifecycle.matched(openSucceeded: true) else {
            Issue.record("reconnect should yield a fresh generation")
            return
        }
        #expect(gen2 != gen1)
        #expect(lifecycle.accepts(generation: gen2))
        #expect(!lifecycle.accepts(generation: gen1))       // superseded generation stays rejected
    }

    @Test func removalBalancesTheHeldKeyAndDropsTheStaleReport() {
        var lifecycle = RemoteDeviceLifecycle()
        lifecycle.openPipeline()
        guard case let .present(gen) = lifecycle.matched(openSucceeded: true) else {
            Issue.record("match should yield a generation")
            return
        }
        var tracker = RemoteVoiceKeyTracker()
        let usages = Set([RemoteVoiceFunctionMappingPolicy.remoteVoiceKeyUsage])
        #expect(lifecycle.accepts(generation: gen))
        #expect(tracker.update(usages: usages) == .down)    // key down while present
        #expect(lifecycle.removed() == gen)                 // invalidate FIRST
        #expect(tracker.release() == .up)                   // THEN balance the held key
        #expect(!lifecycle.accepts(generation: gen))        // late report is rejected, never re-arms
    }

    @Test func secondMatchWhilePresentIsIgnored() {
        var lifecycle = RemoteDeviceLifecycle()
        lifecycle.openPipeline()
        guard case let .present(gen1) = lifecycle.matched(openSucceeded: true) else {
            Issue.record("initial adopt should yield a generation")
            return
        }
        #expect(lifecycle.matched(openSucceeded: true) == .ignored)
        #expect(lifecycle.accepts(generation: gen1))
    }

    @Test func closingThePipelineDropsDeviceAndGeneration() {
        var lifecycle = RemoteDeviceLifecycle()
        lifecycle.openPipeline()
        guard case let .present(gen) = lifecycle.matched(openSucceeded: true) else {
            Issue.record("adopt should yield a generation")
            return
        }
        lifecycle.closePipeline()
        #expect(!lifecycle.pipelineReady)
        #expect(!lifecycle.devicePresent)
        #expect(!lifecycle.accepts(generation: gen))
    }
}


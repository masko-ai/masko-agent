@testable import masko

extension MascotInputArbiter {
    /// Tests that only watch published inputs build the real delivery
    /// channel around a recorder instead of wiring one by hand.
    convenience init(
        publish: @escaping (MascotInput) -> Void,
        expiryScheduler: @escaping ExpiryScheduler = MascotInputArbiter.defaultExpiryScheduler
    ) {
        self.init(
            resolvedInputSink: MascotInputChannel(publish: publish),
            expiryScheduler: expiryScheduler
        )
    }
}

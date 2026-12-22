#if PISTACHIO_APP_STORE
import Foundation
import StoreKit
import os

/// Whether this Mac has Latchkey Pro: the one resolver, read by the broker and the Settings screen. The answer is
/// `Transaction.currentEntitlements` for `productID`, accepting only transactions StoreKit reports as verified (Apple's
/// signature, checked here; cached by StoreKit, so it works offline after the first sync). Anything else, including a
/// failed lookup, means not Pro, and nothing in here throws into a caller. Compiled only into the App Store build.
@MainActor
final class ProEntitlement: ObservableObject {
    static let productID = "io.snackstud.latchkey.pro"
    static let shared = ProEntitlement()
    /// Whether the store build offers Pro. Off until Pro has features of its own: App Review requires an in-app
    /// purchase to unlock something that works (guidelines 2.1, 3.1.1), and everything shipped so far is free. While
    /// off, nothing calls StoreKit and Settings shows no Membership section.
    nonisolated static let onSale = false

    /// Read from any thread by the broker.
    private let flag = OSAllocatedUnfairLock(initialState: false)
    nonisolated func current() -> Bool { flag.withLock { $0 } }

    @Published private(set) var hasResolved = false
    @Published private(set) var isPro = false
    @Published private(set) var purchaseDate: Date?
    @Published private(set) var product: Product?
    @Published private(set) var busy = false
    /// Why the last purchase, restore or price lookup didn't finish; nil when nothing needs saying.
    @Published private(set) var message: String?
    private var updates: Task<Void, Never>?

    private init() {}

    /// Starts listening for refunds and purchases made elsewhere, then reads the current state and the price.
    func start() {
        guard updates == nil else { return }
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }
                if case .verified(let transaction) = result { await transaction.finish() }
                await self.refresh()
            }
        }
        Task { await reload() }
    }

    func refresh() async {
        var date: Date?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  transaction.productID == Self.productID, transaction.productType == .nonConsumable,
                  transaction.revocationDate == nil else { continue }
            date = transaction.purchaseDate
        }
        let entitled = date != nil
        flag.withLock { $0 = entitled }
        isPro = entitled
        purchaseDate = date
        hasResolved = true
    }

    func loadProduct() async {
        do {
            product = try await Product.products(for: [Self.productID]).first { $0.type == .nonConsumable }
            message = product == nil ? "Pistachio Pro isn't available from the App Store right now." : nil
        } catch {
            product = nil
            message = "The App Store price couldn't be loaded: \(error.localizedDescription)"
        }
    }

    func reload() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        await refresh()
        await loadProduct()
    }

    func buy() async {
        guard !busy, hasResolved, !isPro, let product else { return }
        busy = true
        defer { busy = false }
        do {
            switch try await product.purchase() {
            case .success(let result):
                if case .verified(let transaction) = result {
                    await transaction.finish()
                    message = nil
                } else {
                    message = "The App Store couldn't verify this purchase."
                }
            case .pending: message = "The purchase is waiting for approval."
            case .userCancelled: message = nil
            @unknown default: message = "The purchase didn't complete."
            }
        } catch {
            message = "The purchase didn't complete: \(error.localizedDescription)"
        }
        await refresh()
    }

    func restore() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await AppStore.sync()
            message = nil
        } catch {
            message = "Purchases couldn't be restored: \(error.localizedDescription)"
        }
        await refresh()
        if message == nil { message = isPro ? "Purchases restored." : "No Pro purchase was found for this Apple Account." }
    }
}
#endif

import Foundation
import StoreKit

@MainActor
public final class InAppPurchasesImpl: InAppPurchasesSpec {
    private var updatesTask: Task<Void, Never>?
    private var disposed = false
    private var emittedTransactionIDs = Set<String>()
    private var emittedTransactionOrder: [String] = []
    private var pendingPurchaseUpdates: [StoreTransaction] = []

    public var onPurchaseUpdated: ((StoreTransaction) -> Void)? {
        didSet {
            guard let handler = onPurchaseUpdated, !pendingPurchaseUpdates.isEmpty else { return }
            let pending = pendingPurchaseUpdates
            pendingPurchaseUpdates.removeAll(keepingCapacity: true)
            pending.forEach(handler)
        }
    }

    public required init() {
        updatesTask = Task { [weak self] in
            // StoreKit does not replay every transaction that was already
            // unfinished when this process started through Transaction.updates.
            // Drain that finite sequence first so the app can verify, deliver,
            // and finish transactions after relaunch (notably consumables).
            for await result in Transaction.unfinished {
                guard !Task.isCancelled, let self, !self.disposed else { return }
                guard case .verified(let transaction) = result else { continue }
                self.emitPurchaseUpdate(self.value(for: transaction, jws: result.jwsRepresentation))
            }

            for await result in Transaction.updates {
                guard !Task.isCancelled, let self, !self.disposed else { return }
                guard case .verified(let transaction) = result else { continue }
                self.emitPurchaseUpdate(self.value(for: transaction, jws: result.jwsRepresentation))
            }
        }
    }

    public func products(_ productIDs: [String]) async throws(InAppPurchaseError) -> [StoreProduct] {
        guard !disposed else { throw .billingUnavailable }
        guard productIDs.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw .invalidProductIdentifier(productID: "")
        }
        do {
            var seen = Set<String>()
            let uniqueIDs = productIDs.filter { seen.insert($0).inserted }
            let storeProducts = try await Product.products(for: uniqueIDs)
            var result: [StoreProduct] = []
            result.reserveCapacity(storeProducts.count)
            for product in storeProducts {
                var offers: [ProductOffer] = []
                if let subscription = product.subscription {
                    let introEligible = await subscription.isEligibleForIntroOffer
                    if introEligible, let intro = subscription.introductoryOffer {
                        offers.append(
                            ProductOffer(
                                id: "intro",
                                pricingPhases: [
                                    PricingPhase(
                                        displayPrice: intro.displayPrice,
                                        billingPeriod: Self.iso8601Period(intro.period),
                                        billingCycleCount: Int32(intro.periodCount),
                                        priceAmountMicros: Self.micros(intro.price)
                                    )
                                ]
                            )
                        )
                    }
                    offers.append(
                        ProductOffer(
                            id: "base",
                            pricingPhases: [
                                PricingPhase(
                                    displayPrice: product.displayPrice,
                                    billingPeriod: Self.iso8601Period(subscription.subscriptionPeriod),
                                    billingCycleCount: 1,
                                    priceAmountMicros: Self.micros(product.price)
                                )
                            ]
                        )
                    )
                }
                result.append(
                    StoreProduct(
                        id: product.id,
                        title: product.displayName,
                        description: product.description,
                        displayPrice: product.displayPrice,
                        kind: kind(for: product.type),
                        offers: offers
                    )
                )
            }
            return result
        } catch {
            throw .storeError(message: error.localizedDescription)
        }
    }

    public func purchase(_ productID: String, _ offerID: String?) async throws(InAppPurchaseError) -> PurchaseResult {
        try await purchaseWithAccount(productID, offerID, nil)
    }

    public func purchaseWithAccount(_ productID: String, _ offerID: String?, _ accountID: String?) async throws(InAppPurchaseError) -> PurchaseResult {
        guard !disposed else { throw .billingUnavailable }
        guard !productID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw .invalidProductIdentifier(productID: productID)
        }
        if let offerID, offerID != "base", offerID != "intro" {
            throw .offerNotFound(offerID: offerID)
        }

        do {
            guard let product = try await Product.products(for: [productID]).first else {
                throw InAppPurchaseError.productNotFound(productID: productID)
            }
            var options = Set<Product.PurchaseOption>()
            if let accountID, !accountID.isEmpty, let token = UUID(uuidString: accountID) {
                options.insert(.appAccountToken(token))
            }

            switch try await product.purchase(options: options) {
            case .success(let verification):
                guard case .verified(let transaction) = verification else {
                    throw InAppPurchaseError.verificationFailed
                }
                let value = value(for: transaction, jws: verification.jwsRepresentation)
                emitPurchaseUpdate(value)
                return PurchaseResult(
                    status: .purchased,
                    transaction: value
                )
            case .pending:
                return PurchaseResult(status: .pending, transaction: nil)
            case .userCancelled:
                return PurchaseResult(status: .cancelled, transaction: nil)
            @unknown default:
                throw InAppPurchaseError.storeError(message: "StoreKit returned an unknown purchase result")
            }
        } catch let error as InAppPurchaseError {
            throw error
        } catch {
            throw .storeError(message: error.localizedDescription)
        }
    }

    public func ownedPurchases() async throws(InAppPurchaseError) -> [StoreTransaction] {
        guard !disposed else { throw .billingUnavailable }
        var transactions: [StoreTransaction] = []
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            transactions.append(value(for: transaction, jws: result.jwsRepresentation))
        }
        return transactions
    }

    public func restorePurchases() async throws(InAppPurchaseError) -> [StoreTransaction] {
        guard !disposed else { throw .billingUnavailable }
        do {
            try await AppStore.sync()
            return try await ownedPurchases()
        } catch let error as InAppPurchaseError {
            throw error
        } catch {
            throw .storeError(message: error.localizedDescription)
        }
    }

    public func complete(_ transactionID: String, _ consumable: Bool) async throws(InAppPurchaseError) {
        guard !disposed else { throw .billingUnavailable }
        guard let id = UInt64(transactionID) else {
            throw .transactionNotFound(transactionID: transactionID)
        }
        _ = consumable // StoreKit finishes both consumable and non-consumable transactions.

        for await result in Transaction.unfinished {
            guard case .verified(let transaction) = result, transaction.id == id else { continue }
            await transaction.finish()
            return
        }
        throw .transactionNotFound(transactionID: transactionID)
    }

    public func dispose() {
        guard !disposed else { return }
        disposed = true
        updatesTask?.cancel()
        updatesTask = nil
        pendingPurchaseUpdates.removeAll(keepingCapacity: false)
        onPurchaseUpdated = nil
    }

    private func kind(for type: Product.ProductType) -> ProductKind {
        switch type {
        case .consumable, .nonConsumable:
            return .oneTime
        case .autoRenewable, .nonRenewable:
            return .subscription
        default:
            return .oneTime
        }
    }

    private func value(for transaction: Transaction, jws: String) -> StoreTransaction {
        StoreTransaction(
            id: String(transaction.id),
            productIDs: [transaction.productID],
            status: .purchased,
            purchasedAtMillis: Int64(transaction.purchaseDate.timeIntervalSince1970 * 1_000),
            expiresAtMillis: transaction.expirationDate.map { Int64($0.timeIntervalSince1970 * 1_000) },
            quantity: Int32(transaction.purchasedQuantity),
            verificationPayload: jws
        )
    }

    private static func micros(_ decimal: Decimal) -> Int64 {
        NSDecimalNumber(decimal: decimal).multiplying(byPowerOf10: 6).int64Value
    }

    private static func iso8601Period(_ period: Product.SubscriptionPeriod) -> String {
        switch period.unit {
        case .day: return "P\(period.value)D"
        case .week: return "P\(period.value)W"
        case .month: return "P\(period.value)M"
        case .year: return "P\(period.value)Y"
        @unknown default: return "P\(period.value)D"
        }
    }

    private func emitPurchaseUpdate(_ transaction: StoreTransaction) {
        guard emittedTransactionIDs.insert(transaction.id).inserted else { return }
        emittedTransactionOrder.append(transaction.id)
        if emittedTransactionOrder.count > 128 {
            emittedTransactionIDs.remove(emittedTransactionOrder.removeFirst())
        }
        if let onPurchaseUpdated {
            onPurchaseUpdated(transaction)
        } else {
            pendingPurchaseUpdates.append(transaction)
        }
    }
}

import Combine
import Foundation
import StoreKit

@MainActor
final class Purchases: ObservableObject {
    static let productID = "com.hgsldswk.voicechanger.pro"
    @Published private(set) var entitlement = Entitlement()
    @Published private(set) var product: Product?
    @Published private(set) var busy = false
    @Published private(set) var loading = false
    @Published var notice: String?
    private var listener: Task<Void, Never>?
    private var revision = 0

    var hasPro: Bool { entitlement.hasPro || Launch.seedPro }
    var price: String? { Launch.screenshots ? L.t("purchase.fixturePrice") : product?.displayPrice }

    func start() async {
        guard !Launch.seed, !Launch.freePeriod, listener == nil else { return }
        listener = Task { [weak self] in
            for await result in StoreKit.Transaction.updates {
                guard let self, !Task.isCancelled else { return }
                if case .verified(let transaction) = result { await self.apply(transaction) }
            }
        }
        await refresh()
    }

    func refresh() async {
        guard !Launch.seed, !Launch.freePeriod else { return }
        revision += 1
        let stamp = revision
        var unlocked = false
        for await result in StoreKit.Transaction.currentEntitlements {
            if case .verified(let transaction) = result,
               transaction.productID == Self.productID, transaction.productType == .nonConsumable,
               transaction.revocationDate == nil, !transaction.isUpgraded {
                unlocked = true
            }
        }
        if stamp == revision { entitlement.purchasedPro = unlocked }
    }

    func load() async {
        guard !Launch.seed, product == nil, !loading, !busy else { return }
        loading = true
        defer { loading = false }
        notice = nil
        do {
            product = try await Product.products(for: [Self.productID]).first { $0.type == .nonConsumable && $0.id == Self.productID }
            if product == nil { notice = L.t("purchase.catalog") }
        } catch { notice = L.t("purchase.catalog") }
    }

    func buy() async {
        guard let product, !busy else { return }
        busy = true
        defer { busy = false }
        notice = nil
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)): await apply(transaction)
            case .success(.unverified): notice = L.t("purchase.verify")
            case .pending: notice = L.t("purchase.pending")
            case .userCancelled: break
            @unknown default: notice = L.t("purchase.verify")
            }
        } catch { notice = L.t("purchase.failed") }
    }

    func restore() async {
        guard !busy, !Launch.seed else { return }
        busy = true
        defer { busy = false }
        notice = nil
        do {
            try await AppStore.sync()
            await refresh()
            notice = L.t(hasPro ? "purchase.restored" : "purchase.none")
        } catch { notice = L.t("purchase.restoreFailed") }
    }

    private func apply(_ transaction: StoreKit.Transaction) async {
        guard transaction.productID == Self.productID, transaction.productType == .nonConsumable else { return }
        revision += 1
        entitlement.purchasedPro = transaction.revocationDate == nil && !transaction.isUpgraded
        await transaction.finish()
        if !entitlement.purchasedPro { await refresh() }
    }
}

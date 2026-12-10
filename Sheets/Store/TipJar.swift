import Observation
import StoreKit
import SwiftUI

/// Optional tips through consumable in-app purchases. Tips unlock nothing; they only say thanks.
@MainActor
@Observable
final class TipJar {
    static let shared = TipJar()

    /// Consumable products in App Store Connect for app 6841656343. Order is small to large.
    static let productIDs = [
        "com.rafaelsoh.sheets.tip.small",
        "com.rafaelsoh.sheets.tip.medium",
        "com.rafaelsoh.sheets.tip.large",
    ]

    /// What the jar shows: one tile per tip, smallest first.
    struct Option: Identifiable {
        let id: String
        let name: String
        let price: String
    }

    private(set) var products: [Product] = []
    private(set) var options: [Option] = []
    private(set) var hasLoaded = false
    private(set) var purchasingID: String?
    /// Set after a tip goes through, so the jar can say thank you.
    private(set) var didTip = false
    var errorMessage: String?

    @ObservationIgnored private var updatesTask: Task<Void, Never>?

    private init() {
        if ScreenshotMode.showsSettings {
            options = [
                Option(id: Self.productIDs[0], name: "Small tip", price: "$0.99"),
                Option(id: Self.productIDs[1], name: "Kind tip", price: "$2.99"),
                Option(id: Self.productIDs[2], name: "Big tip", price: "$4.99"),
            ]
            didTip = ScreenshotMode.showsTipThanks
            hasLoaded = true
        }
    }

    /// Finishes tips that complete outside the purchase call, such as Ask to Buy or an interrupted purchase.
    /// Call once at launch so no transaction is left unfinished.
    func listenForTransactions() {
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                guard case .verified(let transaction) = result,
                      Self.productIDs.contains(transaction.productID) else { continue }
                await transaction.finish()
                self?.didTip = true
            }
        }
    }

    func load() async {
        guard options.isEmpty else { return }
        do {
            let loaded = try await Product.products(for: Self.productIDs)
            products = loaded.sorted { $0.price < $1.price }
        } catch {
            products = []
        }
        options = products.map { Option(id: $0.id, name: $0.displayName, price: $0.displayPrice) }
        hasLoaded = true
    }

    func tip(_ option: Option, using purchase: PurchaseAction) async {
        guard purchasingID == nil, let product = products.first(where: { $0.id == option.id }) else { return }
        purchasingID = product.id
        defer { purchasingID = nil }
        do {
            switch try await purchase(product) {
            case .success(let verification):
                if case .verified(let transaction) = verification {
                    await transaction.finish()
                    didTip = true
                }
            case .pending, .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

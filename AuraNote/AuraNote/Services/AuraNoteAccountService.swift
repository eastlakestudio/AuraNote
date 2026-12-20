import CryptoKit
import Foundation
import StoreKit

/// The signed App Store download transaction proves ownership to the gateway.
/// Only the scope hash is persisted with cached balances and pending leases.
struct AuraNoteAccountProof: Sendable {
    let appTransactionID: String
    let environment: AppStore.Environment
    let signedTransaction: String

    var scope: String {
        let identity = "\(environment.rawValue):\(appTransactionID)"
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func matches(_ transaction: Transaction) -> Bool {
        transaction.appTransactionID == appTransactionID && transaction.environment == environment
    }
}

enum AuraNoteAccountService {
    static func currentProof(refresh: Bool) async throws -> AuraNoteAccountProof {
        let verification: VerificationResult<AppTransaction>
        do {
            if refresh {
                verification = try await AppTransaction.refresh()
            } else {
                verification = try await AppTransaction.shared
            }
        } catch StoreKitError.userCancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CloudQuotaError.invalidAccount
        }
        guard case .verified(let transaction) = verification,
              transaction.bundleID == Bundle.main.bundleIdentifier,
              !transaction.appTransactionID.isEmpty else {
            throw CloudQuotaError.invalidAccount
        }
        return AuraNoteAccountProof(appTransactionID: transaction.appTransactionID,
                                    environment: transaction.environment,
                                    signedTransaction: verification.jwsRepresentation)
    }

    // Used only to settle previously issued leases on their original ledger.
    static var legacyAccountID: String? {
        KeychainHelper.read(forKey: "auranote_cloud_account_id_v1")
    }
}

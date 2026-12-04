import Foundation
import KuroCore
import Observation
import UserNotifications

#if canImport(UIKit)
import UIKit
#endif

#if canImport(Supabase)
import Supabase

/// Account-scoped manager for Club APNs remote push tokens and opt-in state.
/// Never prompts for notification permission unprompted on launch; permission is only requested
/// when the user explicitly turns on Club notifications in Profile > Preferences.
@MainActor
@Observable
final class PushTokenManager: AccountScopedState {
    private let client: SupabaseClient?
    let accountSession: AccountSessionCoordinator
    let userDefaults: UserDefaults

    private(set) var isClubPushOptedIn = false
    private(set) var permissionDenied = false
    private(set) var isUpdating = false
    private(set) var currentTokenHex: String? = nil

    @ObservationIgnored private var rpcTask: Task<Void, Never>?
    @ObservationIgnored private var permissionTask: Task<Void, Never>?

    init(
        client: SupabaseClient?,
        accountSession: AccountSessionCoordinator,
        userDefaults: UserDefaults = .standard
    ) {
        self.client = client
        self.accountSession = accountSession
        self.userDefaults = userDefaults
    }

    // MARK: - Pure helpers

    nonisolated static let bundleId = "com.Kuro.app"

    nonisolated static var currentEnvironment: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }

    nonisolated static func hexToken(from data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func optInKey(userId: String) -> String {
        "com.kuro.account.\(userId.lowercased()).clubsPushOptIn"
    }

    // MARK: - Lifecycle & Opt-in

    /// Reads the current account's saved opt-in preference and refreshes APNs registration if
    /// iOS notification authorization is already granted. Never triggers a permission dialog.
    func refreshOptInState() {
        guard let account = accountSession.current else {
            isClubPushOptedIn = false
            permissionDenied = false
            return
        }
        let optedIn = userDefaults.bool(forKey: Self.optInKey(userId: account.userId))
        isClubPushOptedIn = optedIn

        permissionTask?.cancel()
        permissionTask = Task { [weak self] in
            let status = await Self.authorizationStatus()
            guard let self, !Task.isCancelled, self.accountSession.isCurrent(account) else { return }
            self.permissionDenied = (status == .denied)
            if optedIn, Self.isAuthorizedStatus(status) {
                #if canImport(UIKit)
                UIApplication.shared.registerForRemoteNotifications()
                #endif
                if let token = self.currentTokenHex {
                    await self.syncRegistration(token: token, enabled: true, account: account)
                }
            }
        }
    }

    func setClubPushEnabled(_ enabled: Bool) async {
        guard let account = accountSession.current else { return }
        isUpdating = true
        defer {
            if accountSession.isCurrent(account) {
                isUpdating = false
            }
        }

        if enabled {
            let granted = await Self.requestNotificationAuthorization()
            guard accountSession.isCurrent(account) else { return }
            if !granted {
                let status = await Self.authorizationStatus()
                guard accountSession.isCurrent(account) else { return }
                permissionDenied = (status == .denied)
                isClubPushOptedIn = false
                userDefaults.set(false, forKey: Self.optInKey(userId: account.userId))
                return
            }

            permissionDenied = false
            isClubPushOptedIn = true
            userDefaults.set(true, forKey: Self.optInKey(userId: account.userId))
            #if canImport(UIKit)
            UIApplication.shared.registerForRemoteNotifications()
            #endif
            if let token = currentTokenHex {
                await syncRegistration(token: token, enabled: true, account: account)
            }
        } else {
            permissionDenied = false
            isClubPushOptedIn = false
            userDefaults.set(false, forKey: Self.optInKey(userId: account.userId))
            if let token = currentTokenHex {
                await unregisterToken(token, account: account)
            }
        }
    }

    func didRegisterDeviceToken(_ data: Data) {
        let hex = Self.hexToken(from: data)
        currentTokenHex = hex
        guard let account = accountSession.current, isClubPushOptedIn else { return }
        rpcTask?.cancel()
        rpcTask = Task { [weak self] in
            await self?.syncRegistration(token: hex, enabled: true, account: account)
        }
    }

    func didFailToRegister(_ error: any Error) {
        #if DEBUG
        print("[PushTokenManager] APNs registration failed: \(error)")
        #endif
    }

    // MARK: - AccountScopedState

    func cancelAccountWork() {
        rpcTask?.cancel()
        rpcTask = nil
        permissionTask?.cancel()
        permissionTask = nil
        isUpdating = false
    }

    func clearPrivateState() {
        cancelAccountWork()
        isClubPushOptedIn = false
        permissionDenied = false
    }

    func removeDeletedAccountData(userId: String) async throws {
        clearPrivateState()
        userDefaults.removeObject(forKey: Self.optInKey(userId: userId))
    }

    // MARK: - RPC calls

    private struct RegisterParams: Encodable, Sendable {
        let p_token: String
        let p_environment: String
        let p_bundle_id: String
        let p_clubs_push_enabled: Bool

        enum CodingKeys: String, CodingKey {
            case p_token, p_environment, p_bundle_id, p_clubs_push_enabled
        }

        nonisolated func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(p_token, forKey: .p_token)
            try c.encode(p_environment, forKey: .p_environment)
            try c.encode(p_bundle_id, forKey: .p_bundle_id)
            try c.encode(p_clubs_push_enabled, forKey: .p_clubs_push_enabled)
        }
    }

    private struct UnregisterParams: Encodable, Sendable {
        let p_token: String?

        enum CodingKeys: String, CodingKey { case p_token }

        nonisolated func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(p_token, forKey: .p_token)
        }
    }

    private func syncRegistration(token: String, enabled: Bool, account: AccountContext) async {
        guard let client, accountSession.isCurrent(account) else { return }
        let params = RegisterParams(
            p_token: token,
            p_environment: Self.currentEnvironment,
            p_bundle_id: Self.bundleId,
            p_clubs_push_enabled: enabled
        )
        do {
            try await accountSession.withCredentialLease(for: account) {
                try await client.rpc("register_push_token_v1", params: params).execute()
            }
        } catch {
            #if DEBUG
            print("[PushTokenManager] register_push_token_v1 skipped/failed: \(error)")
            #endif
        }
    }

    private func unregisterToken(_ token: String?, account: AccountContext) async {
        guard let client, accountSession.isCurrent(account) else { return }
        let params = UnregisterParams(p_token: token)
        do {
            try await accountSession.withCredentialLease(for: account) {
                try await client.rpc("unregister_push_token_v1", params: params).execute()
            }
        } catch {
            #if DEBUG
            print("[PushTokenManager] unregister_push_token_v1 skipped/failed: \(error)")
            #endif
        }
    }

    // MARK: - UserNotifications helpers

    private static func authorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    private static func requestNotificationAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    private static func isAuthorizedStatus(_ status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional, .ephemeral:
            return true
        default:
            return false
        }
    }
}
#endif

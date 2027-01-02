import SwiftUI
import CalMirrorKit

/// Addresses and subscription state — the two things about a page that live on
/// the service rather than in `Config`, and so have to be asked for.
extension Store {

    /// Refresh the address list. Every call re-reads DNS on the service, which
    /// is why the UI's "check now" and this are the same call: there is no
    /// cheaper read that would still make progress.
    func refreshDomains() async {
        guard !requestPage.slug.isEmpty else { return }
        domainsBusy = true
        defer { domainsBusy = false }
        do {
            claimedDomains = try await requestCoordinator().domains(page: requestPage)
            domainError = nil
        } catch {
            domainFailed(error)
        }
    }

    func claimDomain(_ host: String) async {
        domainsBusy = true
        defer { domainsBusy = false }
        do {
            let claimed = try await requestCoordinator().claimDomain(host, page: requestPage)
            // Replace rather than append: claiming a host already listed is how
            // a re-check of a pending domain arrives, and two rows for one
            // hostname would be a bug the owner has to interpret.
            claimedDomains.removeAll { $0.host == claimed.host }
            claimedDomains.append(claimed)
            domainError = nil
        } catch {
            domainFailed(error)
        }
    }

    // MARK: Names asked for before there is a page

    /// Is this label free? Asked from the offer screen, with nothing bought
    /// and no page to authenticate as — which is the whole reason the service
    /// publishes this one unauthenticated.
    func subdomainAvailability(_ label: String) async -> Result<AskwhenClient.SubdomainAvailability, Error> {
        do { return .success(try await requestCoordinator().subdomainAvailability(label)) }
        catch { return .failure(error) }
    }

    /// Reserve it for the length of a purchase. Called when the owner commits,
    /// not when they look.
    func holdSubdomain(_ label: String) async -> Result<AskwhenClient.SubdomainHold, Error> {
        do { return .success(try await requestCoordinator().holdSubdomain(label)) }
        catch { return .failure(error) }
    }

    /// Turn a reservation into the real thing, once the page exists. Failure
    /// here is not a failed purchase: the subscription is bought and the name
    /// is still claimable from the page's Address section, so the caller says
    /// that rather than implying something went wrong with the money.
    func claimHeldSubdomain(host: String, hold: String) async -> Result<Void, Error> {
        do {
            let claimed = try await requestCoordinator().claimDomain(host, page: requestPage, hold: hold)
            claimedDomains.removeAll { $0.host == claimed.host }
            claimedDomains.append(claimed)
            return .success(())
        } catch {
            if case RequestPageError.pageGone = error { forgetGonePage() }
            return .failure(error)
        }
    }

    func releaseDomain(_ host: String) async {
        domainsBusy = true
        defer { domainsBusy = false }
        do {
            try await requestCoordinator().releaseDomain(host, page: requestPage)
            claimedDomains.removeAll { $0.host == host }
            domainError = nil
        } catch {
            domainFailed(error)
        }
    }

    /// The service's own words where it has any. A 409 means somebody already
    /// holds the name; a rejection carries the service's reason, and rewording
    /// it here would only make a real DNS problem harder to recognize.
    ///
    /// A 404 is not here: on a page-scoped call it means the page is gone, and
    /// arrives as `RequestPageError.pageGone` (`domainFailed`).
    private func message(for error: AskwhenError) -> String {
        switch error {
        case .rejected(let reason): return reason.isEmpty ? RequestCopy.Domains.taken : reason
        default: return RequestCopy.Domains.failed
        }
    }

    /// The one place a domains call's failure becomes words. A page the
    /// service no longer has is let go, and said so, rather than reported as
    /// a name somebody else holds.
    private func domainFailed(_ error: Error) {
        switch error {
        case RequestPageError.pageGone:
            forgetGonePage()
            domainError = RequestCopy.Domains.pageGone
        case let e as AskwhenError:
            domainError = message(for: e)
        default:
            domainError = RequestCopy.Domains.failed
        }
    }

    // MARK: Subscription and lapse

    /// Reads the device's own StoreKit cache — no network — so it is safe to
    /// call whenever the page screen is opened.
    func refreshSubscription() async {
        subscriptionState = await subscriptions.current()
    }

    /// Nil while the subscription is healthy. `pageExists` is the device's
    /// slug: the service deletes on its own schedule from Apple's server
    /// notifications, and a device that slept through the grace would
    /// otherwise count down against a page that is already gone.
    var lapse: RequestLapseView.LapseState? {
        RequestLapseView.LapseState.from(subscriptionState,
                                         pageExists: !requestPage.slug.isEmpty)
    }

    /// Buying an upgrade from where the want appeared. Apple prorates a move
    /// between paid tiers; from the free page there is nothing to prorate, and
    /// the page has to be moved onto the new subscription to keep its address.
    func upgrade(to tier: AskWhenTier) async {
        guard case .purchased(let state) = (try? await subscriptions.purchase(tier)) else { return }
        subscriptionState = state
        await bindPage(to: state)
    }

    /// Tells askwhen.me which subscription the page is on now. Harmless when
    /// it already is (the service answers 204), so every tier change calls it
    /// rather than this device trying to know whether the page was free.
    func bindPage(to state: SubscriptionState) async {
        guard case .active(_, _, let transaction) = state, !requestPage.slug.isEmpty else { return }
        do { try await requestCoordinator().upgrade(page: requestPage, transaction: transaction) }
        catch { domainFailed(error) }
    }

    /// Keeps the tier honest while the app runs — a renewal, an upgrade bought
    /// on another device, or a refund all arrive here rather than at the next
    /// launch.
    func watchSubscription() async {
        for await state in subscriptions.updates() {
            // An upgrade bought on another device arrives here, and the page
            // follows it. A renewal of the same tier needs nothing.
            let tierChanged = state.isActive && state.tier != subscriptionState.tier
            subscriptionState = state
            if tierChanged { await bindPage(to: state) }
            // A page that has come back to life should start publishing again
            // without the owner doing anything.
            if state.isActive, requestPage.isReady { _ = try? await publishIfNeeded() }
        }
    }

    @discardableResult
    func publishIfNeeded() async throws -> PublishOutcome {
        guard missingBlocking.isEmpty else { return .notReady }
        var page = requestPage
        let outcome: PublishOutcome
        do { outcome = try await requestCoordinator().publishIfNeeded(page: &page) }
        catch RequestPageError.pageGone { forgetGonePage(); throw RequestPageError.pageGone }
        remember(page)
        return outcome
    }
}

//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftConfiguration open source project
//
// Copyright (c) 2026 Apple Inc. and the SwiftConfiguration project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftConfiguration project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

/// A configuration provider that falls back to less specific keys when its upstream providers
/// have no value for the requested key.
///
/// A cascading lookup treats every component of a key except the last as a scope. If no upstream
/// provider has a value for the requested key, `CascadingProvider` removes the innermost scope and
/// tries again, until a value is found or no scopes remain.
///
/// For example, a lookup of `a.b.setting` tries the following keys in order:
///
/// 1. `a.b.setting`
/// 2. `a.setting`
/// 3. `setting`
///
/// ## Value resolution order
///
/// Key specificity takes precedence over provider order: `CascadingProvider` queries every upstream
/// provider for a key before it tries the next, less specific, key. Within one key, upstream providers
/// are queried in the order in which they were provided.
///
/// ```swift
/// let provider = CascadingProvider(providers: [x, y])
///
/// // Looking up "a.setting" queries, in order:
/// // 1. "a.setting" from x
/// // 2. "a.setting" from y
/// // 3. "setting" from x
/// // 4. "setting" from y
/// ```
///
/// ## Limiting the cascade
///
/// By default, a lookup cascades until no scopes remain. To stop earlier, set a cascade scope floor
/// in the key's context: the minimum number of scopes that a key tried by the cascade keeps.
///
/// ```swift
/// let config = ConfigReader(provider: CascadingProvider(providers: [env, file]))
///
/// // Tries "a.b.setting", then "a.setting", then "setting"
/// config.string(forKey: "a.b.setting")
///
/// // Tries "a.b.setting", then "a.setting"
/// config.string(
///     forKey: ConfigKey("a.b.setting", context: [CascadingProvider.scopeFloorContextKey: 1])
/// )
///
/// // Tries only "a.b.setting"
/// config.string(
///     forKey: ConfigKey("a.b.setting", context: [CascadingProvider.scopeFloorContextKey: 2])
/// )
/// ```
///
/// The cascade scope floor counts the scopes of the absolute key, including those added by a scoped
/// ``ConfigReader``. A floor below zero behaves like zero, and a floor above the key's scope count
/// behaves like that count. `CascadingProvider` removes the cascade scope floor from the context
/// before it queries its upstream providers.
///
/// Other providers in the same ``ConfigReader`` still receive the cascade scope floor in the key's
/// context. Wrap each of them using ``ConfigProvider/ignoringCascadeScopeFloor()``, so that the
/// cascade scope floor cannot affect their lookups.
///
/// ## Combining with other providers
///
/// `CascadingProvider` is an ordinary provider, so a ``ConfigReader`` can combine it with others.
/// A provider that follows it is only consulted after the whole cascade finds no value:
///
/// ```swift
/// let config = ConfigReader(providers: [
///     CommandLineArgumentsProvider().ignoringCascadeScopeFloor(), // Exact keys only
///     CascadingProvider(providers: [env, userFile]),              // Cascades across both
///     CascadingProvider(providers: [defaultsFile]),               // Cascades after the above find nothing
/// ])
/// ```
///
/// ## Error handling
///
/// When an upstream provider throws an error, `CascadingProvider` propagates it immediately instead
/// of trying the next provider or key.
@available(Configuration 1.0, *)
public struct CascadingProvider: Sendable {
    /// The name of the key context entry that holds a key's cascade scope floor.
    ///
    /// The cascade scope floor is an integer: the minimum number of scopes that a key tried by a
    /// cascading lookup keeps. An entry with a non-integer value is ignored.
    public static let scopeFloorContextKey = "cascadeScopeFloor"

    /// The upstream providers, in precedence order.
    private let providers: [any ConfigProvider]

    /// Creates a new provider.
    ///
    /// - Parameter providers: The upstream providers in precedence order (first provider has highest
    ///   precedence for any single key).
    /// - Precondition: `providers` must not be empty.
    public init(providers: [any ConfigProvider]) {
        precondition(!providers.isEmpty, "CascadingProvider requires at least one upstream provider")
        self.providers = providers
    }
}

@available(Configuration 1.0, *)
extension CascadingProvider: ConfigProvider {
    // swift-format-ignore: AllPublicDeclarationsHaveDocumentation
    public var providerName: String {
        "CascadingProvider[providers: \(providers.map(\.providerName).joined(separator: ", "))]"
    }

    // swift-format-ignore: AllPublicDeclarationsHaveDocumentation
    public func value(forKey key: AbsoluteConfigKey, type: ConfigType) throws -> LookupResult {
        try cascadingValue(forKey: key, sources: providers) { provider, cascadingKey in
            try provider.value(forKey: cascadingKey, type: type)
        }
    }

    // swift-format-ignore: AllPublicDeclarationsHaveDocumentation
    public func fetchValue(forKey key: AbsoluteConfigKey, type: ConfigType) async throws -> LookupResult {
        var firstResult: LookupResult?
        for cascadingKey in key.cascadingKeys {
            for provider in providers {
                let result = try await provider.fetchValue(forKey: cascadingKey, type: type)
                if result.value != nil {
                    return result
                }
                firstResult = firstResult ?? result
            }
        }
        // `providers` is never empty, so at least one lookup ran.
        return firstResult!
    }

    // swift-format-ignore: AllPublicDeclarationsHaveDocumentation
    public func watchValue<Return: ~Copyable>(
        forKey key: AbsoluteConfigKey,
        type: ConfigType,
        updatesHandler: (
            _ updates: ConfigUpdatesAsyncSequence<Result<LookupResult, any Error>, Never>
        ) async throws -> Return
    ) async throws -> Return {
        // Ordered like a synchronous lookup: every provider for a key, then the next key.
        let targets = key.cascadingKeys.flatMap { cascadingKey in
            providers.map { WatchTarget(provider: $0, key: cascadingKey) }
        }
        var updateSequences: [any (AsyncSequence<Result<LookupResult, any Error>, Never> & Sendable)] = []
        updateSequences.reserveCapacity(targets.count)
        return try await withTargetsWatchingValue(
            targets: .init(targets),
            updateSequences: &updateSequences,
            type: type
        ) { targetUpdateSequences in
            try await updatesHandler(
                .init(
                    combineLatestMany(targetUpdateSequences)
                        .map { results in
                            for result in results {
                                guard case .success(let lookupResult) = result, lookupResult.value == nil else {
                                    // Return an error or a non-nil success from an upstream provider.
                                    return result
                                }
                            }
                            // All upstream results were nil successes; return the most specific one.
                            return results[0]
                        }
                )
            )
        }
    }

    // swift-format-ignore: AllPublicDeclarationsHaveDocumentation
    public func snapshot() -> any ConfigSnapshot {
        CascadingSnapshot(snapshots: providers.map { $0.snapshot() })
    }

    // swift-format-ignore: AllPublicDeclarationsHaveDocumentation
    public func watchSnapshot<Return: ~Copyable>(
        updatesHandler: (_ updates: ConfigUpdatesAsyncSequence<any ConfigSnapshot, Never>) async throws -> Return
    ) async throws -> Return {
        var updateSequences: [any (AsyncSequence<any ConfigSnapshot, Never> & Sendable)] = []
        updateSequences.reserveCapacity(providers.count)
        return try await withProvidersWatchingSnapshot(
            providers: .init(providers),
            updateSequences: &updateSequences
        ) { providerUpdateSequences in
            try await updatesHandler(
                .init(combineLatestMany(providerUpdateSequences).map { CascadingSnapshot(snapshots: $0) })
            )
        }
    }
}

@available(Configuration 1.0, *)
extension CascadingProvider: CustomStringConvertible {
    // swift-format-ignore: AllPublicDeclarationsHaveDocumentation
    public var description: String {
        "CascadingProvider[providers: \(providers.map { String(describing: $0) }.joined(separator: ", "))]"
    }
}

@available(Configuration 1.0, *)
extension CascadingProvider: CustomDebugStringConvertible {
    // swift-format-ignore: AllPublicDeclarationsHaveDocumentation
    public var debugDescription: String {
        "CascadingProvider[providers: \(providers.map { String(reflecting: $0) }.joined(separator: ", "))]"
    }
}

/// A configuration snapshot that falls back to less specific keys when its upstream snapshots
/// have no value for the requested key.
@available(Configuration 1.0, *)
private struct CascadingSnapshot: ConfigSnapshot {
    /// The upstream snapshots, in precedence order.
    var snapshots: [any ConfigSnapshot]

    /// The human-readable name of the snapshot, which matches that of the provider that created it.
    var providerName: String {
        "CascadingProvider[providers: \(snapshots.map(\.providerName).joined(separator: ", "))]"
    }

    /// Returns the value for the specified key, or for the most specific cascading key that has one.
    /// - Parameters:
    ///   - key: The configuration key to look up.
    ///   - type: The expected configuration value type.
    /// - Returns: The first non-nil lookup result, or the most specific nil lookup result if no
    ///   upstream snapshot has a value.
    /// - Throws: The first error thrown by an upstream snapshot.
    func value(forKey key: AbsoluteConfigKey, type: ConfigType) throws -> LookupResult {
        try cascadingValue(forKey: key, sources: snapshots) { snapshot, cascadingKey in
            try snapshot.value(forKey: cascadingKey, type: type)
        }
    }
}

/// An upstream provider paired with the key to watch on it.
@available(Configuration 1.0, *)
private struct WatchTarget: Sendable {
    /// The upstream provider to watch.
    var provider: any ConfigProvider

    /// The key to watch on the provider.
    var key: AbsoluteConfigKey
}

/// Resolves a value by querying every source for each cascading key, from most to least specific.
/// - Parameters:
///   - key: The configuration key to resolve.
///   - sources: The sources to query, in precedence order. Must not be empty.
///   - lookUp: A closure that looks up a cascading key in a source.
/// - Returns: The first non-nil lookup result, or the most specific nil lookup result if no source
///   has a value.
/// - Throws: The first error thrown by the closure.
@available(Configuration 1.0, *)
private func cascadingValue<Source>(
    forKey key: AbsoluteConfigKey,
    sources: [Source],
    lookUp: (_ source: Source, _ cascadingKey: AbsoluteConfigKey) throws -> LookupResult
) throws -> LookupResult {
    var firstResult: LookupResult?
    for cascadingKey in key.cascadingKeys {
        for source in sources {
            let result = try lookUp(source, cascadingKey)
            if result.value != nil {
                return result
            }
            firstResult = firstResult ?? result
        }
    }
    // `sources` is never empty, so at least one lookup ran.
    return firstResult!
}

/// Watches the value of every target, then runs the body with the collected update sequences.
///
/// Each target's watch must stay open while the body runs, so the watches are nested recursively:
/// the first target's handler watches the remaining targets.
/// - Parameters:
///   - targets: The targets that are not yet watched, in precedence order.
///   - updateSequences: The update sequences collected so far, in precedence order.
///   - type: The expected type of the configuration value.
///   - body: A closure that receives the update sequences of all targets.
/// - Returns: The value returned by the body closure.
/// - Throws: Any error thrown by an upstream provider or the body closure.
@available(Configuration 1.0, *)
private func withTargetsWatchingValue<Return: ~Copyable>(
    targets: ArraySlice<WatchTarget>,
    updateSequences: inout [any (AsyncSequence<Result<LookupResult, any Error>, Never> & Sendable)],
    type: ConfigType,
    body: ([any (AsyncSequence<Result<LookupResult, any Error>, Never> & Sendable)]) async throws -> Return
) async throws -> Return {
    guard let target = targets.first else {
        // Recursion termination, once we've collected all update sequences, execute the body.
        return try await body(updateSequences)
    }
    return try await target.provider.watchValue(forKey: target.key, type: type) { updates in
        updateSequences.append(updates)
        return try await withTargetsWatchingValue(
            targets: targets.dropFirst(),
            updateSequences: &updateSequences,
            type: type,
            body: body
        )
    }
}

/// Watches the snapshot of every provider, then runs the body with the collected update sequences.
///
/// Each provider's watch must stay open while the body runs, so the watches are nested recursively:
/// the first provider's handler watches the remaining providers.
/// - Parameters:
///   - providers: The providers that are not yet watched, in precedence order.
///   - updateSequences: The update sequences collected so far, in precedence order.
///   - body: A closure that receives the update sequences of all providers.
/// - Returns: The value returned by the body closure.
/// - Throws: Any error thrown by an upstream provider or the body closure.
@available(Configuration 1.0, *)
private func withProvidersWatchingSnapshot<Return: ~Copyable>(
    providers: ArraySlice<any ConfigProvider>,
    updateSequences: inout [any (AsyncSequence<any ConfigSnapshot, Never> & Sendable)],
    body: ([any (AsyncSequence<any ConfigSnapshot, Never> & Sendable)]) async throws -> Return
) async throws -> Return {
    guard let provider = providers.first else {
        // Recursion termination, once we've collected all update sequences, execute the body.
        return try await body(updateSequences)
    }
    return try await provider.watchSnapshot { updates in
        updateSequences.append(updates)
        return try await withProvidersWatchingSnapshot(
            providers: providers.dropFirst(),
            updateSequences: &updateSequences,
            body: body
        )
    }
}

@available(Configuration 1.0, *)
extension AbsoluteConfigKey {
    /// The keys that a cascading lookup of this key tries, from most to least specific.
    ///
    /// For `a.b.setting`, the keys are `a.b.setting`, `a.setting`, and `setting`. A cascade scope floor
    /// in the key's context removes the keys that have fewer scopes than the floor.
    ///
    /// No returned key's context contains the cascade scope floor, which is only meaningful to
    /// ``CascadingProvider``.
    fileprivate var cascadingKeys: [Self] {
        var context = context
        let scopeFloorValue = context.removeValue(forKey: CascadingProvider.scopeFloorContextKey)
        guard let name = components.last else {
            return [.init(components, context: context)]
        }
        let scopeCount = components.count - 1
        let scopeFloor =
            if case .int(let scopeFloor) = scopeFloorValue {
                Swift.min(Swift.max(scopeFloor, 0), scopeCount)
            } else {
                0
            }
        return (scopeFloor...scopeCount).reversed()
            .map { scopeDepth in .init(.init(components.prefix(scopeDepth)) + [name], context: context) }
    }
}

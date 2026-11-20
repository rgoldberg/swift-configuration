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
/// Key specificity takes precedence over provider order: each step of a cascade removes one more
/// scope from the key of every upstream provider, and queries every upstream provider before the
/// next step. Within one step, upstream providers are queried in the order in which they were
/// provided.
///
/// ```swift
/// let provider = CascadingProvider(providers: [.init(x), .init(y)])
///
/// // Looking up "a.setting" queries, in order:
/// // 1. "a.setting" from x
/// // 2. "a.setting" from y
/// // 3. "setting" from x
/// // 4. "setting" from y
/// ```
///
/// ## Base scopes
///
/// An upstream provider can have a base scope: scopes that are prepended to every key that it is
/// asked for, like a namespace. Unlike a key prefix (see ``ConfigProvider/prefixKeys(with:)``), a
/// cascade can remove base scopes, but only below a separate floor.
///
/// ```swift
/// let provider = CascadingProvider(
///     providers: [
///         .init(EnvironmentVariablesProvider(), baseScope: ["tool"]),
///         .init(fileProvider),
///     ]
/// )
///
/// // Looking up "install.limit" queries, in order:
/// // 1. TOOL_INSTALL_LIMIT from the environment
/// // 2. "install.limit" from the file
/// // 3. TOOL_LIMIT from the environment
/// // 4. "limit" from the file
/// ```
///
/// ## Limiting the cascade
///
/// A cascade scope floor is the minimum number of scopes that a key tried by the cascade keeps,
/// not counting base scopes: `0` cascades until no scopes remain, while
/// ``CascadeScopeFloor/noCascading`` turns cascading off. Each upstream provider has its own floor,
/// which a key overrides via its context:
///
/// ```swift
/// let config = ConfigReader(provider: CascadingProvider(providers: [.init(env), .init(file)]))
///
/// // Tries "a.b.setting", then "a.setting", then "setting"
/// config.string(forKey: "a.b.setting")
///
/// // Tries "a.b.setting", then "a.setting"
/// config.string(
///     forKey: ConfigKey("a.b.setting", context: [CascadingProvider.cascadeScopeFloorContextKey: 1])
/// )
/// ```
///
/// A base scope cascade scope floor, counted in the whole key including base scopes, lets the
/// cascade remove the base scopes of an upstream provider whose base scope is not empty (e.g., `0`
/// reaches `PAGER` for `pager`, with base scope `["tool"]`).
///
/// A key overrides a base scope via ``baseScopeContext(_:)``: an empty base scope removes the base
/// scope of every upstream provider, while any other base scope replaces each base scope that is
/// not empty.
///
/// `CascadingProvider` removes every entry of the cascade context (the floors & the base scope)
/// from the context before it queries its upstream providers. Wrap each other provider in the same
/// ``ConfigReader`` using ``ConfigProvider/ignoringCascadeContext()``, so that the cascade context
/// cannot affect its lookups.
///
/// ## Combining with other providers
///
/// `CascadingProvider` is an ordinary provider, so a ``ConfigReader`` can combine it with others.
/// A provider that follows it is only consulted after the whole cascade finds no value:
///
/// ```swift
/// let config = ConfigReader(providers: [
///     CommandLineArgumentsProvider().ignoringCascadeContext(),          // Exact keys only
///     CascadingProvider(providers: [.init(env), .init(userFile)]),      // Cascades across both
///     CascadingProvider(providers: [.init(defaultsFile)]),              // Cascades after the above find nothing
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
    /// The cascade scope floor is an integer: the minimum number of scopes, not counting base scopes,
    /// that a key tried by a cascading lookup keeps. It overrides the cascade scope floor of every
    /// upstream provider. An entry with a non-integer value is ignored, and a negative one behaves
    /// like `0`.
    public static let cascadeScopeFloorContextKey = "cascadeScopeFloor"

    /// The name of the key context entry that holds a key's base scope cascade scope floor.
    ///
    /// The base scope cascade scope floor is an integer: the minimum number of scopes, counting base
    /// scopes, that a key tried by a cascading lookup keeps. It overrides the base scope cascade scope
    /// floor of every upstream provider whose base scope is not empty. An entry with a non-integer
    /// value is ignored, and a negative one behaves like `0`.
    public static let baseScopeCascadeScopeFloorContextKey = "baseScopeCascadeScopeFloor"

    /// The prefix of the names of the key context entries that hold a key's base scope.
    ///
    /// A context value cannot be an array, so ``baseScopeContext(_:)`` stores the base scope as
    /// indexed entries (e.g., `baseScope.count`, `baseScope.0` & `baseScope.1`).
    public static let baseScopeContextKey = "baseScope"

    /// The upstream providers, in precedence order.
    private let upstreams: [UpstreamProvider]

    /// Creates a new provider.
    ///
    /// - Parameter providers: The upstream providers in precedence order (first provider has highest
    ///   precedence for any single key).
    /// - Precondition: `providers` must not be empty.
    public init(providers: [UpstreamProvider]) {
        precondition(!providers.isEmpty, "CascadingProvider requires at least one upstream provider")
        self.upstreams = providers
    }

    /// Returns the key context entries that override the base scope of a key.
    ///
    /// An empty base scope removes the base scope of every upstream provider, while any other base
    /// scope replaces each base scope that is not empty:
    ///
    /// ```swift
    /// // Looks up only PAGER, even in an environment provider whose base scope is ["tool"]
    /// config.string(forKey: ConfigKey("pager", context: CascadingProvider.baseScopeContext([])))
    /// ```
    ///
    /// - Parameter baseScope: The base scope of the key.
    /// - Returns: The context entries that hold `baseScope`.
    public static func baseScopeContext(_ baseScope: [String]) -> [String: ConfigContextValue] {
        var context: [String: ConfigContextValue] = ["\(baseScopeContextKey).count": .int(baseScope.count)]
        for (index, component) in baseScope.enumerated() {
            context["\(baseScopeContextKey).\(index)"] = .string(component)
        }
        return context
    }
}

// MARK: - Cascade scope floor

@available(Configuration 1.0, *)
extension CascadingProvider {
    /// The minimum number of leading scopes that a cascade keeps (e.g., `1`), so `0` is a full
    /// cascade, while ``noCascading`` turns cascading off.
    public struct CascadeScopeFloor: Hashable, Sendable {
        /// The floor that turns cascading off, because no key has as many scopes.
        public static let noCascading = Self(validRawValue: .max)

        /// The minimum number of leading scopes that a cascade keeps.
        public let rawValue: Int

        private init(validRawValue: Int) {
            rawValue = validRawValue
        }

        /// This floor, increased by `count` base scopes (e.g., `1` increased by `1` is `2`), stopping
        /// at ``noCascading`` instead of overflowing.
        fileprivate func increased(by count: Int) -> Self {
            let (sum, overflows) = rawValue.addingReportingOverflow(count)
            return .init(validRawValue: overflows ? Self.noCascading.rawValue : sum)
        }

        /// The floor of a key context value, or `nil` if the value is not an integer; a negative
        /// integer behaves like `0`.
        fileprivate init?(contextValue: ConfigContextValue?) {
            guard case .int(let rawValue) = contextValue else {
                return nil
            }
            self.init(validRawValue: Swift.max(rawValue, 0))
        }
    }
}

@available(Configuration 1.0, *)
extension CascadingProvider.CascadeScopeFloor: RawRepresentable {
    /// Creates the floor of `rawValue`, or `nil` if `rawValue` is negative, for an `Int` that is
    /// known only at run time.
    public init?(rawValue: Int) {
        guard rawValue >= 0 else {
            return nil
        }
        self.init(validRawValue: rawValue)
    }
}

@available(Configuration 1.0, *)
extension CascadingProvider.CascadeScopeFloor: ExpressibleByIntegerLiteral {
    /// Creates the floor of `value` (e.g., `1`).
    ///
    /// - Precondition: `value` is not negative.
    public init(integerLiteral value: Int) {
        precondition(value >= 0, "A cascade scope floor cannot be negative: \(value)")
        self.init(validRawValue: value)
    }
}

// MARK: - Upstream provider

@available(Configuration 1.0, *)
extension CascadingProvider {
    /// An upstream provider of a cascading provider, with its own base scope & floors.
    public struct UpstreamProvider: Sendable {
        /// The provider to query.
        public var provider: any ConfigProvider

        /// The scopes that are prepended to every key that the provider is asked for (e.g.,
        /// `["tool"]`).
        public var baseScope: [String]

        /// The minimum number of scopes, not counting base scopes, that a key tried by the cascade
        /// keeps, unless the key's context overrides it.
        public var cascadeScopeFloor: CascadeScopeFloor

        /// The minimum number of scopes, counting base scopes, that a key tried by the cascade keeps,
        /// if the base scope is not empty, unless the key's context overrides it; `nil` uses
        /// ``cascadeScopeFloor``, so the cascade never removes a base scope.
        public var baseScopeCascadeScopeFloor: CascadeScopeFloor?

        /// Creates an upstream provider.
        ///
        /// - Parameters:
        ///   - provider: The provider to query.
        ///   - baseScope: The scopes that are prepended to every key that `provider` is asked for.
        ///   - cascadeScopeFloor: The minimum number of scopes, not counting base scopes, that a key
        ///     tried by the cascade keeps.
        ///   - baseScopeCascadeScopeFloor: The minimum number of scopes, counting base scopes, that a
        ///     key tried by the cascade keeps, if `baseScope` is not empty; `nil` uses
        ///     `cascadeScopeFloor`.
        public init(
            _ provider: any ConfigProvider,
            baseScope: [String] = [],
            cascadeScopeFloor: CascadeScopeFloor = 0,
            baseScopeCascadeScopeFloor: CascadeScopeFloor? = nil
        ) {
            self.provider = provider
            self.baseScope = baseScope
            self.cascadeScopeFloor = cascadeScopeFloor
            self.baseScopeCascadeScopeFloor = baseScopeCascadeScopeFloor
        }
    }
}

// MARK: - ConfigProvider

@available(Configuration 1.0, *)
extension CascadingProvider: ConfigProvider {
    // swift-format-ignore: AllPublicDeclarationsHaveDocumentation
    public var providerName: String {
        "CascadingProvider[providers: \(upstreams.map(\.provider.providerName).joined(separator: ", "))]"
    }

    // swift-format-ignore: AllPublicDeclarationsHaveDocumentation
    public func value(forKey key: AbsoluteConfigKey, type: ConfigType) throws -> LookupResult {
        try cascadingValue(of: cascadingLookups(forKey: key, upstreams: upstreams)) { lookup in
            try upstreams[lookup.upstreamIndex].provider.value(forKey: lookup.key, type: type)
        }
    }

    // swift-format-ignore: AllPublicDeclarationsHaveDocumentation
    public func fetchValue(forKey key: AbsoluteConfigKey, type: ConfigType) async throws -> LookupResult {
        var firstResult: LookupResult?
        for lookup in cascadingLookups(forKey: key, upstreams: upstreams) {
            let upstream = upstreams[lookup.upstreamIndex].provider
            let result = try await upstream.fetchValue(forKey: lookup.key, type: type)
            if result.value != nil {
                return result
            }
            firstResult = firstResult ?? result
        }
        // `upstreams` is never empty, and each upstream provider is asked for at least one key.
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
        // Ordered like a synchronous lookup.
        let targets = cascadingLookups(forKey: key, upstreams: upstreams)
            .map { lookup in
                WatchTarget(provider: upstreams[lookup.upstreamIndex].provider, key: lookup.key)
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
        CascadingSnapshot(upstreams: upstreams, snapshots: upstreams.map { $0.provider.snapshot() })
    }

    // swift-format-ignore: AllPublicDeclarationsHaveDocumentation
    public func watchSnapshot<Return: ~Copyable>(
        updatesHandler: (_ updates: ConfigUpdatesAsyncSequence<any ConfigSnapshot, Never>) async throws -> Return
    ) async throws -> Return {
        var updateSequences: [any (AsyncSequence<any ConfigSnapshot, Never> & Sendable)] = []
        updateSequences.reserveCapacity(upstreams.count)
        return try await withProvidersWatchingSnapshot(
            providers: .init(upstreams.map(\.provider)),
            updateSequences: &updateSequences
        ) { providerUpdateSequences in
            try await updatesHandler(
                .init(
                    combineLatestMany(providerUpdateSequences)
                        .map { [upstreams] in CascadingSnapshot(upstreams: upstreams, snapshots: $0) }
                )
            )
        }
    }
}

@available(Configuration 1.0, *)
extension CascadingProvider: CustomStringConvertible {
    // swift-format-ignore: AllPublicDeclarationsHaveDocumentation
    public var description: String {
        "CascadingProvider[providers: \(upstreams.map { String(describing: $0.provider) }.joined(separator: ", "))]"
    }
}

@available(Configuration 1.0, *)
extension CascadingProvider: CustomDebugStringConvertible {
    // swift-format-ignore: AllPublicDeclarationsHaveDocumentation
    public var debugDescription: String {
        "CascadingProvider[providers: \(upstreams.map { String(reflecting: $0.provider) }.joined(separator: ", "))]"
    }
}

// MARK: - Cascade context

@available(Configuration 1.0, *)
extension CascadingProvider {
    /// The entries of a key context that configure a cascade.
    struct CascadeContext {
        /// The cascade scope floor that overrides that of every upstream provider, if any.
        var cascadeScopeFloor: CascadeScopeFloor?

        /// The base scope cascade scope floor that overrides that of every upstream provider whose
        /// base scope is not empty, if any.
        var baseScopeCascadeScopeFloor: CascadeScopeFloor?

        /// The base scope that overrides that of every upstream provider whose base scope is not
        /// empty, if any; `[]` removes every base scope.
        var baseScope: [String]?
    }

    /// Removes every entry of the cascade context from `context`.
    ///
    /// - Parameter context: The key context, which keeps every other entry.
    /// - Returns: The cascade context that `context` held.
    @discardableResult
    static func removeCascadeContext(from context: inout [String: ConfigContextValue]) -> CascadeContext {
        let cascadeScopeFloor = CascadeScopeFloor(
            contextValue: context.removeValue(forKey: cascadeScopeFloorContextKey)
        )
        let baseScopeCascadeScopeFloor = CascadeScopeFloor(
            contextValue: context.removeValue(forKey: baseScopeCascadeScopeFloorContextKey)
        )
        let baseScopePrefix = "\(baseScopeContextKey)."
        let baseScopeEntries = context.filter { $0.key.hasPrefix(baseScopePrefix) }
        context = context.filter { !$0.key.hasPrefix(baseScopePrefix) }
        return .init(
            cascadeScopeFloor: cascadeScopeFloor,
            baseScopeCascadeScopeFloor: baseScopeCascadeScopeFloor,
            baseScope: baseScope(from: baseScopeEntries, prefix: baseScopePrefix)
        )
    }

    /// Returns the base scope that the indexed entries of a key context hold, or `nil` if they hold
    /// none, or if an entry is missing or has a value of another type.
    ///
    /// - Parameters:
    ///   - entries: The entries whose names start with `prefix`.
    ///   - prefix: The prefix of the names of the entries.
    /// - Returns: The base scope, if any.
    private static func baseScope(from entries: [String: ConfigContextValue], prefix: String) -> [String]? {
        guard case .int(let count) = entries["\(prefix)count"], count >= 0 else {
            return nil
        }
        let components = (0..<count)
            .compactMap { index in
                if case .string(let component) = entries["\(prefix)\(index)"] { component } else { nil }
            }
        return components.count == count ? components : nil
    }
}

// MARK: - Snapshot

/// A configuration snapshot that falls back to less specific keys when its upstream snapshots
/// have no value for the requested key.
@available(Configuration 1.0, *)
private struct CascadingSnapshot: ConfigSnapshot {
    /// The upstream providers whose snapshots these are, in precedence order, for their settings.
    var upstreams: [CascadingProvider.UpstreamProvider]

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
        try cascadingValue(of: cascadingLookups(forKey: key, upstreams: upstreams)) { lookup in
            try snapshots[lookup.upstreamIndex].value(forKey: lookup.key, type: type)
        }
    }
}

// MARK: - Lookups

/// One key that a cascading lookup asks one upstream provider for.
@available(Configuration 1.0, *)
private struct CascadingLookup {
    /// The index of the upstream provider.
    var upstreamIndex: Int

    /// The key, including the base scope of the upstream provider, without the cascade context.
    var key: AbsoluteConfigKey
}

/// Returns every key that a cascading lookup of `key` tries, from the most specific step to the
/// least, and in precedence order within each step.
///
/// Each step removes one more scope from the key of every upstream provider, and an upstream
/// provider tries no key that has fewer scopes than its own floor, so upstream providers whose base
/// scopes differ in length still try their keys in order of specificity (e.g., for `pager`, with
/// base scope cascade scope floor `0`, & base scopes `["tool"]` & `["org", "tool"]`: `tool.pager`,
/// `org.tool.pager`, `pager`, `org.pager`, then `pager`).
/// - Parameters:
///   - key: The requested key, whose context may hold the cascade context.
///   - upstreams: The upstream providers, in precedence order.
/// - Returns: Every key to try, each with the index of its upstream provider.
@available(Configuration 1.0, *)
private func cascadingLookups(
    forKey key: AbsoluteConfigKey,
    upstreams: [CascadingProvider.UpstreamProvider]
) -> [CascadingLookup] {
    var context = key.context
    let cascadeContext = CascadingProvider.removeCascadeContext(from: &context)
    guard let name = key.components.last else {
        return upstreams.indices.map { .init(upstreamIndex: $0, key: .init(key.components, context: context)) }
    }
    let scope = key.components.dropLast()
    // Could change: 1 floor for every upstream provider, if each upstream provider that needs another
    // floor goes in another `CascadingProvider`, which then also cascades only after this one finds nothing
    let plans = upstreams.map { upstream in
        let baseScope = upstream.baseScope.isEmpty ? [] : cascadeContext.baseScope ?? upstream.baseScope
        let fullScope = baseScope + scope
        let floor =
            if !baseScope.isEmpty,
                let baseScopeFloor = cascadeContext.baseScopeCascadeScopeFloor ?? upstream.baseScopeCascadeScopeFloor
            {
                baseScopeFloor
            } else {
                (cascadeContext.cascadeScopeFloor ?? upstream.cascadeScopeFloor).increased(by: baseScope.count)
            }
        return (scope: fullScope, floor: Swift.min(floor.rawValue, fullScope.count))
    }
    let stepCount = plans.map { $0.scope.count - $0.floor }.max() ?? 0
    return (0...stepCount)
        .flatMap { step in
            plans.enumerated()
                .compactMap { upstreamIndex, plan in
                    let depth = plan.scope.count - step
                    guard depth >= plan.floor else {
                        return nil
                    }
                    return .init(
                        upstreamIndex: upstreamIndex,
                        key: .init(.init(plan.scope.prefix(depth)) + [name], context: context)
                    )
                }
        }
}

/// Resolves a value by trying every lookup, in order.
/// - Parameters:
///   - lookups: The lookups to try, in order. Must not be empty.
///   - lookUp: A closure that runs a lookup.
/// - Returns: The first non-nil lookup result, or the most specific nil lookup result if no lookup
///   finds a value.
/// - Throws: The first error thrown by the closure.
@available(Configuration 1.0, *)
private func cascadingValue(
    of lookups: [CascadingLookup],
    lookUp: (_ lookup: CascadingLookup) throws -> LookupResult
) throws -> LookupResult {
    var firstResult: LookupResult?
    for lookup in lookups {
        let result = try lookUp(lookup)
        if result.value != nil {
            return result
        }
        firstResult = firstResult ?? result
    }
    // There is at least one upstream provider, and each one is asked for at least one key.
    return firstResult!
}

/// An upstream provider paired with the key to watch on it.
@available(Configuration 1.0, *)
private struct WatchTarget: Sendable {
    /// The upstream provider to watch.
    var provider: any ConfigProvider

    /// The key to watch on the provider.
    var key: AbsoluteConfigKey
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

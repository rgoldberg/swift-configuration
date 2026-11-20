//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftConfiguration open source project
//
// Copyright (c) 2025 Apple Inc. and the SwiftConfiguration project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftConfiguration project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

@available(Configuration 1.0, *)
extension ConfigProvider {
    /// Creates a new prefixed configuration provider.
    ///
    /// - Parameter: prefix: The configuration key to prepend to all configuration keys.
    /// - Returns: A provider which prefixes keys with the given prefix.
    public func prefixKeys(with prefix: ConfigKey) -> KeyMappingProvider<Self> {
        KeyMappingProvider(upstream: self) { key in
            key.prepending(prefix)
        }
    }

    /// Creates a new configuration provider where each key is rewritten by the given closure.
    ///
    /// - Parameter transform: The closure applied to each key before a lookup.
    /// - Returns: A provider which maps keys using the provided transformation function.
    public func mapKeys(
        _ transform: @Sendable @escaping (_ key: AbsoluteConfigKey) -> AbsoluteConfigKey
    ) -> KeyMappingProvider<Self> {
        KeyMappingProvider(upstream: self, keyMapper: transform)
    }

    /// Creates a new configuration provider that removes the cascade context from the context of each
    /// key before a lookup.
    ///
    /// The cascade context (the cascade scope floor, the base scope cascade scope floor & the base
    /// scope) is only meaningful to ``CascadingProvider``, which removes it before it queries its own
    /// upstream providers. Every other provider in the same ``ConfigReader`` receives the key with the
    /// cascade context still in its context, which can change the result of a provider that uses the
    /// context: ``InMemoryProvider``, for example, only returns a value whose key has the same context.
    ///
    /// Apply this method to every provider that you combine with a ``CascadingProvider`` without
    /// passing it to that ``CascadingProvider``, even one that ignores the context today, so that
    /// lookups keep working if the provider starts to use the context:
    ///
    /// ```swift
    /// let config = ConfigReader(providers: [
    ///     overridesProvider.ignoringCascadeContext(),
    ///     CascadingProvider(providers: [.init(envProvider), .init(fileProvider)]),
    /// ])
    ///
    /// // The overrides provider looks up "a.setting" with an empty context.
    /// let value = config.string(
    ///     forKey: ConfigKey("a.setting", context: [CascadingProvider.cascadeScopeFloorContextKey: 1])
    /// )
    /// ```
    ///
    /// - Returns: A provider which removes the cascade context from the context of each key.
    public func ignoringCascadeContext() -> KeyMappingProvider<Self> {
        KeyMappingProvider(upstream: self) { key in
            var key = key
            CascadingProvider.removeCascadeContext(from: &key.context)
            return key
        }
    }
}

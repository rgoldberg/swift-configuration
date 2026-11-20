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

import Testing
import Synchronization
import ConfigurationTesting
import ConfigurationTestingInternal
@testable import Configuration

struct CascadingProviderTests {

    // MARK: - Get

    @available(Configuration 1.0, *)
    @Test func getValuePrefersMostSpecificKey() throws {
        let provider = CascadingProvider(
            providers: [
                .init(
                    InMemoryProvider(values: ["a.b.setting": "specific", "a.setting": "middle", "setting": "general"])
                )
            ]
        )
        let result = try provider.value(forKey: ["a", "b", "setting"], type: .string)
        #expect(try result.value?.content.asString == "specific")
        #expect(result.encodedKey == "a.b.setting")
    }

    @available(Configuration 1.0, *)
    @Test func getValueCascadesToLessSpecificKeys() throws {
        let provider = CascadingProvider(
            providers: [.init(InMemoryProvider(values: ["a.setting": "middle", "setting": "general"]))]
        )

        let middleResult = try provider.value(forKey: ["a", "b", "c", "setting"], type: .string)
        #expect(try middleResult.value?.content.asString == "middle")
        #expect(middleResult.encodedKey == "a.setting")

        let generalResult = try provider.value(forKey: ["x", "setting"], type: .string)
        #expect(try generalResult.value?.content.asString == "general")
        #expect(generalResult.encodedKey == "setting")
    }

    @available(Configuration 1.0, *)
    @Test func getValueOnlyRemovesInnermostScopes() throws {
        // "b.setting" is not a cascading key of "a.b.setting", whose scopes are removed from the inside out.
        let provider = CascadingProvider(providers: [.init(InMemoryProvider(values: ["b.setting": "unrelated"]))])
        let result = try provider.value(forKey: ["a", "b", "setting"], type: .string)
        #expect(result.value == nil)
        #expect(result.encodedKey == "a.b.setting")
    }

    @available(Configuration 1.0, *)
    @Test func getValueKeySpecificityOverProviderOrder() throws {
        let provider = CascadingProvider(
            providers: [
                .init(InMemoryProvider(name: "first", values: ["setting": "first general"])),
                .init(InMemoryProvider(name: "second", values: ["a.setting": "second specific"])),
            ]
        )
        let result = try provider.value(forKey: ["a", "setting"], type: .string)
        #expect(try result.value?.content.asString == "second specific")
    }

    @available(Configuration 1.0, *)
    @Test func getValueProviderOrderWithinKey() throws {
        let provider = CascadingProvider(
            providers: [
                .init(InMemoryProvider(name: "first", values: ["setting": "first"])),
                .init(InMemoryProvider(name: "second", values: ["setting": "second"])),
            ]
        )
        let result = try provider.value(forKey: ["a", "setting"], type: .string)
        #expect(try result.value?.content.asString == "first")
    }

    @available(Configuration 1.0, *)
    @Test func getValueErrorHaltsCascading() throws {
        let provider = CascadingProvider(
            providers: [
                .init(FailingProvider(failingKey: ["a", "setting"])),
                .init(InMemoryProvider(values: ["setting": "unreachable"])),
            ]
        )
        #expect(throws: FailingProvider.TestError.self) {
            try provider.value(forKey: ["a", "setting"], type: .string)
        }
    }

    // MARK: - Cascade scope floor

    @available(Configuration 1.0, *)
    @Test(
        arguments: [
            (nil, "one scope"),
            (-1, "one scope"),
            (0, "one scope"),
            (1, "one scope"),
            (2, nil),
            (3, nil),
            (4, nil),
        ] as [(Int?, String?)]
    )
    func scopeFloorLimitsCascade(scopeFloor: Int?, expected: String?) throws {
        // The only value is at a key with 1 scope, so the lookup finds it unless the floor is above 1.
        let provider = CascadingProvider(providers: [.init(InMemoryProvider(values: ["a.setting": "one scope"]))])
        let context: [String: ConfigContextValue] =
            scopeFloor.map { [CascadingProvider.cascadeScopeFloorContextKey: .int($0)] } ?? [:]
        let key = AbsoluteConfigKey(["a", "b", "c", "setting"], context: context)
        #expect(try provider.value(forKey: key, type: .string).value?.content.asString == expected)
        #expect(try provider.snapshot().value(forKey: key, type: .string).value?.content.asString == expected)
    }

    @available(Configuration 1.0, *)
    @Test func scopeFloorIgnoredUnlessInteger() throws {
        let provider = CascadingProvider(providers: [.init(InMemoryProvider(values: ["setting": "general"]))])
        let key = AbsoluteConfigKey(["a", "setting"], context: [CascadingProvider.cascadeScopeFloorContextKey: "1"])
        #expect(try provider.value(forKey: key, type: .string).value?.content.asString == "general")
    }

    @available(Configuration 1.0, *)
    @Test func scopeFloorRemovedFromUpstreamContext() throws {
        let upstream = ContextRecordingProvider()
        let provider = CascadingProvider(providers: [.init(upstream)])
        let key = AbsoluteConfigKey(
            ["a", "setting"],
            context: CascadingProvider.baseScopeContext(["tool"])
                .merging([
                    CascadingProvider.cascadeScopeFloorContextKey: 1,
                    CascadingProvider.baseScopeCascadeScopeFloorContextKey: 0,
                    "environment": "production",
                ]) { $1 }
        )
        _ = try provider.value(forKey: key, type: .string)
        #expect(upstream.contexts.withLock { $0 } == [["environment": "production"]])
    }

    @available(Configuration 1.0, *)
    @Test func scopeFloorThroughReader() throws {
        let config = ConfigReader(
            provider: CascadingProvider(providers: [.init(InMemoryProvider(values: ["setting": "general"]))])
        )
        #expect(config.string(forKey: "a.setting") == "general")
        let limitedKey = ConfigKey("a.setting", context: [CascadingProvider.cascadeScopeFloorContextKey: 1])
        #expect(config.string(forKey: limitedKey) == nil)
    }

    @available(Configuration 1.0, *)
    @Test func scopeFloorLimitsFetch() async throws {
        let provider = CascadingProvider(providers: [.init(InMemoryProvider(values: ["setting": "general"]))])
        let key = AbsoluteConfigKey(["a", "b", "setting"], context: [CascadingProvider.cascadeScopeFloorContextKey: 1])
        let result = try await provider.fetchValue(forKey: key, type: .string)
        #expect(result.value == nil)
        #expect(result.encodedKey == "a.b.setting")
    }

    @available(Configuration 1.0, *)
    @Test func scopeFloorLimitsWatch() async throws {
        let upstream = MutableInMemoryProvider(initialValues: ["setting": "general"])
        let provider = CascadingProvider(providers: [.init(upstream)])
        let key = AbsoluteConfigKey(["a", "b", "setting"], context: [CascadingProvider.cascadeScopeFloorContextKey: 1])
        try await withThrowingTaskGroup(of: Void.self) { group in
            let future1 = TestFuture<String?>(name: "future1")
            let future2 = TestFuture<String?>(name: "future2")
            group.addTask {
                try await provider.watchValue(forKey: key, type: .string) { updates in
                    var iterator = updates.makeAsyncIterator()
                    try await future1.fulfill(iterator.next()?.get().value?.content.asString)
                    try await future2.fulfill(iterator.next()?.get().value?.content.asString)
                }
            }
            // "setting" has fewer scopes than the floor, so its value is not found.
            await #expect(future1.value == nil)

            upstream.setValue("middle", forKey: "a.setting")
            await #expect(future2.value == "middle")
            try await group.waitForAll()
        }
    }

    @available(Configuration 1.0, *)
    @Test func upstreamScopeFloorLimitsOnlyItsUpstream() throws {
        let provider = CascadingProvider(
            providers: [
                .init(InMemoryProvider(name: "floored", values: ["setting": "floored"]), cascadeScopeFloor: 1),
                .init(InMemoryProvider(name: "full", values: ["setting": "full"])),
            ]
        )
        #expect(try provider.value(forKey: ["a", "setting"], type: .string).value?.content.asString == "full")
    }

    @available(Configuration 1.0, *)
    @Test func contextScopeFloorOverridesUpstreamScopeFloor() throws {
        let provider = CascadingProvider(
            providers: [.init(InMemoryProvider(values: ["setting": "general"]), cascadeScopeFloor: .noCascading)]
        )
        let key = AbsoluteConfigKey(["a", "setting"], context: [CascadingProvider.cascadeScopeFloorContextKey: 0])
        #expect(try provider.value(forKey: key, type: .string).value?.content.asString == "general")
    }

    // MARK: - Base scope

    @available(Configuration 1.0, *)
    @Test func baseScopeIsPrependedButNeverRemovedByDefault() throws {
        let upstream = KeyRecordingProvider()
        let provider = CascadingProvider(providers: [
            .init(upstream, baseScope: ["tool"]), .init(KeyRecordingProvider()),
        ])
        _ = try provider.value(forKey: ["install", "limit"], type: .string)
        #expect(upstream.keys.withLock { $0 } == ["tool.install.limit", "tool.limit"])
    }

    @available(Configuration 1.0, *)
    @Test func lookupsInterleaveUpstreamsByStep() throws {
        let recorder = KeyRecordingProvider()
        let provider = CascadingProvider(
            providers: [
                .init(recorder, baseScope: ["tool"], baseScopeCascadeScopeFloor: 0),
                .init(recorder, baseScope: ["org", "tool"], baseScopeCascadeScopeFloor: 0),
            ]
        )
        _ = try provider.value(forKey: ["pager"], type: .string)
        #expect(recorder.keys.withLock { $0 } == ["tool.pager", "org.tool.pager", "pager", "org.pager", "pager"])
    }

    @available(Configuration 1.0, *)
    @Test(
        arguments: [
            (nil, ["tool.install.limit", "tool.limit"]),
            (0, ["tool.install.limit", "tool.limit", "limit"]),
            (1, ["tool.install.limit", "tool.limit"]),
            (2, ["tool.install.limit"]),
        ] as [(Int?, [String])]
    )
    func baseScopeCascadeScopeFloorCountsBaseScope(floor: Int?, expected: [String]) throws {
        let recorder = KeyRecordingProvider()
        let provider = CascadingProvider(providers: [.init(recorder, baseScope: ["tool"])])
        let context: [String: ConfigContextValue] =
            floor.map { [CascadingProvider.baseScopeCascadeScopeFloorContextKey: .int($0)] } ?? [:]
        _ = try provider.value(forKey: .init(["install", "limit"], context: context), type: .string)
        #expect(recorder.keys.withLock { $0 } == expected)
    }

    @available(Configuration 1.0, *)
    @Test func baseScopeCascadeScopeFloorIgnoredWithoutBaseScope() throws {
        let recorder = KeyRecordingProvider()
        let provider = CascadingProvider(providers: [
            .init(recorder, cascadeScopeFloor: 1, baseScopeCascadeScopeFloor: 0)
        ])
        _ = try provider.value(forKey: ["install", "limit"], type: .string)
        #expect(recorder.keys.withLock { $0 } == ["install.limit"])
    }

    @available(Configuration 1.0, *)
    @Test(
        arguments: [
            ([], ["pager"], ["pager"]),
            (["git"], ["git.pager"], ["pager"]),
        ] as [([String], [String], [String])]
    )
    func baseScopeContextOverridesOnlyNonEmptyBaseScopes(
        baseScope: [String],
        expectedScoped: [String],
        expectedUnscoped: [String]
    ) throws {
        let scoped = KeyRecordingProvider()
        let unscoped = KeyRecordingProvider()
        let provider = CascadingProvider(providers: [.init(scoped, baseScope: ["tool"]), .init(unscoped)])
        _ = try provider.value(
            forKey: .init(["pager"], context: CascadingProvider.baseScopeContext(baseScope)),
            type: .string
        )
        #expect(scoped.keys.withLock { $0 } == expectedScoped)
        #expect(unscoped.keys.withLock { $0 } == expectedUnscoped)
    }

    @available(Configuration 1.0, *)
    @Test func invalidBaseScopeContextIsIgnored() throws {
        let recorder = KeyRecordingProvider()
        let provider = CascadingProvider(providers: [.init(recorder, baseScope: ["tool"])])
        // The base scope claims 2 components, but has only 1.
        let context: [String: ConfigContextValue] = ["baseScope.count": 2, "baseScope.0": "git"]
        _ = try provider.value(forKey: .init(["pager"], context: context), type: .string)
        #expect(recorder.keys.withLock { $0 } == ["tool.pager"])
    }

    @available(Configuration 1.0, *)
    @Test func baseScopeContextEntries() {
        #expect(CascadingProvider.baseScopeContext([]) == ["baseScope.count": 0])
        #expect(
            CascadingProvider.baseScopeContext(["org", "tool"])
                == ["baseScope.count": 2, "baseScope.0": "org", "baseScope.1": "tool"]
        )
    }

    @available(Configuration 1.0, *)
    @Test func scopeFloorStopsAtNoCascading() throws {
        let recorder = KeyRecordingProvider()
        let provider = CascadingProvider(providers: [
            .init(recorder, baseScope: ["tool"], cascadeScopeFloor: .noCascading)
        ])
        _ = try provider.value(forKey: ["install", "limit"], type: .string)
        #expect(recorder.keys.withLock { $0 } == ["tool.install.limit"])
    }

    @available(Configuration 1.0, *)
    @Test func cascadeScopeFloorRawValue() {
        #expect(CascadingProvider.CascadeScopeFloor(rawValue: 1) == 1)
        #expect(CascadingProvider.CascadeScopeFloor(rawValue: -1) == nil)
        #expect(CascadingProvider.CascadeScopeFloor.noCascading.rawValue == .max)
    }

    // MARK: - Fetch

    @available(Configuration 1.0, *)
    @Test func fetchValueCascades() async throws {
        let provider = CascadingProvider(
            providers: [
                .init(InMemoryProvider(name: "first", values: ["setting": "first general"])),
                .init(InMemoryProvider(name: "second", values: ["a.setting": "second specific"])),
            ]
        )

        let specificResult = try await provider.fetchValue(forKey: ["a", "b", "setting"], type: .string)
        #expect(try specificResult.value?.content.asString == "second specific")
        #expect(specificResult.encodedKey == "a.setting")

        let absentResult = try await provider.fetchValue(forKey: ["a", "other"], type: .string)
        #expect(absentResult.value == nil)
        #expect(absentResult.encodedKey == "a.other")
    }

    // MARK: - Snapshot

    @available(Configuration 1.0, *)
    @Test func snapshotCascades() throws {
        let provider = CascadingProvider(
            providers: [
                .init(InMemoryProvider(name: "first", values: ["setting": "first general"])),
                .init(InMemoryProvider(name: "second", values: ["a.setting": "second specific"])),
            ]
        )
        let snapshot = provider.snapshot()
        #expect(snapshot.providerName == provider.providerName)

        let specificResult = try snapshot.value(forKey: ["a", "b", "setting"], type: .string)
        #expect(try specificResult.value?.content.asString == "second specific")

        let generalResult = try snapshot.value(forKey: ["x", "setting"], type: .string)
        #expect(try generalResult.value?.content.asString == "first general")
    }

    // MARK: - Watch

    @available(Configuration 1.0, *)
    @Test func watchValueCascades() async throws {
        let upstream = MutableInMemoryProvider(initialValues: ["setting": "general"])
        let provider = CascadingProvider(providers: [.init(upstream)])
        try await withThrowingTaskGroup(of: Void.self) { group in
            let future1 = TestFuture<String?>(name: "future1")
            let future2 = TestFuture<String?>(name: "future2")
            group.addTask {
                try await provider.watchValue(forKey: ["a", "setting"], type: .string) { updates in
                    var iterator = updates.makeAsyncIterator()
                    try await future1.fulfill(iterator.next()?.get().value?.content.asString)
                    try await future2.fulfill(iterator.next()?.get().value?.content.asString)
                }
            }
            await #expect(future1.value == "general")

            upstream.setValue("specific", forKey: "a.setting")
            await #expect(future2.value == "specific")
            try await group.waitForAll()
        }
    }

    @available(Configuration 1.0, *)
    @Test func watchValueKeySpecificityOverProviderOrder() async throws {
        let first = MutableInMemoryProvider(name: "first", initialValues: ["setting": "first general"])
        let second = MutableInMemoryProvider(name: "second", initialValues: [:])
        let provider = CascadingProvider(providers: [.init(first), .init(second)])
        try await withThrowingTaskGroup(of: Void.self) { group in
            let future1 = TestFuture<String?>(name: "future1")
            let future2 = TestFuture<String?>(name: "future2")
            let future3 = TestFuture<String?>(name: "future3")
            group.addTask {
                try await provider.watchValue(forKey: ["a", "setting"], type: .string) { updates in
                    var iterator = updates.makeAsyncIterator()
                    try await future1.fulfill(iterator.next()?.get().value?.content.asString)
                    try await future2.fulfill(iterator.next()?.get().value?.content.asString)
                    try await future3.fulfill(iterator.next()?.get().value?.content.asString)
                }
            }
            await #expect(future1.value == "first general")

            // The second provider's specific value beats the first provider's general value.
            second.setValue("second specific", forKey: "a.setting")
            await #expect(future2.value == "second specific")

            // Within one key, the first provider's value beats the second provider's value.
            first.setValue("first specific", forKey: "a.setting")
            await #expect(future3.value == "first specific")
            try await group.waitForAll()
        }
    }

    @available(Configuration 1.0, *)
    @Test func watchSnapshotCascades() async throws {
        let upstream = MutableInMemoryProvider(initialValues: ["setting": "general"])
        let provider = CascadingProvider(providers: [.init(upstream)])
        try await withThrowingTaskGroup(of: Void.self) { group in
            let future1 = TestFuture<String?>(name: "future1")
            let future2 = TestFuture<String?>(name: "future2")
            group.addTask {
                try await provider.watchSnapshot { updates in
                    var iterator = updates.makeAsyncIterator()
                    let key: AbsoluteConfigKey = ["a", "setting"]
                    try await future1.fulfill(
                        iterator.next()?.value(forKey: key, type: .string).value?.content.asString
                    )
                    try await future2.fulfill(
                        iterator.next()?.value(forKey: key, type: .string).value?.content.asString
                    )
                }
            }
            await #expect(future1.value == "general")

            upstream.setValue("specific", forKey: "a.setting")
            await #expect(future2.value == "specific")
            try await group.waitForAll()
        }
    }

    // MARK: - Combining

    @available(Configuration 1.0, *)
    @Test func laterProviderConsultedAfterWholeCascade() throws {
        let config = ConfigReader(
            providers: [
                CascadingProvider(providers: [.init(InMemoryProvider(name: "primary", values: ["setting": "primary"]))]
                ),
                CascadingProvider(
                    providers: [
                        .init(
                            InMemoryProvider(name: "later", values: ["a.setting": "later specific", "other": "later"])
                        )
                    ]
                ),
            ]
        )
        // The primary cascade's general value beats the later provider's specific value.
        #expect(config.string(forKey: "a.setting") == "primary")
        // The later provider cascades by itself once the primary cascade finds nothing.
        #expect(config.string(forKey: "a.b.other") == "later")
    }

    // MARK: - Compatibility

    @available(Configuration 1.0, *)
    @Test func compat() async throws {
        let upstream = InMemoryProvider(
            name: "test",
            values: [
                "string": "Hello",
                "other.string": "Other Hello",
                "int": 42,
                "other.int": 24,
                "double": 3.14,
                "other.double": 2.72,
                "bool": true,
                "other.bool": false,
                "bytes": ConfigValue(.magic, isSecret: false),
                "other.bytes": ConfigValue(.magic2, isSecret: false),
                "stringy.array": ConfigValue(["Hello", "World"], isSecret: false),
                "other.stringy.array": ConfigValue(["Hello", "Swift"], isSecret: false),
                "inty.array": ConfigValue([42, 24], isSecret: false),
                "other.inty.array": ConfigValue([16, 32], isSecret: false),
                "doubly.array": ConfigValue([3.14, 2.72], isSecret: false),
                "other.doubly.array": ConfigValue([0.9, 1.8], isSecret: false),
                "booly.array": ConfigValue([true, false], isSecret: false),
                "other.booly.array": ConfigValue([false, true, true], isSecret: false),
                "byteChunky.array": ConfigValue([.magic, .magic2], isSecret: false),
                "other.byteChunky.array": ConfigValue([.magic, .magic2, .magic], isSecret: false),
            ]
        )

        // The compat test expects no value for keys like "absent.string", which a cascade would find
        // at "string", so give every key a cascade scope floor that prevents cascading.
        let provider = CascadingProvider(providers: [.init(upstream, cascadeScopeFloor: .noCascading)])
        try await ProviderCompatTest(provider: provider).runTest()
    }

    // MARK: - Descriptions

    @available(Configuration 1.0, *)
    @Test func providerName() {
        let provider = CascadingProvider(
            providers: [
                .init(InMemoryProvider(name: "first", values: [:])),
                .init(InMemoryProvider(name: "second", values: [:])),
            ]
        )
        #expect(
            provider.providerName == "CascadingProvider[providers: InMemoryProvider[first], InMemoryProvider[second]]"
        )
    }

    @available(Configuration 1.0, *)
    @Test func description() {
        let provider = CascadingProvider(providers: [.init(InMemoryProvider(name: "first", values: [:]))])
        #expect(provider.description == "CascadingProvider[providers: InMemoryProvider[first, 0 values]]")
    }
}

/// An upstream provider that records every key that it is asked for, in dot notation, and has no values.
@available(Configuration 1.0, *)
private final class KeyRecordingProvider: ConfigProvider {
    /// The keys looked up so far, in lookup order.
    let keys: Mutex<[String]> = .init([])

    var providerName: String { "KeyRecordingProvider" }

    func value(forKey key: AbsoluteConfigKey, type: ConfigType) throws -> LookupResult {
        let encodedKey = key.components.joined(separator: ".")
        keys.withLock { $0.append(encodedKey) }
        return .init(encodedKey: encodedKey, value: nil)
    }

    func fetchValue(forKey key: AbsoluteConfigKey, type: ConfigType) async throws -> LookupResult {
        try value(forKey: key, type: type)
    }

    func watchValue<Return: ~Copyable>(
        forKey key: AbsoluteConfigKey,
        type: ConfigType,
        updatesHandler: (
            _ updates: ConfigUpdatesAsyncSequence<Result<LookupResult, any Error>, Never>
        ) async throws -> Return
    ) async throws -> Return {
        try await watchValueFromValue(forKey: key, type: type, updatesHandler: updatesHandler)
    }

    func snapshot() -> any ConfigSnapshot {
        InMemoryProvider(values: [:]).snapshot()
    }

    func watchSnapshot<Return: ~Copyable>(
        updatesHandler: (_ updates: ConfigUpdatesAsyncSequence<any ConfigSnapshot, Never>) async throws -> Return
    ) async throws -> Return {
        try await watchSnapshotFromSnapshot(updatesHandler: updatesHandler)
    }
}

/// An upstream provider that records the context of every key that it is asked for, and has no values.
@available(Configuration 1.0, *)
private final class ContextRecordingProvider: ConfigProvider {
    /// The contexts of the keys looked up so far, in lookup order.
    let contexts: Mutex<[[String: ConfigContextValue]]> = .init([])

    var providerName: String { "ContextRecordingProvider" }

    func value(forKey key: AbsoluteConfigKey, type: ConfigType) throws -> LookupResult {
        contexts.withLock { $0.append(key.context) }
        return LookupResult(encodedKey: key.description, value: nil)
    }

    func fetchValue(forKey key: AbsoluteConfigKey, type: ConfigType) async throws -> LookupResult {
        try value(forKey: key, type: type)
    }

    func watchValue<Return: ~Copyable>(
        forKey key: AbsoluteConfigKey,
        type: ConfigType,
        updatesHandler: (
            _ updates: ConfigUpdatesAsyncSequence<Result<LookupResult, any Error>, Never>
        ) async throws -> Return
    ) async throws -> Return {
        try await watchValueFromValue(forKey: key, type: type, updatesHandler: updatesHandler)
    }

    func snapshot() -> any ConfigSnapshot {
        InMemoryProvider(values: [:]).snapshot()
    }

    func watchSnapshot<Return: ~Copyable>(
        updatesHandler: (_ updates: ConfigUpdatesAsyncSequence<any ConfigSnapshot, Never>) async throws -> Return
    ) async throws -> Return {
        try await watchSnapshotFromSnapshot(updatesHandler: updatesHandler)
    }
}

/// An upstream provider that throws for one key and has no value for any other.
@available(Configuration 1.0, *)
private struct FailingProvider: ConfigProvider {
    struct TestError: Error {}

    /// The key whose lookups throw.
    var failingKey: AbsoluteConfigKey

    var providerName: String { "FailingProvider" }

    func value(forKey key: AbsoluteConfigKey, type: ConfigType) throws -> LookupResult {
        if key == failingKey {
            throw TestError()
        }
        return LookupResult(encodedKey: key.description, value: nil)
    }

    func fetchValue(forKey key: AbsoluteConfigKey, type: ConfigType) async throws -> LookupResult {
        try value(forKey: key, type: type)
    }

    func watchValue<Return: ~Copyable>(
        forKey key: AbsoluteConfigKey,
        type: ConfigType,
        updatesHandler: (
            _ updates: ConfigUpdatesAsyncSequence<Result<LookupResult, any Error>, Never>
        ) async throws -> Return
    ) async throws -> Return {
        try await watchValueFromValue(forKey: key, type: type, updatesHandler: updatesHandler)
    }

    func snapshot() -> any ConfigSnapshot {
        InMemoryProvider(values: [:]).snapshot()
    }

    func watchSnapshot<Return: ~Copyable>(
        updatesHandler: (_ updates: ConfigUpdatesAsyncSequence<any ConfigSnapshot, Never>) async throws -> Return
    ) async throws -> Return {
        try await watchSnapshotFromSnapshot(updatesHandler: updatesHandler)
    }
}

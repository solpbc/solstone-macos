// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import MacTestSupport
import Testing
@testable import solstone

struct TakeoutPhotosTransportTests {
    @Test func pairedRoutesAndBounds() async throws {
        let store = ObserverURLProtocolStore()
        let link = BoundedLoopbackClient.makeSession(
            configuration: observerURLProtocolConfiguration(store: store)
        )
        defer { link.invalidateAndCancel() }
        let client = UploadClient()
        let body = Data(#"{"version":1,"action":{"op":"seal"}}"#.utf8)
        await #expect(throws: UploadError.self) {
            _ = try await client.takeoutPhotosExchange(
                port: 9999, body: body, isCurrent: { false }, connection: link
            )
        }
        #expect(store.snapshotRequests().isEmpty)
        store.enqueue(statusCode: 200, body: "{}")
        let catalog = try await client.takeoutPhotosExchange(
            port: 9999, body: nil, isCurrent: { true }, connection: link
        )
        #expect(catalog.status == 200)
        let large = String(repeating: " ", count: 1024 * 128) + "{}"
        for status in [200, 307, 503] {
            store.enqueue(statusCode: status, body: large)
            let reply = try await client.takeoutPhotosExchange(
                port: 9999, body: body, isCurrent: { true }, connection: link
            )
            #expect(reply.status == status)
            #expect(reply.data.count == large.utf8.count)
        }
        let requests = store.snapshotRequests()
        #expect(requests.count == 4)
        #expect(requests.first?.url?.path == "/app/sources/api/catalog")
        for request in requests.dropFirst() {
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/app/devices/takeout-photos")
            #expect(request.url?.host == "127.0.0.1")
            #expect(request.value(forHTTPHeaderField: "Cookie") != nil)
        }
        store.enqueue(statusCode: 200, body: String(repeating: " ", count: 2 * 1024 * 1024 + 1))
        await #expect(throws: BoundedLoopbackClientError.self) {
            _ = try await client.takeoutPhotosExchange(
                port: 9999, body: body, isCurrent: { true }, connection: link
            )
        }
    }
}

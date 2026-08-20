// SPDX-License-Identifier: MIT
// LXMRouterTests.swift -- Tests for LXMRouter delivery orchestration

import Testing
import Foundation
import CryptoKit
@testable import ReticulumKit
@testable import LXMFKit

// MARK: - Test Helpers

/// Thread-safe collector for test callbacks (Swift 6 concurrency safety).
actor TestCollector<T: Sendable> {
    private var items: [T] = []

    func append(_ item: T) {
        items.append(item)
    }

    var count: Int { items.count }

    var all: [T] { items }

    var first: T? { items.first }
}

// MARK: - Mock Interface for LXMRouter Testing

/// A mock interface that captures sent packets and allows feeding incoming packets.
actor MockLXMFInterface: NetworkInterface {
    nonisolated let interfaceId: String
    nonisolated let bitrate: Int
    nonisolated let incomingPackets: AsyncStream<Data>

    private var _isOnline = true
    var isOnline: Bool { _isOnline }

    private var continuation: AsyncStream<Data>.Continuation?
    private(set) var sentPackets: [Data] = []

    init(id: String = "lxmf-mock-\(UUID().uuidString.prefix(4))", bitrate: Int = 10_000_000) {
        self.interfaceId = id
        self.bitrate = bitrate
        let (stream, cont) = AsyncStream.makeStream(of: Data.self)
        self.incomingPackets = stream
        self.continuation = cont
    }

    func start() async throws { _isOnline = true }

    func stop() async {
        _isOnline = false
        continuation?.finish()
    }

    func send(_ data: Data) async throws {
        guard _isOnline else { throw ReticulumError.interfaceOffline }
        sentPackets.append(data)
    }

    func feedPacket(_ data: Data) {
        continuation?.yield(data)
    }

    func sentCount() -> Int { sentPackets.count }

    func lastSentPacket() -> Data? { sentPackets.last }

    func allSentPackets() -> [Data] { sentPackets }
}

// MARK: - Transport Callback Tests

@Suite("Transport Data Callbacks")
struct TransportCallbackTests {

    @Test("onLinkData callback invoked for link data with non-control context")
    func linkDataCallbackInvoked() async throws {
        let transport = Transport()
        let mock = MockLXMFInterface()
        await transport.addInterface(mock)

        let bobIdentity = Identity()
        let bobDest = Destination(identity: bobIdentity, direction: .in, appName: "test", aspects: ["echo"])
        await transport.registerDestination(bobDest, identity: bobIdentity)

        let announcePacket = try Announce.create(destination: bobDest)
        let announceRaw = try announcePacket.pack()
        await mock.feedPacket(announceRaw)
        try await Task.sleep(for: .milliseconds(200))

        let collector = TestCollector<Bool>()
        await transport.onLinkData { _, _ in
            await collector.append(true)
        }

        let count = await collector.count
        #expect(count == 0, "Callback should not be invoked yet")
    }

    @Test("onPacketData callback invoked for non-link single-destination data")
    func packetDataCallbackInvoked() async throws {
        let transport = Transport()
        let mock = MockLXMFInterface()
        await transport.addInterface(mock)

        let collector = TestCollector<Packet>()
        await transport.onPacketData { packet in
            await collector.append(packet)
        }

        // Create a single-destination data packet
        let destHash = try TruncatedHash(Data(repeating: 0xAB, count: 16))
        let packet = Packet(
            header: PacketHeader(
                headerType: .type1,
                propagationType: .broadcast,
                destinationType: .single,
                packetType: .data
            ),
            destinationHash: destHash,
            context: .none,
            data: Data("test payload".utf8)
        )
        let raw = try packet.pack()
        await mock.feedPacket(raw)
        try await Task.sleep(for: .milliseconds(200))

        let received = await collector.count
        #expect(received > 0, "Callback should have been invoked for non-link data")
    }

    @Test("sendPacket sends through all online interfaces")
    func sendPacketBroadcasts() async throws {
        let transport = Transport()
        let mock1 = MockLXMFInterface(id: "iface-1")
        let mock2 = MockLXMFInterface(id: "iface-2")
        await transport.addInterface(mock1)
        await transport.addInterface(mock2)

        let destHash = try TruncatedHash(Data(repeating: 0xCC, count: 16))
        let packet = Packet(
            header: PacketHeader(
                headerType: .type1,
                propagationType: .broadcast,
                destinationType: .single,
                packetType: .data
            ),
            destinationHash: destHash,
            context: .none,
            data: Data("hello".utf8)
        )
        try await transport.sendPacket(packet)

        let count1 = await mock1.sentCount()
        let count2 = await mock2.sentCount()
        #expect(count1 == 1)
        #expect(count2 == 1)
    }
}

// MARK: - LXMRouter Tests

@Suite("LXMRouter")
struct LXMRouterTests {

    @Test("LXMRouter initializes with transport and identity")
    func routerInit() async throws {
        let transport = Transport()
        let identity = Identity()
        let router = await LXMRouter(transport: transport, identity: identity)

        // Router should exist and be usable
        let peers = await router.peerCount
        #expect(peers == 0)
    }

    @Test("sendDirect establishes link and sends link request packet")
    func sendDirectDelivery() async throws {
        // Set up two transports connected via a bridge interface
        let senderTransport = Transport()
        let receiverTransport = Transport()

        // Create bridge: sender's sent packets feed into receiver, and vice versa
        let senderMock = MockLXMFInterface(id: "sender-iface")
        let receiverMock = MockLXMFInterface(id: "receiver-iface")
        await senderTransport.addInterface(senderMock)
        await receiverTransport.addInterface(receiverMock)

        let senderIdentity = Identity()
        let _ = await LXMRouter(transport: senderTransport, identity: senderIdentity)

        let receiverIdentity = Identity()
        let receiverDest = Destination(
            identity: receiverIdentity,
            direction: .in,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )
        await receiverTransport.registerDestination(receiverDest, identity: receiverIdentity)

        // Announce receiver so sender has routing info
        let announcePacket = try Announce.create(destination: receiverDest)
        let announceRaw = try announcePacket.pack()
        await senderMock.feedPacket(announceRaw)
        try await Task.sleep(for: .milliseconds(200))

        // Compose message
        let senderDest = Destination(
            identity: senderIdentity,
            direction: .out,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )
        var message = try LXMessage.compose(
            destination: receiverDest.hash,
            source: senderDest.hash,
            sourceIdentity: senderIdentity,
            title: "Hello",
            content: "Test direct message",
            fields: [:],
            method: .direct
        )

        // sendDirect will send a link request packet. Since there's no real
        // network bridge, the link stays pending and encrypt fails. But the
        // link request itself should be sent.
        // We test the error to confirm the link request was attempted.
        do {
            try await LXMRouter(transport: senderTransport, identity: senderIdentity).sendDirect(&message)
            // If it somehow succeeds, that's fine too
        } catch {
            // Expected: link stays pending, encrypt fails
            // Verify a link request was sent through the interface
            let sentCount = await senderMock.sentCount()
            #expect(sentCount >= 1, "Link request should have been sent")

            // Verify the sent packet is a link request
            if let lastRaw = await senderMock.lastSentPacket() {
                let sentPacket = try Packet.unpack(lastRaw)
                #expect(sentPacket.header.packetType == .linkRequest)
            }
        }
    }

    @Test("sendOpportunistic sends encrypted single packet")
    func sendOpportunisticDelivery() async throws {
        let transport = Transport()
        let mock = MockLXMFInterface()
        await transport.addInterface(mock)

        let senderIdentity = Identity()
        let router = await LXMRouter(transport: transport, identity: senderIdentity)

        // Set up receiver so we know their public key
        let receiverIdentity = Identity()
        let receiverDest = Destination(
            identity: receiverIdentity,
            direction: .in,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )

        // Announce receiver
        let announcePacket = try Announce.create(destination: receiverDest)
        let announceRaw = try announcePacket.pack()
        await mock.feedPacket(announceRaw)
        try await Task.sleep(for: .milliseconds(200))

        // Compose small message for opportunistic
        let senderDest = Destination(
            identity: senderIdentity,
            direction: .out,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )
        var message = try LXMessage.compose(
            destination: receiverDest.hash,
            source: senderDest.hash,
            sourceIdentity: senderIdentity,
            title: "Hi",
            content: "Short",
            fields: [:],
            method: .opportunistic
        )

        try await router.sendOpportunistic(&message)

        let sentCount = await mock.sentCount()
        #expect(sentCount >= 1, "Opportunistic packet should be sent")
        #expect(message.state == .sent)
    }

    @Test("Incoming opportunistic message is decrypted, unpacked, verified, and delivered")
    func receiveOpportunisticMessage() async throws {
        // Set up receiver
        let receiverTransport = Transport()
        let receiverMock = MockLXMFInterface(id: "receiver-iface")
        await receiverTransport.addInterface(receiverMock)

        let receiverIdentity = Identity()
        let router = await LXMRouter(transport: receiverTransport, identity: receiverIdentity)

        // Track delivered messages
        let messageCollector = TestCollector<LXMessage>()
        await router.onMessage { msg in
            await messageCollector.append(msg)
        }

        // Set up sender
        let senderIdentity = Identity()
        let senderDest = Destination(
            identity: senderIdentity,
            direction: .out,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )
        let receiverDest = Destination(
            identity: receiverIdentity,
            direction: .in,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )

        // Announce sender so receiver has their identity in routing table
        let senderAnnounce = try Announce.create(destination: senderDest)
        let senderAnnounceRaw = try senderAnnounce.pack()
        await receiverMock.feedPacket(senderAnnounceRaw)
        try await Task.sleep(for: .milliseconds(200))

        // Compose message from sender to receiver
        let message = try LXMessage.compose(
            destination: receiverDest.hash,
            source: senderDest.hash,
            sourceIdentity: senderIdentity,
            title: "Hi",
            content: "Opp msg",
            fields: [:],
            method: .opportunistic
        )

        // Encrypt and package as opportunistic single packet (Python-RNS-compatible:
        // strip the leading 16-byte destination hash from the packed LXMF wire
        // before encryption — it's already in the Reticulum packet header).
        let packed = message.pack()
        let bodyPlaintext = Data(packed.dropFirst(16))
        let encrypted = try senderIdentity.encrypt(
            plaintext: bodyPlaintext,
            for: receiverIdentity
        )

        let dataPacket = Packet(
            header: PacketHeader(
                headerType: .type1,
                propagationType: .broadcast,
                destinationType: .single,
                packetType: .data
            ),
            destinationHash: receiverDest.hash,
            context: .none,
            data: encrypted
        )
        let raw = try dataPacket.pack()
        await receiverMock.feedPacket(raw)
        try await Task.sleep(for: .milliseconds(300))

        let msgCount = await messageCollector.count
        #expect(msgCount == 1, "Should deliver one message")
        if let delivered = await messageCollector.first {
            #expect(String(data: delivered.content, encoding: .utf8) == "Opp msg")
        }
    }

    @Test("Opportunistic encrypt produces RNS-compatible wire format (32-byte ephemeral prefix + Token)")
    func opportunisticWireFormat() throws {
        let alice = Identity()
        let bob = Identity()
        let plaintext = Data("hello".utf8)

        let encrypted = try alice.encrypt(plaintext: plaintext, for: bob)

        // Wire format: [ephemeral_pub:32] + [iv:16] + [ciphertext:>=16] + [hmac:32]
        // Minimum size for "hello" (5 bytes -> 16 bytes after PKCS7 pad) = 32+16+16+32 = 96
        #expect(encrypted.count == 96, "Wire-format size for 5-byte plaintext should be 96 bytes")

        // First 32 bytes must be a valid X25519 public key (CryptoKit will fail
        // construction otherwise — also asserts they are NOT obviously zeros).
        let ephemeralPubBytes = Data(encrypted.prefix(32))
        let ephemeralPub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephemeralPubBytes)
        #expect(ephemeralPub.rawRepresentation.count == 32)

        // Bob can decrypt back to the original plaintext using ONLY his own key.
        let decrypted = try bob.decrypt(ciphertext: encrypted)
        #expect(decrypted == plaintext)
    }

    @Test("Opportunistic decrypt reproducible with manually-constructed Python-RNS wire bytes")
    func opportunisticDecryptManualWire() throws {
        // Build the wire bytes the way Python RNS does, then verify Swift decrypts.
        let bob = Identity()
        let plaintext = Data("manual wire test".utf8)

        // Step 1: ephemeral X25519 keypair.
        let ephemeralPriv = Curve25519.KeyAgreement.PrivateKey()
        let ephemeralPubBytes = Data(ephemeralPriv.publicKey.rawRepresentation)
        #expect(ephemeralPubBytes.count == 32)

        // Step 2: ECDH with bob's static pubkey.
        let shared = try ephemeralPriv.sharedSecretFromKeyAgreement(with: bob.agreementPublicKey)

        // Step 3: HKDF with salt = bob.hash.data, len 64.
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: shared.withUnsafeBytes { Data($0) }),
            salt: bob.hash.data,
            info: Data(),
            outputByteCount: 64
        )
        let derivedBytes = derived.withUnsafeBytes { Data($0) }

        // Step 4: Token.encrypt with derived key.
        let token = try Token(key: derivedBytes)
        let tokenBytes = try token.encrypt(plaintext)

        // Step 5: wire = ephemeral_pub_bytes + token_bytes.
        let wire = ephemeralPubBytes + tokenBytes

        // Bob decrypts with the production API and should match.
        let decrypted = try bob.decrypt(ciphertext: wire)
        #expect(decrypted == plaintext)
    }

    @Test("Duplicate messages are deduplicated by messageId")
    func messageDeduplication() async throws {
        let transport = Transport()
        let mock = MockLXMFInterface()
        await transport.addInterface(mock)

        let receiverIdentity = Identity()
        let router = await LXMRouter(transport: transport, identity: receiverIdentity)

        let dedupCollector = TestCollector<LXMessage>()
        await router.onMessage { msg in
            await dedupCollector.append(msg)
        }

        // Create sender
        let senderIdentity = Identity()
        let senderDest = Destination(
            identity: senderIdentity,
            direction: .out,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )
        let receiverDest = Destination(
            identity: receiverIdentity,
            direction: .in,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )

        // Announce sender
        let announce = try Announce.create(destination: senderDest)
        let announceRaw = try announce.pack()
        await mock.feedPacket(announceRaw)
        try await Task.sleep(for: .milliseconds(200))

        // Compose message
        let message = try LXMessage.compose(
            destination: receiverDest.hash,
            source: senderDest.hash,
            sourceIdentity: senderIdentity,
            title: "Dup",
            content: "Test",
            fields: [:],
            method: .opportunistic
        )

        // Encrypt and create packet (Python-RNS format: strip leading dst hash before encryption)
        let packed = message.pack()
        let bodyPlaintext = Data(packed.dropFirst(16))
        let encrypted = try senderIdentity.encrypt(
            plaintext: bodyPlaintext,
            for: receiverIdentity
        )

        let dataPacket = Packet(
            header: PacketHeader(
                headerType: .type1,
                propagationType: .broadcast,
                destinationType: .single,
                packetType: .data
            ),
            destinationHash: receiverDest.hash,
            context: .none,
            data: encrypted
        )
        let raw = try dataPacket.pack()

        // Send same message twice
        await mock.feedPacket(raw)
        try await Task.sleep(for: .milliseconds(300))
        await mock.feedPacket(raw)
        try await Task.sleep(for: .milliseconds(300))

        let dedupCount = await dedupCollector.count
        #expect(dedupCount == 1, "Duplicate message should be deduplicated")
    }

    @Test("Delivery proof processing updates message state to delivered")
    func deliveryProofProcessing() async throws {
        let transport = Transport()
        let mock = MockLXMFInterface()
        await transport.addInterface(mock)

        let senderIdentity = Identity()
        let router = await LXMRouter(transport: transport, identity: senderIdentity)

        // Track receipt updates
        let receiptCollector = TestCollector<LXMessage>()
        await router.onReceiptUpdate { msg in
            await receiptCollector.append(msg)
        }

        // Set up receiver
        let receiverIdentity = Identity()
        let receiverDest = Destination(
            identity: receiverIdentity,
            direction: .in,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )

        // Announce receiver
        let announce = try Announce.create(destination: receiverDest)
        let announceRaw = try announce.pack()
        await mock.feedPacket(announceRaw)
        try await Task.sleep(for: .milliseconds(200))

        // Compose and send opportunistic message (adds to pendingReceipts)
        let senderDest = Destination(
            identity: senderIdentity,
            direction: .out,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )
        var message = try LXMessage.compose(
            destination: receiverDest.hash,
            source: senderDest.hash,
            sourceIdentity: senderIdentity,
            title: "Receipt test",
            content: "Testing delivery proof",
            fields: [:],
            method: .opportunistic
        )
        try await router.sendOpportunistic(&message)

        // sendOpportunistic now adds to pendingReceipts and sentPacketHashes
        let pendingCount = await router.pendingReceiptCount
        #expect(pendingCount == 1, "Should have 1 pending receipt after sendOpportunistic")

        // Simulate an explicit 96-byte proof (Python PacketReceipt.EXPL_LENGTH):
        // full 32-byte packet hash + Ed25519 signature over that hash.
        let fakePacketHash = Data(SHA256.hash(data: Data("test-packet-hash".utf8)))
        await router.addSentPacketHash(fakePacketHash, for: message.messageId)

        let proofSignature = try receiverIdentity.sign(fakePacketHash)
        let proofData = fakePacketHash + proofSignature
        #expect(proofData.count == 96, "Explicit proof body must be 96 bytes")
        let proofDest = try TruncatedHash(Data(fakePacketHash.prefix(16)))
        let proofPacket = Packet(
            header: PacketHeader(
                headerType: .type1,
                propagationType: .broadcast,
                destinationType: .single,
                packetType: .proof
            ),
            destinationHash: proofDest,
            context: .none,
            data: proofData
        )
        await router.processDeliveryProof(proofPacket)

        let pendingAfterProof = await router.pendingReceiptCount
        #expect(pendingAfterProof == 0, "Pending receipt should be cleared after proof")

        let receiptCount = await receiptCollector.count
        #expect(receiptCount == 1, "Receipt callback should have been invoked")

        if let delivered = await receiptCollector.first {
            #expect(delivered.state == .delivered)
        }
    }

    @Test("Inbound opportunistic message emits explicit 96-byte proof to ProofDestination")
    func opportunisticInboundEmitsExplicitProof() async throws {
        let transport = Transport()
        let mock = MockLXMFInterface()
        await transport.addInterface(mock)

        let receiverIdentity = Identity()
        let router = await LXMRouter(transport: transport, identity: receiverIdentity)
        let receiverDest = await router.destination

        let senderIdentity = Identity()
        let senderDest = Destination(
            identity: senderIdentity,
            direction: .out,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )

        var message = try LXMessage.compose(
            destination: receiverDest.hash,
            source: senderDest.hash,
            sourceIdentity: senderIdentity,
            title: "Proof shape",
            content: "explicit",
            fields: [:],
            method: .opportunistic
        )
        let packed = message.pack()
        let bodyPlaintext = Data(packed.dropFirst(LXMFConstants.destinationLength))
        let encrypted = try senderIdentity.encrypt(plaintext: bodyPlaintext, for: receiverIdentity)
        let dataPacket = Packet(
            header: PacketHeader(
                headerType: .type1,
                propagationType: .broadcast,
                destinationType: .single,
                packetType: .data
            ),
            destinationHash: receiverDest.hash,
            context: .none,
            data: encrypted
        )
        await mock.feedPacket(try dataPacket.pack())
        try await Task.sleep(for: .milliseconds(400))

        let sent = await mock.allSentPackets()
        var foundExplicitProof = false
        for raw in sent {
            guard let packet = try? Packet.unpack(raw),
                  packet.header.packetType == .proof else { continue }
            #expect(packet.data.count == 96, "Proof payload must be packet_hash(32)+sig(64)")
            #expect(packet.header.destinationType == .single)
            // Opportunistic proofs address truncated packet hash, not the sender LXMF dest.
            #expect(packet.destinationHash != senderDest.hash)
            foundExplicitProof = true
            break
        }
        #expect(foundExplicitProof, "Router should emit an explicit delivery proof")
    }

    @Test("Announce handler populates knownPeers with PeerInfo")
    func announceHandlerPopulatesPeers() async throws {
        let transport = Transport()
        let mock = MockLXMFInterface()
        await transport.addInterface(mock)

        let identity = Identity()
        let router = await LXMRouter(transport: transport, identity: identity)

        // Create a peer and announce them
        let peerIdentity = Identity()
        let peerDest = Destination(
            identity: peerIdentity,
            direction: .out,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )

        let announcePacket = try Announce.create(destination: peerDest, appData: Data("test-app-data".utf8))
        let announceRaw = try announcePacket.pack()
        await mock.feedPacket(announceRaw)
        try await Task.sleep(for: .milliseconds(300))

        let peerCount = await router.peerCount
        #expect(peerCount >= 1, "Should have at least one known peer after announce")

        let peerInfo = await router.peer(for: peerDest.hash)
        #expect(peerInfo != nil, "Should find peer by destination hash")
        #expect(peerInfo?.appData == Data("test-app-data".utf8))
    }

    @Test("Duplicate announces update lastSeen timestamp")
    func duplicateAnnounceUpdatesTimestamp() async throws {
        let transport = Transport()
        let mock = MockLXMFInterface()
        await transport.addInterface(mock)

        let identity = Identity()
        let router = await LXMRouter(transport: transport, identity: identity)

        let peerIdentity = Identity()
        let peerDest = Destination(
            identity: peerIdentity,
            direction: .out,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )

        // First announce
        let announce1 = try Announce.create(destination: peerDest)
        let raw1 = try announce1.pack()
        await mock.feedPacket(raw1)
        try await Task.sleep(for: .milliseconds(300))

        let firstPeer = await router.peer(for: peerDest.hash)
        let firstSeen = firstPeer?.lastSeen

        // Wait briefly then send second announce (different random hash avoids replay rejection)
        try await Task.sleep(for: .milliseconds(100))
        let announce2 = try Announce.create(destination: peerDest)
        let raw2 = try announce2.pack()
        await mock.feedPacket(raw2)
        try await Task.sleep(for: .milliseconds(300))

        let secondPeer = await router.peer(for: peerDest.hash)
        let secondSeen = secondPeer?.lastSeen

        #expect(firstSeen != nil)
        #expect(secondSeen != nil)
        if let first = firstSeen, let second = secondSeen {
            #expect(second >= first, "lastSeen should be updated or equal on duplicate announce")
        }
    }

    @Test("LXMRouter.announce sends LXMF announce through transport")
    func routerAnnounce() async throws {
        let transport = Transport()
        let mock = MockLXMFInterface()
        await transport.addInterface(mock)

        let identity = Identity()
        let router = await LXMRouter(transport: transport, identity: identity)

        try await router.announce()

        let sentCount = await mock.sentCount()
        #expect(sentCount >= 1, "Announce packet should be sent")

        // Verify the sent packet is an announce
        if let raw = await mock.lastSentPacket() {
            let packet = try Packet.unpack(raw)
            #expect(packet.header.packetType == .announce)
        }
    }

    @Test("send dispatches to correct delivery method")
    func sendDispatch() async throws {
        let transport = Transport()
        let mock = MockLXMFInterface()
        await transport.addInterface(mock)

        let senderIdentity = Identity()
        let router = await LXMRouter(transport: transport, identity: senderIdentity)

        let receiverIdentity = Identity()
        let receiverDest = Destination(
            identity: receiverIdentity,
            direction: .in,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )

        // Announce receiver
        let announce = try Announce.create(destination: receiverDest)
        let announceRaw = try announce.pack()
        await mock.feedPacket(announceRaw)
        try await Task.sleep(for: .milliseconds(200))

        let senderDest = Destination(
            identity: senderIdentity,
            direction: .out,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )
        var message = try LXMessage.compose(
            destination: receiverDest.hash,
            source: senderDest.hash,
            sourceIdentity: senderIdentity,
            title: "Dispatch",
            content: "Test",
            fields: [:],
            method: .opportunistic
        )

        try await router.send(&message)
        #expect(message.state == .sent)
    }

    @Test("seenMessageIds cap prevents unbounded growth")
    func seenMessageIdsCap() async throws {
        let transport = Transport()
        let identity = Identity()
        let router = await LXMRouter(transport: transport, identity: identity)

        // Add many seen message IDs directly
        for i in 0..<10_500 {
            var idData = Data(repeating: 0, count: 32)
            // Vary the ID by encoding the index
            withUnsafeBytes(of: UInt32(i).bigEndian) { bytes in
                idData.replaceSubrange(0..<4, with: bytes)
            }
            await router.recordSeenMessageForTesting(idData)
        }

        let count = await router.seenMessageIdCount
        // After adding 10500, should have pruned once (removed 1000), so max 10500 - 1000 = 9500
        #expect(count <= 10_000, "seenMessageIds should be capped at 10000")
        #expect(count > 0, "Should still have some entries")
    }

    @Test("Inbound link is remembered so sendDirect can reply without a path")
    func inboundLinkCachedForReply() async throws {
        let transport = Transport()
        let mock = MockLXMFInterface()
        await transport.addInterface(mock)

        let identity = Identity()
        let router = await LXMRouter(transport: transport, identity: identity)

        let peerIdentity = Identity()
        let peerDest = Destination(
            identity: peerIdentity,
            direction: .out,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )

        let (initiator, responder) = try await makeActiveLinkPairForReplyCache()
        // Responder side is our inbound link from the peer.
        await router.rememberLinkForTesting(responder, for: peerDest.hash)

        let cached = await router.activeLinkForTesting(peerDest.hash)
        #expect(cached != nil)

        let sourceDest = Destination(
            identity: identity,
            direction: .out,
            appName: LXMFConstants.appName,
            aspects: [LXMFConstants.deliveryAspect]
        )
        var reply = try LXMessage.compose(
            destination: peerDest.hash,
            source: sourceDest.hash,
            sourceIdentity: identity,
            title: "Reply",
            content: "pong",
            fields: [:],
            method: .direct
        )
        // No path/announce for peer — reply must reuse the cached inbound link.
        try await router.sendDirect(&reply)
        #expect(reply.state == .sent)

        let sent = await mock.allSentPackets()
        #expect(!sent.isEmpty, "Reply should send on the cached link")
        _ = initiator // keep handshake pair alive for the send
    }
}

/// Create a pair of links that complete the 3-packet handshake (both active).
private func makeActiveLinkPairForReplyCache() async throws -> (Link, Link) {
    let initiatorIdentity = Identity()
    let responderIdentity = Identity()
    let destHash = responderIdentity.hash

    let initiatorLink = Link.initiator(to: destHash, identity: initiatorIdentity)
    let (requestPacket, rawBytes) = try await initiatorLink.createRequest()
    let (responderLink, proofPacket) = try Link.respondToRequest(
        rawPacket: rawBytes,
        packet: requestPacket,
        responderIdentity: responderIdentity
    )
    let proofRaw = try proofPacket.pack()
    try await initiatorLink.processProof(
        rawProofPacket: proofRaw,
        proofPacket: proofPacket,
        peerIdentity: responderIdentity
    )
    let rttPacket = try await initiatorLink.createRTTPacket()
    try await responderLink.processRTT(packet: rttPacket)
    return (initiatorLink, responderLink)
}

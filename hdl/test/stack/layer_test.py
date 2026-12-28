#!/usr/bin/env python3
"""Reference model of the layers and the UDP endpoint: TestSend, TestReceive, TestArp, TestStack. See packet_model.py.

Frames are built and taken apart with struct from the RFC layouts, nothing here comes from the blocks.
"""
import struct
from collections import Counter, defaultdict

from packet_model import Packet, Port, lengths, main, ones_sum, same

MAC, IP, GATEWAY = bytes.fromhex("021122334455"), 0xc0a80164, 0xc0a80101
MASK, VID, TTL, DSCP, ECN = 0xffffff00, 0x123, 61, 0x2a, 1
BROADCAST = b"\xff" * 6
PEER = bytes.fromhex("02aabbccddee")
# numbers of EthEvent_t, VlanEvent_t, ArpEvent_t, Ipv4Event_t, IcmpEvent_t and UdpEvent_t
ETH = {name: i for i, name in enumerate(("header", "address"))}
VLAN = {name: i for i, name in enumerate(("header", "other"))}
ARP = {name: i for i, name in enumerate(("accept", "header", "type", "bad", "invalid", "conflict", "no_room", "timeout"))}
ICMP = {name: i for i, name in enumerate(("header", "other", "bad", "no_room", "reply"))}
IPV4 = {name: i for i, name in enumerate(("accept", "header", "type", "invalid", "checksum", "fragment", "address", "payload", "protocol", "link"))}
UDP = {name: i for i, name in enumerate(("header", "other", "invalid", "payload", "checksum", "tx_bad", "tx_long"))}


def ipv4_header(src, dst, protocol, length, dscp=0, ttl=64, flags=2, offset=0, ident=0, version=4, ihl=5, ecn=0, error=0):
    fields = [version << 4 | ihl, dscp << 2 | ecn, length, ident, flags << 13 | offset, ttl, protocol, 0, src, dst]
    head = struct.pack("!BBHHHBBHII", *fields)
    fields[7] = (0xffff - ones_sum(head)) ^ error
    return struct.pack("!BBHHHBBHII", *fields)


def udp_checksum(src, dst, head, payload):
    """Sum over pseudo header, header and payload, inverted."""
    length = struct.unpack("!H", head[4:6])[0]
    return 0xffff - ones_sum(struct.pack("!IIBBH", src, dst, 0, 17, length) + head + payload)


def udp_packet(src, dst, sport, dport, payload, checksum=True):
    head = struct.pack("!HHHH", sport, dport, 8 + len(payload), 0)
    total = (udp_checksum(src, dst, head, payload) or 0xffff) if checksum else 0
    return head[:6] + struct.pack("!H", total) + payload


def ethernet(dst, src, kind, payload, tag=None, tag_type=0x8100):
    vlan = b"" if tag is None else struct.pack("!HH", tag_type, tag)
    return dst + src + vlan + struct.pack("!H", kind) + payload


def arp_packet(op, sender_mac, sender_ip, target_mac, target_ip, hw=1, kind=0x0800, hw_length=6, length=4):
    return struct.pack("!HHBBH6sI6sI", hw, kind, hw_length, length, op, sender_mac, sender_ip, target_mac, target_ip)


def broadcast(ip):
    return ip in (0xffffffff, IP | ~MASK & 0xffffffff)


def next_hop(dst):
    return 0xffffffff if broadcast(dst) else dst if (dst ^ IP) & MASK == 0 or dst >> 28 == 0xe else GATEWAY


def lookup(dst):
    """MAC of the next hop in the test, None for addresses that end in 254."""
    hop = next_hop(dst)
    return None if hop & 0xff == 254 else host_mac(hop)


def host_mac(ip):
    return b"\x02\x00" + ip.to_bytes(4, "big")


def group_mac(ip):
    """Broadcast and multicast addresses need no ARP."""
    if ip == 0xffffffff:
        return BROADCAST
    return bytes.fromhex("01005e") + (ip & 0x7fffff).to_bytes(3, "big") if ip >> 28 == 0xe else None


# senders

def send_meta(link, dst, sport, dport, length, total):
    return struct.pack("!B6sIHHHH", link is not None, link or b"\xee" * 6, dst, sport, dport, length, total)


def send_stimulus(n, mode, rng):
    stall, out = mode == "stall", {}
    for name in ("store", "app", "plain"):
        packets = []
        for i, l in enumerate(lengths(n, mode, rng)):
            data = rng.randbytes(l)
            dst = rng.choice([0xc0a80102, rng.getrandbits(32), 0xc0a80100 | rng.randint(2, 99), 0xffffffff, 0xc0a801ff, 0xe0000000 | rng.getrandbits(28), 0xc0a801fe])
            link = rng.randbytes(6) if rng.random() < 0.3 else None
            if not stall:
                dst, link = 0xc0a80102, None
            sport, dport = rng.getrandbits(16), rng.getrandbits(16)
            if stall and i % 8 == 0:
                # the checksum comes out as zero
                sport = 0
                head = struct.pack("!HHHH", sport, dport, 8 + l, 0)
                sport = udp_checksum(IP, dst, head, data)
            # the store counts the bytes itself
            length = rng.getrandbits(16) if name == "store" else l
            total = ones_sum(data) if name == "app" else rng.getrandbits(16)
            packets.append(Packet(send_meta(link, dst, sport, dport, length, total), data, stall and rng.random() < 0.25))
        if stall and name == "store":
            for l in (511, 512, 512, 512 + n, 513 + n, 1400):
                packets.insert(rng.randrange(len(packets)), Packet(send_meta(None, 0xc0a80102, 1, 2, 0, 0), rng.randbytes(l), False))
        out[name] = 152, packets
    return out


def check_send(n, mode, stim, ports, events):
    want = Counter()
    for name in ("store", "app", "plain"):
        expected = []
        for p in stim[name][1]:
            has_link, link, dst, sport, dport, _, _ = struct.unpack("!B6sIHHHH", p.meta)
            if name == "store" and len(p.data) > 512:
                want[f"store_udp_{UDP['tx_long']}"] += 1
                continue
            if name == "store" and p.bad:
                want[f"store_udp_{UDP['tx_bad']}"] += 1
                continue
            mac = link if has_link else PEER if name == "plain" else lookup(dst)
            if mac is None:
                want[f"{name}_ipv4_{IPV4['link']}"] += 1
                continue
            datagram = udp_packet(IP, dst, sport, dport, p.data, name != "plain")
            head = ipv4_header(IP, dst, 17, 20 + len(datagram), DSCP, TTL, ecn=ECN)
            expected.append(Packet(b"", ethernet(mac, MAC, 0x0800, head + datagram, 5 << 13 | VID if name == "app" else None), p.bad))
        if mode == "stall" and name != "plain":
            at = 40 if name == "store" else 44
            assert any(e.data[at:at + 2] == b"\xff\xff" for e in expected), f"{name}: no packet whose checksum comes out as zero"
        same(name, ports[name], expected, 0)
    assert events == +want, f"events {dict(events)}, expected {dict(+want)}"
    return {name: (lambda p: 42 + len(p.data)) if name != "app" else (lambda p: 46 + len(p.data)) for name in ("store", "app", "plain")}


# receivers

FAULTS = ["none", "none", "none", "pad", "pad", "mac", "broadcast", "multicast", "type", "version", "options", "length", "checksum", "more", "offset", "ip", "subnet", "limited",
          "group", "cut", "cut", "cut", "ip_long", "udp_short", "udp_long", "udp_tiny", "udp_zero", "udp_wrong", "udp_wrong", "flags", "protocol", "raw", "raw", "vid", "untagged", "tagged", "provider"]


def damaged(rng, l, fault, vlan):
    """A frame with a payload of l bytes and one deviation from a plain one."""
    data = rng.randbytes(l)
    src, dst, sport, dport = 0xc0a80100 | rng.randint(2, 99), IP, rng.getrandbits(16), rng.getrandbits(16)
    mac, peer, tag, kind = MAC, b"\x02" + rng.randbytes(5), (rng.randint(0, 15) << 12 | VID) if vlan else None, 0x0800
    opts = dict(dscp=rng.getrandbits(6), ecn=rng.getrandbits(2), ttl=rng.getrandbits(8), ident=rng.getrandbits(16), flags=rng.choice([0, 2]))
    if fault in ("broadcast", "limited", "subnet"):
        mac = BROADCAST
    if fault in ("multicast", "group"):
        mac = bytes.fromhex("01005e010203")
    if fault == "mac":
        mac = MAC[:5] + bytes([MAC[5] ^ 1 << rng.randint(0, 7)])
    dst = {"ip": IP ^ 1 << rng.randint(0, 31), "subnet": 0xc0a801ff, "limited": 0xffffffff, "group": 0xe1010203}.get(fault, dst)
    datagram = bytearray(udp_packet(src, dst, sport, dport, data, fault != "udp_zero"))
    protocol = 17
    if fault == "udp_wrong":
        datagram[rng.randrange(len(datagram))] ^= 1 << rng.randint(0, 7)
    if fault in ("udp_short", "udp_long", "udp_tiny"):
        # the length field differs from the bytes in the IP packet, the checksum fits the field
        length = {"udp_short": 8 + rng.randint(0, l), "udp_long": 8 + l + rng.randint(1, 9), "udp_tiny": rng.randint(0, 7)}[fault]
        head = struct.pack("!HHHH", sport, dport, length, 0)
        total = udp_checksum(src, dst, head, data[:max(0, length - 8)]) or 0xffff
        datagram = head[:6] + struct.pack("!H", total) + data
    if fault == "protocol":
        protocol = rng.choice([1, 6, 16, 18])
    if fault == "raw":
        protocol, datagram = 253, data
    if fault == "flags":
        opts["flags"] = rng.choice([4, 6])
    if fault == "version":
        opts["version"] = rng.choice([0, 5, 6, 12])
    if fault == "options":
        opts["ihl"] = rng.choice([4, 6, 15])
    if fault == "checksum":
        opts["error"] = 1 << rng.randint(0, 15)
    if fault == "more":
        opts["flags"] = 1
    if fault == "offset":
        opts["offset"] = 1 << rng.randint(0, 12)
    if fault == "type":
        kind = rng.choice([0x0806, 0x86dd, 0x0801, 0x8100])
    if fault == "vid" and vlan:
        tag ^= 1 << rng.randint(0, 11)
    if fault == "untagged":
        tag = None
    if fault in ("tagged", "provider"):
        tag = VID
    total = 20 + len(datagram) + (rng.randint(1, 9) if fault == "ip_long" else 0)
    if fault == "length":
        total = rng.randint(0, 19)
    frame = ethernet(mac, peer, kind, ipv4_header(src, dst, protocol, total, **opts) + bytes(datagram), tag, 0x88a8 if fault == "provider" else 0x8100)
    if fault == "pad":
        frame += rng.randbytes(rng.randint(1, 30))
    if fault == "cut":
        frame = frame[:rng.randrange(len(frame))]
    return frame


def receive_stimulus(n, mode, rng):
    out = {}
    for name in ("rx", "vlan", "host"):
        packets = []
        if mode == "stall":
            for l in lengths(n, mode, rng) + [rng.randint(0, 60) for _ in range(500)]:
                packets.append(Packet(b"", damaged(rng, l, rng.choice(FAULTS), name == "vlan"), rng.random() < 0.15))
        else:
            for l in lengths(n, mode, rng):
                frame = damaged(rng, l, "none", name == "vlan")
                packets.append(Packet(b"", frame + bytes(max(0, 60 - len(frame)))))
        out[name] = 0, packets
    return out


def receive(name, p, want):
    """What the receiver should make of a frame: (IPv4 header, lower headers, IPv4 payload, bad) or None."""
    def event(layer, table, what):
        want[f"{name}_{layer}_{table[what]}"] += 1

    frame, multicast = p.data, name == "vlan"
    if len(frame) < 14:
        return event("eth", ETH, "header")
    dst, rest, kind = frame[:6], frame[14:], struct.unpack("!H", frame[12:14])[0]
    if not (dst in (MAC, BROADCAST) or dst[0] & 1 and multicast or name == "host"):
        return event("eth", ETH, "address")
    lower = frame[:14]
    if name == "vlan":
        if len(rest) < 4:
            return event("tag", VLAN, "header")
        tag, inner = struct.unpack("!HH", rest[:4])
        if kind != 0x8100 or tag & 0xfff != VID:
            return event("tag", VLAN, "other")
        lower, rest, kind = rest[:4] + lower, rest[4:], inner
    if len(rest) < 20:
        return event("ipv4", IPV4, "header")
    head, body = rest[:20], rest[20:]
    first, _, length, _, fragment, _, protocol, _, _, ip = struct.unpack("!BBHHHBBHII", head)
    if kind != 0x0800:
        return event("ipv4", IPV4, "type")
    if first != 0x45 or length < 20:
        return event("ipv4", IPV4, "invalid")
    if ones_sum(head) != 0xffff:
        return event("ipv4", IPV4, "checksum")
    if fragment & 0x3fff:
        return event("ipv4", IPV4, "fragment")
    if not (ip == IP or broadcast(ip) or multicast and ip >> 28 == 0xe):
        return event("ipv4", IPV4, "address")
    if name == "host" and protocol not in (17, 253):
        # the packet is trimmed before the handler is chosen
        if len(body) < length - 20:
            event("ipv4", IPV4, "payload")
        return event("ipv4", IPV4, "protocol")
    bad = p.bad
    if len(body) < length - 20:
        event("ipv4", IPV4, "payload")
        bad = True
    return head, lower, body[:length - 20], bad


def receive_udp(name, head, body, bad, want):
    if len(body) < 8:
        want[f"{name}_udp_{UDP['header']}"] += 1
        return None
    if head[9] != 17:
        want[f"{name}_udp_{UDP['other']}"] += 1
        return None
    udp, data = body[:8], body[8:]
    _, _, length, checksum = struct.unpack("!HHHH", udp)
    if length < 8:
        want[f"{name}_udp_{UDP['invalid']}"] += 1
        return None
    if len(data) < length - 8:
        want[f"{name}_udp_{UDP['payload']}"] += 1
        bad = True
    data = data[:length - 8]
    src, dst = struct.unpack("!II", head[12:20])
    if checksum and udp_checksum(src, dst, udp, data) != 0:
        want[f"{name}_udp_{UDP['checksum']}"] += 1
        bad = True
    return udp, data, bad


def check_receive(n, mode, stim, ports, events):
    want = Counter()
    for name, width in (("rx", 336), ("vlan", 368)):
        expected = []
        for p in stim[name][1]:
            packet = receive(name, p, want)
            datagram = packet and receive_udp(name, packet[0], packet[2], packet[3], want)
            if datagram:
                expected.append(Packet(datagram[0] + packet[0] + packet[1], datagram[1], datagram[2]))
        same(name, ports[name], expected, width)

    echo = {17: [], 253: []}
    for p in stim["host"][1]:
        packet = receive("host", p, want)
        if not packet:
            continue
        head, lower, body, bad = packet
        src = struct.unpack("!I", head[12:16])[0]
        if head[9] == 17:
            datagram = receive_udp("host", head, body, bad, want)
            if not datagram:
                continue
            udp, data, bad = datagram
            if bad:
                want[f"host_udp_{UDP['tx_bad']}"] += 1
                continue
            sport, dport = struct.unpack("!HH", udp[:4])
            body = udp_packet(IP, src, dport, sport, data)
            length = 20 + len(body)
        else:
            length = struct.unpack("!H", head[2:4])[0]
        echo[head[9]].append(Packet(b"", ethernet(lower[6:12], MAC, 0x0800, ipv4_header(IP, src, head[9], length, DSCP, TTL, ecn=ECN) + body), bad))
    # the handlers take different times, the order holds within a protocol
    for protocol, expected in echo.items():
        only = Port()
        only.packets = [x for x in ports["host"].packets if x[0][23] == protocol]
        only.metas = [0] * len(only.packets)
        same(f"host {protocol}", only, expected, 0)
    assert len(ports["host"].packets) == sum(map(len, echo.values())), "host: packets of another protocol"
    assert events == +want, f"events {sorted((events - want).items())} too many, {sorted((want - events).items())} missing"
    if mode == "stall":
        codes = {f"{name}_{layer}_{i}" for name in ("rx", "vlan") for layer, table in (("ipv4", IPV4), ("udp", UDP)) for i in range(1 if table is IPV4 else 0, 8 if table is IPV4 else 5)}
        codes |= {"rx_eth_0", "rx_eth_1", "vlan_eth_0", "vlan_tag_0", "vlan_tag_1", f"host_ipv4_{IPV4['protocol']}"}
        assert codes <= set(want), f"the frames did not cause {sorted(codes - set(want))}"
    return {name: lambda p: len(p.data) for name in ("rx", "vlan", "host")}


# ARP

ARP_FAULTS = ["ask", "ask", "ask", "ask", "answer", "answer", "overheard", "overheard", "gratuitous", "probe", "conflict", "self", "group", "hw", "kind", "hw_length", "length", "op",
              "bad", "cut", "type", "mac"]


def arp_frame(rng, fault, vlan=False, fixed=False):
    """An ARP frame and whether it is marked bad. fixed gives every address one MAC."""
    ip = 0xc0a80100 | rng.randint(2, 7)
    mac = host_mac(ip) if fixed else bytes([2, 0, 0, 0, ip & 0xff, rng.randint(0, 1)])
    op, target, target_mac, dst, kind, opts = 1, IP, bytes(6), rng.choice([MAC, BROADCAST]), 0x0806, {}
    if fault == "answer":
        op, target_mac, dst = 2, MAC, MAC
    if fault == "overheard":
        op, target = rng.choice([1, 2]), 0xc0a80100 | rng.randint(8, 99)
    if fault == "gratuitous":
        op, target = rng.choice([1, 2]), ip
    if fault == "probe":
        ip = 0
    if fault == "conflict":
        ip, target = IP, rng.choice([IP, 0xc0a80105])
    if fault == "self":
        ip, mac = IP, MAC
    if fault == "group":
        mac = bytes([mac[0] | 1]) + mac[1:]
    if fault in ("hw", "kind", "hw_length", "length"):
        opts[fault] = {"hw": 6, "kind": 0x86dd, "hw_length": 8, "length": 16}[fault]
    if fault == "op":
        op = rng.choice([0, 3, 8, 9, 0x0101, 0x0201])
    if fault == "inverse":
        op, target_mac = 8, MAC
    if fault == "type":
        kind = rng.choice([0x0800, 0x0807, 0x8035])
    if fault == "mac":
        dst = MAC[:5] + bytes([MAC[5] ^ 1 << rng.randint(0, 7)])
    frame = ethernet(dst, mac, kind, arp_packet(op, mac, ip, target_mac, target, **opts), rng.randint(0, 15) << 12 | VID if vlan else None)
    if rng.random() < 0.7:
        frame += rng.randbytes(rng.randint(1, 30))
    if fault == "cut":
        frame = frame[:rng.randrange(46 if vlan else 42)]
    return frame, fault == "bad"


class ArpHost:
    """What an ARP host does with one packet after the other, RFC 826 with a table of four."""

    def __init__(self, name, want):
        self.name, self.want = name, want
        self.clear()

    def clear(self):
        self.table, self.oldest = [None] * 4, 0

    def event(self, layer, table, what):
        self.want[f"{self.name}_{layer}_{table[what]}"] += 1

    def find(self, ip):
        found = [mac for entry in self.table if entry for address, mac in [entry] if address == ip]
        return found[0] if found else group_mac(ip)

    def receive(self, kind, body, bad):
        """Returns the packet that answers, or None."""
        if len(body) < 28:
            return self.event("arp", ARP, "header")
        hw, proto, hw_length, length, op, mac, ip, _, target = struct.unpack("!HHBBH6sI6sI", body[:28])
        if kind != 0x0806:
            return self.event("arp", ARP, "type")
        if bad:
            return self.event("arp", ARP, "bad")
        if (hw, proto, hw_length, length) != (1, 0x0800, 6, 4) or op not in (1, 2) or mac[0] & 1:
            return self.event("arp", ARP, "invalid")
        if ip == IP and mac != MAC:
            return self.event("arp", ARP, "conflict")
        known = [i for i, entry in enumerate(self.table) if entry and entry[0] == ip]
        if known:
            self.table[known[0]] = ip, mac
        elif target == IP and ip != 0:
            self.table[self.oldest] = ip, mac
            self.oldest = (self.oldest + 1) % 4
        return (mac, arp_packet(2, MAC, IP, mac, ip)) if target == IP and op == 1 else None

    def frame(self, p, tagged=False):
        """The same for a frame, the answer with its header."""
        frame, tag = p.data, None
        if len(frame) < 14:
            return self.event("eth", ETH, "header")
        if frame[:6] not in (MAC, BROADCAST):
            return self.event("eth", ETH, "address")
        kind, body = struct.unpack("!H", frame[12:14])[0], frame[14:]
        if tagged:
            if len(body) < 4:
                return self.event("tag", VLAN, "header")
            tag, kind, body = 5 << 13 | VID, struct.unpack("!H", body[2:4])[0], body[4:]
        answer = self.receive(kind, body, p.bad)
        return answer and Packet(b"", ethernet(answer[0], MAC, 0x0806, answer[1], tag))


def arp_request(ip):
    return Packet(b"", ethernet(BROADCAST, MAC, 0x0806, arp_packet(1, MAC, IP, bytes(6), ip)))


FRAME, RESOLVE, CLEAR, WAIT = range(4)
REQUESTS, HOLD = 3, 20000


def arp_stimulus(n, mode, rng):
    steps = []

    def step(kind, value=0, answer=0, frame=(b"", False)):
        steps.append(Packet(struct.pack("!BBI", kind, answer, value), *frame))

    def host():
        return 0xc0a80100 | rng.randint(2, 7)

    def answer_from(ip):
        mac = bytes([2, 0, 0, 0, ip & 0xff, rng.randint(0, 1)])
        return ethernet(MAC, mac, 0x0806, arp_packet(2, mac, ip, MAC, IP)) + bytes(18), False

    for fault in sorted(set(ARP_FAULTS)):
        step(FRAME, frame=arp_frame(rng, fault))
    for _ in range(200):
        action = rng.choice(["frame", "frame", "frame", "known", "known", "ask", "ask", "group", "absent"])
        if action == "frame":
            step(FRAME, frame=arp_frame(rng, rng.choice(ARP_FAULTS)))
        elif action == "known":
            ip = host()
            step(RESOLVE, ip, rng.randint(1, REQUESTS), answer_from(ip))
        elif action == "ask":
            # what comes in while it waits need not be the answer
            step(RESOLVE, rng.choice([host(), 0xc0a80100 | rng.randint(8, 99)]), rng.randint(1, REQUESTS), arp_frame(rng, rng.choice(ARP_FAULTS)))
            step(rng.choice([CLEAR, WAIT]), HOLD + 200)
        elif action == "group":
            step(RESOLVE, rng.choice([0xffffffff, 0xe0000000 | rng.getrandbits(28), 0]))
        elif rng.random() < 0.5:
            absent = 0xc0a80100 | rng.randint(200, 220)
            step(RESOLVE, absent)
            for _ in range(rng.randint(0, 3)):
                step(RESOLVE, rng.choice([absent, absent, absent ^ 1]))
            if rng.random() < 0.5:
                step(FRAME, frame=answer_from(absent))
                step(RESOLVE, absent)
            step(rng.choice([CLEAR, WAIT]), HOLD + 200)
            if rng.random() < 0.5:
                step(RESOLVE, absent)
                step(WAIT, HOLD + 200)
    burst = []
    if mode == "stall":
        for _ in range(600):
            burst.append(Packet(b"", *arp_frame(rng, rng.choice(ARP_FAULTS), vlan=True)))
        # more requests in a row than the slow transmit side can answer
        burst += [Packet(b"", *arp_frame(rng, "ask", vlan=True)) for _ in range(80)]
    else:
        for l in lengths(n, mode, rng):
            burst.append(Packet(b"", arp_frame(rng, "ask", vlan=True)[0][:46] + bytes(max(l, 14))))
    return {"script": (48, steps), "burst": (0, burst)}


def check_arp(n, mode, stim, ports, events):
    want = Counter()
    host, absent = ArpHost("script", want), None
    frames, links = [], []
    for p in stim["script"][1]:
        kind, answer, value = struct.unpack("!BBI", p.meta)
        if kind == FRAME:
            frames += filter(None, [host.frame(p)])
        elif kind == CLEAR:
            host.clear()
            absent = None
        elif kind == WAIT:
            assert value > HOLD
            absent = None
        else:
            found, sent = host.find(value), 0
            if not found and value not in (0, absent):
                for request in range(1, REQUESTS + 1):
                    frames.append(arp_request(value))
                    sent += 1
                    reply = host.frame(p) if request == answer else None
                    frames += filter(None, [reply])
                    found = host.find(value)
                    if found:
                        break
                    sent += reply is not None
                else:
                    want[f"script_arp_{ARP['timeout']}"] += 1
                    absent = value
            links.append(Packet(struct.pack("!B6sB", found is not None, found or bytes(6), sent), b""))
    same("links", ports["links"], links, 64)
    same("script", ports["script"], frames, 0)
    if mode == "stall":
        codes = {f"script_arp_{ARP[name]}" for name in ("header", "type", "bad", "invalid", "conflict", "timeout")}
        assert codes <= set(want), f"the script did not cause {sorted(codes - set(want))}"
        results = Counter((p.meta[0], p.meta[7]) for p in links)
        assert all(results[x] for x in [(0, 0), (0, REQUESTS)] + [(1, i) for i in range(REQUESTS + 1)]), f"results {dict(results)}"

    host = ArpHost("burst", want)
    expected = [answer for answer in (host.frame(p, tagged=True) for p in stim["burst"][1]) if answer]
    dropped = subsequence("burst", ports["burst"].packets, expected)
    assert (dropped > 0) == (mode == "stall"), f"burst: {dropped} requests without an answer"
    want[f"burst_arp_{ARP['no_room']}"] += dropped
    assert events == +want, f"events {sorted((events - want).items())} too many, {sorted((want - events).items())} missing"
    return {"burst": lambda p: len(p.data)}


def subsequence(name, got, expected):
    """Checks that got is expected without some of its packets, returns how many are missing."""
    rest = iter(expected)
    for i, (data, bad) in enumerate(got):
        assert any((p.data, p.bad) == (data, bad) for p in rest), f"{name}: packet {i} of {len(got)} is wrong, came twice or in the wrong order: {data.hex()} bad {bad}"
    return len(expected) - len(got)


# the whole endpoint

STORE = 512
PING_FAULTS = ["none"] * 8 + ["pad", "pad", "checksum", "checksum", "type", "code", "cut", "cut", "limited", "subnet", "bad", "bad", "short", "long", "offset"]


def ping_frame(rng, l, fault):
    """An echo request with l bytes behind the first four, and whether it is marked bad."""
    src, dst, peer = 0xc0a80100 | rng.randint(2, 99), IP, b"\x02" + rng.randbytes(5)
    kind, code, data = 8, 0, rng.randbytes(l)
    if fault == "type":
        kind = rng.choice([0, 3, 5, 9, 13])
    if fault == "code":
        code = rng.randint(1, 255)
    if fault == "short":
        data = b""
    if fault == "long":
        data = rng.randbytes(STORE + rng.randint(1, 200))
    if fault in ("limited", "subnet"):
        dst = {"limited": 0xffffffff, "subnet": 0xc0a801ff}[fault]
    if rng.random() < 0.1 and len(data) >= 4:
        # a sum that makes the checksum of request or reply 0 or ffff
        total = rng.choice([0xffff, 0x0800, 0x07ff, 0xf7ff])
        data = b"\0\0" + data[2:]
        data = struct.pack("!H", (total - ones_sum(bytes([kind, code]) + data)) % 0xffff) + data[2:]
    if rng.random() < 0.05:
        data = bytes(len(data))
    checksum = 0xffff - ones_sum(bytes([kind, code]) + b"\0\0" + data)
    if fault == "checksum":
        checksum ^= 1 << rng.randint(0, 15)
    message = struct.pack("!BBH", kind, code, checksum) + data
    if fault == "short":
        message = message[:rng.randint(0, 3)]
    head = ipv4_header(src, dst, 1, 20 + len(message), rng.getrandbits(6), rng.getrandbits(8), 0, rng.randint(1, 99) if fault == "offset" else 0, rng.getrandbits(16))
    frame = ethernet(BROADCAST if dst != IP else MAC, peer, 0x0800, head + message)
    if fault == "pad":
        frame += rng.randbytes(rng.randint(1, 30))
    if fault == "cut":
        frame = frame[:rng.randrange(len(frame))]
    return frame, fault == "bad"


def stack_stimulus(n, mode, rng):
    ping, recv, send, plain = [], [], [], []
    if mode == "stall":
        for l in lengths(n, mode, rng) + [rng.randint(0, 60) for _ in range(300)]:
            if rng.random() < 0.6:
                ping.append(Packet(b"", *ping_frame(rng, l, rng.choice(PING_FAULTS))))
            else:
                ping.append(Packet(b"", *arp_frame(rng, rng.choice(ARP_FAULTS), fixed=True)))
        for l in lengths(n, mode, rng) + [rng.randint(0, 60) for _ in range(200)] + [STORE - 1, STORE, STORE + 1, STORE + n, 700]:
            recv.append(Packet(b"", damaged(rng, l, rng.choice(FAULTS), False), rng.random() < 0.1))
        for l in lengths(n, mode, rng) + [STORE - 1, STORE, STORE + 1, STORE + n, 700]:
            dst = rng.choice([0xc0a80100 | rng.randint(2, 9)] * 6 + [rng.getrandbits(32), 0xffffffff, 0xc0a801ff, 0xe0000000 | rng.getrandbits(28), 0xc0a801fe])
            link = rng.randbytes(6) if rng.random() < 0.1 else None
            send.append(Packet(send_meta(link, dst, rng.getrandbits(16), rng.getrandbits(16), rng.getrandbits(16), rng.getrandbits(16)), rng.randbytes(l), l <= STORE and rng.random() < 0.1))
            link = rng.choice([None] * 6 + [MAC, BROADCAST, rng.randbytes(5) + b"\0"])
            plain.append(Packet(send_meta(link, rng.choice([IP, IP, 0xffffffff, 0xc0a801ff, 0xc0a80165]), rng.getrandbits(16), rng.getrandbits(16), 0, 0), rng.randbytes(l), l <= STORE and rng.random() < 0.1))
    else:
        for l in lengths(n, mode, rng):
            for packets, frame in ((ping, ping_frame(rng, l, "none")[0]), (recv, damaged(rng, l, "none", False))):
                packets.append(Packet(b"", frame + bytes(max(0, 60 - len(frame)))))
            send.append(Packet(send_meta(None, 0xc0a80102, 1, 2, 0, 0), rng.randbytes(l)))
            plain.append(Packet(send_meta(None, IP, 1, 2, 0, 0), rng.randbytes(l)))
    return {"ping": (0, ping), "recv": (0, recv), "send": (152, send), "plain": (152, plain)}


def check_plain(stim, port, want):
    """The endpoint without ARP that sends to its own MAC receives what is addressed to it."""
    expected = []
    for p in stim:
        has_link, link, dst, sport, dport, _, _ = struct.unpack("!B6sIHHHH", p.meta)
        if len(p.data) > STORE or p.bad:
            want[f"plain_udp_{UDP['tx_long' if len(p.data) > STORE else 'tx_bad']}"] += 1
            continue
        datagram = udp_packet(IP, dst, sport, dport, p.data)
        mac = link if has_link else group_mac(next_hop(dst)) or MAC
        frame = ethernet(mac, MAC, 0x0800, ipv4_header(IP, dst, 17, 20 + len(datagram), DSCP, TTL, ecn=ECN) + datagram)
        packet = receive("plain", Packet(b"", frame), want)
        if packet:
            udp, data, bad = receive_udp("plain", packet[0], packet[2], packet[3], want)
            expected.append(Packet(udp + packet[0] + packet[1], data, bad))
    same("plain", port, expected, 336)


def ping_reply(head, lower, body, bad, want):
    if len(body) < 4:
        want[f"stack_icmp_{ICMP['header']}"] += 1
        return None
    src, dst = struct.unpack("!II", head[12:20])
    if body[:2] != b"\x08\0" or dst != IP:
        want[f"stack_icmp_{ICMP['other']}"] += 1
        return None
    if bad or ones_sum(body) != 0xffff:
        return "bad"
    if len(body) > STORE + 4:
        return "long"
    message = b"\0\0\0\0" + body[4:]
    # where 0 and ffff mean the same the reply has ffff, which is also right for a message of zeros
    message = message[:2] + struct.pack("!H", 0xffff - ones_sum(message) or 0xffff) + message[4:]
    assert ones_sum(message) == 0xffff
    return Packet(b"", ethernet(lower[6:12], MAC, 0x0800, ipv4_header(IP, src, 1, 20 + len(message), DSCP, TTL, ecn=ECN) + message))


def check_stack(n, mode, stim, ports, events):
    want, stall = Counter(), mode == "stall"
    arp, pings, datagrams, metas, lost = ArpHost("stack", want), [], [], [], Counter()
    arp_replies = []
    for p in stim["ping"][1] + stim["recv"][1]:
        if p.data[12:14] == b"\x08\x06" and p.data[:6] in (MAC, BROADCAST):
            arp_replies += filter(None, [arp.frame(p)])
            continue
        packet = receive("stack", p, want)
        if not packet:
            continue
        head, lower, body, bad = packet
        if head[9] == 1:
            reply = ping_reply(head, lower, body, bad, want)
            if isinstance(reply, str):
                lost[f"ping {reply}"] += 1
            elif reply:
                pings.append(reply)
            continue
        datagram = receive_udp("stack", head, body, bad, want)
        if datagram:
            udp, data, bad = datagram
            if bad or len(data) > STORE:
                lost["recv bad" if bad else "recv long"] += 1
            else:
                datagrams.append(Packet(udp + head + lower, data))

    sent, hops = [], set()
    for p in stim["send"][1]:
        has_link, link, dst, sport, dport, _, _ = struct.unpack("!B6sIHHHH", p.meta)
        if len(p.data) > STORE or p.bad:
            want[f"stack_udp_{UDP['tx_long' if len(p.data) > STORE else 'tx_bad']}"] += 1
            continue
        hop = next_hop(dst)
        mac = link if has_link else group_mac(hop) or lookup(hop)
        if not has_link and not group_mac(hop):
            hops.add(hop)
        if mac is None:
            want[f"stack_ipv4_{IPV4['link']}"] += 1
            continue
        datagram = udp_packet(IP, dst, sport, dport, p.data)
        sent.append(Packet(b"", ethernet(mac, MAC, 0x0800, ipv4_header(IP, dst, 17, 20 + len(datagram), DSCP, TTL, ecn=ECN) + datagram)))

    # the frames on the wire by what they are
    wire = {name: Port() for name in ("ping", "send", "reply", "request")}
    for frame, end in zip(ports["wire"].packets, ports["wire"].ends):
        data = frame[0]
        name = {1: "ping", 17: "send"}.get(data[23]) if data[12:14] == b"\x08\0" else {1: "request", 2: "reply"}.get(data[21])
        assert name, f"wire: what is {data.hex()}"
        wire[name].packets.append(frame)
        wire[name].metas.append(0)
        wire[name].ends.append(end)
    same("send", wire["send"], sent, 0)
    ports["ping"], ports["send"] = wire["ping"], wire["send"]

    # ARP requests: for next hops only, two for an address that does not answer
    asked = Counter(wire_frame[0][38:42] for wire_frame in wire["request"].packets)
    for data, bad in wire["request"].packets:
        ip = int.from_bytes(data[38:42], "big")
        assert ip in hops and (data, bad) == arp_request(ip).key()[1:], f"request {data.hex()} bad {bad}"
    timeouts = events[f"stack_arp_{ARP['timeout']}"]
    absent = sum(count for ip, count in asked.items() if ip[3] == 254)
    assert absent == 2 * timeouts, f"{absent} requests for absent hosts, {timeouts} times given up"
    want[f"stack_arp_{ARP['timeout']}"] = timeouts

    # what a full store drops depends on the time, it counts as one or the other when the packet is also bad
    want[f"stack_arp_{ARP['no_room']}"] = subsequence("ARP replies", wire["reply"].packets, arp_replies)
    want[f"stack_icmp_{ICMP['reply']}"] = len(wire["ping"].packets)
    no_ping = subsequence("ping", wire["ping"].packets, pings)
    got = Port()
    got.packets = [(meta.to_bytes(42, "big") + data, bad) for meta, (data, bad) in zip(ports["recv"].metas, ports["recv"].packets)]
    no_recv = subsequence("recv", got.packets, [Packet(b"", p.meta + p.data) for p in datagrams])
    for bad, full, count, name in ((f"stack_icmp_{ICMP['bad']}", f"stack_icmp_{ICMP['no_room']}", no_ping, "ping"), ("stack_rx_bad", "stack_rx_full", no_recv, "recv")):
        total = count + lost[f"{name} bad"] + lost[f"{name} long"]
        assert events[bad] + events[full] == total and events[bad] <= lost[f"{name} bad"], f"{name}: {events[bad]} bad and {events[full]} without room, {total} are missing"
        want[bad], want[full] = events[bad], events[full]
        assert count > 0 or not stall or (name == "ping" and n == 1), f"{name}: the store was never full"
    check_plain(stim["plain"][1], ports["plain"], want)
    assert events == +want, f"events {sorted((events - want).items())} too many, {sorted((want - events).items())} missing"
    if stall:
        refused = want[f"stack_ipv4_{IPV4['link']}"]
        assert 0 < timeouts < refused, f"{refused} packets to absent hosts, {timeouts} times given up"
        print(f"  {len(pings) - no_ping} of {len(pings)} pings, {len(got.packets)} of {len(datagrams)} datagrams, {len(sent)} sent, {sum(asked.values())} ARP requests, {len(wire['reply'].packets)} replies")
    stim["ping"] = 0, [Packet(b"", data) for data, _ in wire["ping"].packets]
    stim["recv"] = 0, [Packet(b"", data) for data, _ in ports["recv"].packets]
    return {"ping": lambda p: len(p.data), "recv": lambda p: 42 + len(p.data), "send": lambda p: 42 + len(p.data), "plain": lambda p: 42 + len(p.data)}


# native layers against the wrapped stack

# The wrapped stack accepts every address, passes fragments on and does not check the UDP checksum. A length field
# below the header length leaves a bad packet, the native layers drop it. It also answers these ARP requests.
ONLY_WRAPPED_ARP = {"conflict", "group", "mac", "inverse"}
ONLY_WRAPPED = {"mac", "multicast", "group", "ip", "more", "offset", "udp_wrong", "length", "udp_tiny"}


def wrapped_stimulus(n, mode, rng):
    stall, sends = mode == "stall", []
    for i, l in enumerate(lengths(n, mode, rng)):
        # AXI4-Stream has no empty packets
        data = rng.randbytes(max(1, l))
        dst = rng.choice([0xc0a80102, 0xc0a80103, 0x08080808, 0xffffffff, 0xc0a801ff])
        if stall and i % 40 == 5:
            dst = 0xc0a801fe
        sport, dport = rng.getrandbits(16), rng.getrandbits(16)
        if i % 8 == 0:
            sport = udp_checksum(IP, dst, struct.pack("!HHHH", 0, dport, 8 + len(data), 0), data)
        sends.append(Packet(send_meta(None, dst, sport, dport, rng.getrandbits(16), rng.getrandbits(16)), data, stall and rng.random() < 0.25))
    frames = []
    for _ in range(150 if stall else 0):
        fault = rng.choice(ARP_FAULTS + ["mac", "inverse"])
        frame, bad = arp_frame(rng, fault, fixed=True)
        while fault == "group" and frame[31:32] in b"\2\3":
            # the wrapped stack would send to the group address from then on
            frame, bad = arp_frame(rng, fault, fixed=True)
        frames.append((Packet(b"", frame or b"\0", bad), "arp " + fault))
        if rng.random() < 0.2:
            frames.append((Packet(b"", ping_frame(rng, rng.randint(4, 60), "none")[0]), "ping"))
    for l in lengths(n, mode, rng) + ([rng.randint(1, 60) for _ in range(400)] if stall else []):
        fault = rng.choice([f for f in FAULTS if f not in ("raw", "untagged", "tagged", "vid", "provider")]) if stall else "none"
        frame = damaged(rng, l, fault, False)
        frames.append((Packet(b"", frame or b"\0", stall and rng.random() < 0.15), fault))
    rng.shuffle(frames)
    packets = [p for p, _ in frames]
    wrapped_stimulus.faults = [fault for _, fault in frames]
    return {"native_tx": (152, sends), "wrapped_tx": (152, sends), "native_rx": (0, packets), "wrapped_rx": (0, packets)}


def check_wrapped(n, mode, stim, ports, events):
    seen, sides = Counter(), {}
    for name in ("native", "wrapped"):
        kinds = sides[name] = defaultdict(list)
        for frame in ports[f"{name}_tx"].packets:
            data = frame[0]
            kinds[{0x0800: data[23], 0x0806: "request" if data[21] == 1 else "reply"}[int.from_bytes(data[12:14], "big")]].append(frame)
    ours, theirs = sides["native"], sides["wrapped"]
    assert set(ours) <= {1, 17, "request", "reply"} and set(theirs) <= {17, "request", "reply"}, f"kinds {set(ours)}, {set(theirs)}"

    # ARP requests: the same bytes, four for each time an address does not answer. The wrapped stack also remembers hosts
    # it only overhears and need not ask for them
    allowed = {arp_request(ip).key()[1:] for ip in (0xc0a80102, 0xc0a80103, GATEWAY, 0xc0a801fe)}
    assert set(theirs["request"]) <= set(ours["request"]) <= allowed and len(set(theirs["request"])) >= 3, "ARP requests differ"
    absent = arp_request(0xc0a801fe).key()[1:]
    assert ours["request"].count(absent) % 4 == theirs["request"].count(absent) % 4 == 0, "requests to the absent host"
    seen["ARP requests"] = len(ours["request"])

    # ARP and ping replies: the native stack may leave some out when it has no room
    host, both, more, pings = ArpHost("native", Counter()), [], [], []
    for p, fault in zip(stim["native_rx"][1], wrapped_stimulus.faults):
        if fault == "ping":
            packet = receive("native", p, Counter())
            pings.append(ping_reply(packet[0], packet[1], packet[2], packet[3], Counter()))
        if not fault.startswith("arp"):
            continue
        reply = host.frame(p)
        both += filter(None, [reply])
        if fault[4:] in ONLY_WRAPPED_ARP:
            assert reply is None, f"native: {fault} answered"
            op, mac, ip, _, target = struct.unpack("!H6sI6sI", p.data[20:42])
            if op in (1, 8) and target == IP:
                reply = Packet(b"", ethernet(mac, MAC, 0x0806, arp_packet(op + 1, MAC, IP, mac, ip)))
                seen["ARP only wrapped"] += 1
        more += filter(None, [reply])
    assert subsequence("wrapped ARP", theirs["reply"], more) == 0, "wrapped: ARP replies are missing"
    lost = subsequence("native ARP", ours["reply"], both)
    seen["ARP replies equal"] = len(ours["reply"])
    seen["ARP without room"] = lost
    assert 4 * lost <= len(both), f"native: {lost} of {len(both)} ARP replies are missing"
    subsequence("native ping", ours[1], pings)
    seen["ping only native"] = len(ours[1])

    # sent frames: equal but for two cases
    native, wrapped = iter(ours[17]), iter(theirs[17])
    for i, p in enumerate(stim["native_tx"][1]):
        if struct.unpack("!B6sIHHHH", p.meta)[2] == 0xc0a801fe:
            seen["absent host"] += 1
            continue
        theirs, their_bad = next(wrapped, (None, None))
        assert theirs, f"wrapped_tx: only {i} frames"
        if p.bad:
            # the native store does not send what the application marked bad
            assert their_bad, f"wrapped_tx: frame {i} is not marked bad"
            seen["bad dropped"] += 1
            continue
        ours, our_bad = next(native, (None, None))
        assert ours and not our_bad and not their_bad, f"frame {i}: native bad {our_bad}, wrapped bad {their_bad}"
        if theirs[40:42] == b"\0\0":
            # a checksum of zero means none, RFC 768 sends ones instead
            assert ours[40:42] == b"\xff\xff", f"frame {i}: checksum {ours[40:42].hex()}, expected ffff"
            theirs = theirs[:40] + ours[40:42] + theirs[42:]
            seen["zero checksum"] += 1
        assert ours == theirs, f"frame {i}\n  native  {ours.hex()}\n  wrapped {theirs.hex()}"
        seen["frames equal"] += 1
    assert next(native, None) is None and next(wrapped, None) is None, "frames left over"

    # received datagrams, the random MAC of the sender identifies the frame
    def by_sender(port):
        found = {}
        for meta, (data, bad) in zip(port.metas, port.packets):
            head = meta.to_bytes(42, "big")
            assert found.setdefault(head[34:40], (head, data, bad)) == (head, data, bad), "a datagram came twice"
        return found
    native, wrapped, want = by_sender(ports["native_rx"]), by_sender(ports["wrapped_rx"]), 0
    for p, fault in zip(stim["native_rx"][1], wrapped_stimulus.faults):
        if fault == "ping" or fault.startswith("arp"):
            continue
        ours, theirs = native.pop(p.data[6:12], None), wrapped.pop(p.data[6:12], None)
        if fault in ONLY_WRAPPED:
            assert ours is None or fault == "udp_wrong" and ours[2], f"native_rx: {fault} accepted"
            if len(p.data) <= 42:
                assert theirs is None or theirs[2], f"wrapped_rx: {fault}, empty datagram accepted"
            elif fault in ("length", "udp_tiny"):
                assert theirs and theirs[2], f"wrapped_rx: {fault} not marked bad"
            elif fault == "udp_wrong":
                assert theirs, f"wrapped_rx: {fault} dropped"
            else:
                plain = p.data[34:42] + p.data[14:34] + p.data[:14], p.data[42:], p.bad
                assert theirs == plain, f"wrapped_rx: {fault}\n  got  {theirs}\n  want {plain}"
            seen["only wrapped"] += 1
        elif ours and not ours[1]:
            # no empty packets on AXI4-Stream, the wrapped stack drops them or passes the padding as a bad one
            assert theirs is None or theirs[2], f"wrapped_rx: {fault}, empty datagram accepted"
            seen["empty"] += 1
        else:
            assert ours == theirs, f"{fault}: {p.data.hex()} bad {p.bad}\n  native  {ours}\n  wrapped {theirs}"
            seen["datagrams equal" if ours else "both drop"] += 1
    assert not native and not wrapped, "datagrams from nowhere"
    print("  " + ", ".join(f"{count} {what}" for what, count in sorted(seen.items())))
    return {}


if __name__ == "__main__":
    main({"send": (send_stimulus, check_send), "receive": (receive_stimulus, check_receive), "arp": (arp_stimulus, check_arp), "stack": (stack_stimulus, check_stack),
          "wrapped": (wrapped_stimulus, check_wrapped)}, partial=("ping", "recv"))

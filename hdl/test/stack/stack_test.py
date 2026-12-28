#!/usr/bin/env python3
"""Reference model of the packet blocks: TestHeaders and TestPackets. See packet_model.py for the arguments."""
from collections import Counter

from packet_model import Packet, Port, lengths, main, ones_sum, same

# header lengths from the top layer down
TEST_HEADERS = [3, 8, 20, 4, 14]
ARP_HEADERS = [28, 14]


def wire(headers, meta, data):
    """Frame of a packet: the metadata holds the top layer first, the wire the bottom layer."""
    parts, at = [], 0
    for size in headers:
        parts.append(meta[at:at + size])
        at += size
    return b"".join(reversed(parts)) + data


def header_stimulus(n, mode, rng):
    """Player name to (metadata width in bits, packets)."""
    stall = mode == "stall"
    data = rng.randbytes
    bad = lambda: stall and rng.random() < 0.25
    out = {}
    top = sum(TEST_HEADERS)
    out["tx"] = 8 * top, [Packet(data(top), data(l), bad()) for l in lengths(n, mode, rng)]
    frames = [Packet(b"", data(top + l), bad()) for l in lengths(n, mode, rng)]
    if stall:
        frames += [Packet(b"", data(l), bad()) for l in list(range(top)) * 2]
        rng.shuffle(frames)
    out["rx"] = 0, frames
    top = sum(ARP_HEADERS)
    out["arp"] = 8 * top, [Packet(data(top), data(l), bad()) for l in lengths(n, mode, rng)]
    out["same"] = 0, [Packet(b"", data(l), bad()) for l in lengths(n, mode, rng)]
    return out


def packet_stimulus(n, mode, rng):
    stall = mode == "stall"
    data = rng.randbytes
    bad = lambda: stall and rng.random() < 0.25
    size = max(40, 2 * n + 12)
    out = {}
    trims = []
    for l in lengths(n, mode, rng):
        cut = rng.choice([l, l, rng.randint(0, l), rng.randint(0, l), l + rng.randint(1, 5)]) if stall else max(1, l - 3)
        trims.append(Packet(cut.to_bytes(2, "big") + data(2), data(l), bad()))
    out["trim"] = 32, trims
    out["sum"] = 24, [Packet((rng.getrandbits(23) if i % 7 else 0).to_bytes(3, "big"), data(l), bad()) for i, l in enumerate(lengths(n, mode, rng))]
    # a header as metadata, its words go into the sum
    out["late"] = 160, [Packet(data(20) if i % 7 else b"\xff" * 20, data(l), bad()) for i, l in enumerate(lengths(n, mode, rng))]
    # jumbo packets with the largest words, the accumulator must not overflow
    if stall:
        out["sum"][1].extend(Packet(b"\xff\xff\xff", b"\xff" * l) for l in (1500, 9000))
    checks = []
    for i, l in enumerate(lengths(n, mode, rng)):
        payload = data(l)
        init = 0xffff - ones_sum(payload) + 0xffff * rng.randint(0, 100)
        if i % 3 == 0:
            init = (init + rng.randint(1, 0xfffe)) & 0xffffff
        enable = i % 5 != 0
        checks.append(Packet((enable << 24 | init).to_bytes(4, "big"), payload, bad()))
    out["check"] = 25, checks
    out["demux"] = 8, [Packet(data(1), data(l), bad()) for l in lengths(n, mode, rng)]
    out["single"] = 0, [Packet(b"", data(l), bad()) for l in lengths(n, mode, rng)]
    for mux in ("fair", "order"):
        for source in range(3):
            some = lengths(n, mode, rng)
            if stall:
                rng.shuffle(some)
            some = some[:200] if stall else [size] * 200
            out[f"{mux}{source}"] = 16, [Packet((source << 12 | i).to_bytes(2, "big"), data(l), bad()) for i, l in enumerate(some)]
    for name in ("keep", "wait", "drop"):
        some = lengths(n, mode, rng, min(size, 140))
        if stall:
            cap = capacity(n, 512 if name == "drop" else 256)
            some += [cap * n - 1, cap * n, cap * n + 1, (cap + 1) * n, (cap + 1) * n + 1, 3 * cap * n] * 4
            rng.shuffle(some)
        out[name] = 16, [Packet(i.to_bytes(2, "big"), data(l), bad()) for i, l in enumerate(some)]
    return out


def capacity(n, size):
    beats, room = -(-size // n), 2
    while room < beats:
        room *= 2
    return room


def check_headers(n, mode, stim, ports, events):
    _, packets = stim["tx"]
    same("tx", ports["tx"], [Packet(b"", wire(TEST_HEADERS, p.meta, p.data), p.bad) for p in packets], 0)
    top, expected, short = sum(TEST_HEADERS), [], 0
    for p in stim["rx"][1]:
        if len(p.data) < top:
            short += 1
            continue
        parts, at = [], 0
        for size in reversed(TEST_HEADERS):
            parts.append(p.data[at:at + size])
            at += size
        expected.append(Packet(b"".join(reversed(parts)), p.data[top:], p.bad))
    same("rx", ports["rx"], expected, 8 * top)
    same("arp", ports["arp"], stim["arp"][1], 8 * sum(ARP_HEADERS))
    same("same", ports["same"], [Packet(b"", bytes(range(20)) + p.data, p.bad) for p in stim["same"][1]], 0)
    assert events == Counter(rx_short=short) - Counter(), f"events {dict(events)}, expected {short} short"
    return {"tx": lambda p: top + len(p.data), "rx": lambda p: len(p.data), "arp": lambda p: 42 + len(p.data)}


def check_packets(n, mode, stim, ports, events):
    want = Counter()

    expected = []
    for p in stim["trim"][1]:
        cut = int.from_bytes(p.meta[:2], "big")
        want["trim_short"] += len(p.data) < cut
        expected.append(Packet(p.meta, p.data[:cut], p.bad or len(p.data) < cut))
    same("trim", ports["trim"], expected, 32)

    with_sum = lambda p, init: Packet(p.meta + ones_sum(p.data, init).to_bytes(2, "big") + len(p.data).to_bytes(2, "big"), p.data, p.bad)
    same("sum", ports["sum"], [with_sum(p, int.from_bytes(p.meta, "big")) for p in stim["sum"][1]], 56)
    same("late", ports["late"], [with_sum(p, ones_sum(p.meta)) for p in stim["late"][1] if not p.bad], 192)
    want["late_bad"] = sum(p.bad for p in stim["late"][1])

    expected = []
    for p in stim["check"][1]:
        word = int.from_bytes(p.meta, "big")
        wrong = bool(word >> 24) and ones_sum(p.data, word & 0xffffff) != 0xffff
        want["check_error"] += wrong
        expected.append(Packet(p.meta, p.data, p.bad or wrong))
    same("check", ports["check"], expected, 25)

    routed = [[], [], []]
    for p in stim["demux"][1]:
        m = p.meta[0]
        route = 0 if m % 4 == 0 else 1 if m % 4 == 1 else 2 if m >= 128 else None
        if route is None:
            want["demux_drop"] += 1
        else:
            routed[route].append(p)
    for i in range(3):
        same(f"demux{i}", ports[f"demux{i}"], routed[i], 8)

    same("single", ports["single"], stim["single"][1], 0)
    for mux in ("fair", "order"):
        port, order = ports[mux], [m >> 12 for m in ports[mux].metas]
        for source in range(3):
            only = Port()
            only.metas = [m for m in port.metas if m >> 12 == source]
            only.packets = [d for m, d in zip(port.metas, port.packets) if m >> 12 == source]
            same(f"{mux}{source}", only, stim[f"{mux}{source}"][1], 16)
        if mode == "free" and mux == "fair":
            assert all(set(order[i:i + 3]) == {0, 1, 2} for i in range(3, 590, 3)), "fair: a source got two turns"
        if mode == "free" and mux == "order":
            assert order == sorted(order), "order: a lower source had to wait"

    for name, size in (("keep", 256), ("wait", 256)):
        room, expected = capacity(n, size), []
        for p in stim[name][1]:
            reject = name == "wait" and p.bad and p.beats(n) <= room + 1
            if reject:
                want[f"{name}_bad"] += 1
            elif p.beats(n) > room:
                want[f"{name}_full"] += 1
            else:
                expected.append(p)
        same(name, ports[name], expected, 16)

    # which packets overflow depends on the timing, the rest must be unharmed, in order and accounted for
    port, sent = ports["drop"], stim["drop"][1]
    ids = port.metas
    assert ids == sorted(set(ids)), "drop: order"
    same("drop", port, [sent[i] for i in ids], 16)
    assert not any(sent[i].bad for i in ids), "drop: a bad packet passed"
    lost = len(sent) - len(ids)
    want["drop_bad"], want["drop_full"] = events["drop_bad"], events["drop_full"]
    assert lost == events["drop_bad"] + events["drop_full"], f"drop: {lost} packets missing, events {dict(events)}"
    assert events["drop_bad"] <= sum(p.bad for p in sent), "drop: too many bad"
    assert (events["drop_full"] > 0) == (mode == "stall"), f"drop: {events['drop_full']} packets did not fit"

    assert events == +want, f"events {dict(events)}, expected {dict(+want)}"
    plain = lambda p: len(p.data)
    return {name: plain for name in ("trim", "sum", "check", "single", "keep", "wait", "drop", "late")}


main({"headers": (header_stimulus, check_headers), "packets": (packet_stimulus, check_packets)})

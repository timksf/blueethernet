"""Playback files, log parsing and rate check shared by the tests of the stack.

<test>.py gen <part> <n> <stall|free> <dir>      write the files that mkPlayer reads
<test>.py check <part> <n> <stall|free> <dir>    judge <dir>/run.log

stall: random packets under random stalls. free: every length repeated without stalls, also checks the rate.
"""
import random
import sys
from collections import Counter, defaultdict
from itertools import groupby

REPEAT = 12
# line rate as wire bytes per clock cycle: 1G at 125 MHz, 2.5G, 5G and 10G at 156.25, 25G at 195.3, 40G at 200, 100G at 322.3
WIRE = {1: 1.0, 2: 2.0, 4: 4.0, 8: 8.0, 16: 16.0, 32: 25.0, 64: 38.8}


class Packet:
    def __init__(self, meta, data, bad=False):
        self.meta, self.data, self.bad = meta, bytes(data), bool(bad)

    def key(self):
        return self.meta, self.data, self.bad

    def beats(self, n):
        return max(1, -(-len(self.data) // n))


def ones_sum(data, init=0):
    data = data + b"\0" * (len(data) % 2)
    total = init + sum(data[i] << 8 | data[i + 1] for i in range(0, len(data), 2))
    return 0 if total == 0 else (total - 1) % 0xffff + 1


def lengths(n, mode, rng, top=None):
    top = top or max(40, 2 * n + 12)
    if mode == "free":
        return [l for l in range(1, top + 1, 1 if top < 80 else 2) for _ in range(REPEAT)]
    return list(range(top + 1)) + [rng.randint(0, top) for _ in range(150)]


def write(path, width, words, count):
    if len(words) > count:
        sys.exit(f"{path}: {len(words)} words, room for {count}")
    digits = (width + 4) // 4
    with open(path, "w") as f:
        for word in words:
            f.write(f"{1 << width | word:0{digits}x}\n")
        f.write(("0" * digits + "\n") * (count - len(words)))


def generate(stimulus, n, folder):
    count_bits = n.bit_length()
    for name, (width, packets) in stimulus.items():
        write(f"{folder}/{name}_meta.hex", width, [int.from_bytes(p.meta, "big") for p in packets], 1024)
        beats = []
        for p in packets:
            for at in range(0, max(1, len(p.data)), n):
                chunk = p.data[at:at + n]
                last = at + n >= len(p.data)
                # unused bytes hold a pattern that must not show up anywhere
                raw = int.from_bytes(chunk + b"\xee" * (n - len(chunk)), "little")
                beats.append(((raw << count_bits | len(chunk)) << 1 | last) << 1 | (last and p.bad))
        write(f"{folder}/{name}_data.hex", 8 * n + count_bits + 2, beats, max(4096, 65536 // n))


class Port:
    def __init__(self):
        self.metas, self.packets, self.ends, self.sizes = [], [], [], []
        self.current, self.beats = b"", 0


def read_log(n, path):
    ports, events, ended = defaultdict(Port), Counter(), False
    for line in open(path):
        f = line.split() or [""]
        if f[0] == "M":
            ports[f[1]].metas.append(int(f[3], 16))
        elif f[0] == "D":
            port = ports[f[1]]
            cycle, count, last, bad = map(int, f[2:6])
            assert count == n or last, f"{f[1]}: beat with {count} bytes inside a packet"
            assert count > 0 or (last and not port.beats), f"{f[1]}: beat without bytes at the end of a packet"
            port.current += bytes.fromhex(f[6])[::-1][:count]
            port.beats += 1
            if last:
                port.packets.append((port.current, bool(bad)))
                port.ends.append(cycle)
                port.sizes.append(port.beats)
                port.current, port.beats = b"", 0
        elif f[0] == "E":
            events[f[1]] += 1
        elif f[0] == "END":
            ended = True
        else:
            # simulator messages, e.g. about a full FIFO
            raise AssertionError(line.strip())
    assert ended, "the simulation did not end"
    for name, port in ports.items():
        assert not port.beats, f"{name}: unfinished packet"
        assert len(port.metas) == len(port.packets), f"{name}: {len(port.metas)} metadata, {len(port.packets)} packets"
    return ports, events


def same(name, port, expected, width):
    got = [(m.to_bytes((width + 7) // 8, "big"), d, b) for m, (d, b) in zip(port.metas, port.packets)]
    want = [p.key() for p in expected]
    for i, (g, w) in enumerate(zip(got, want)):
        assert g == w, f"{name}: packet {i}\n  got  {g[0].hex()} {g[1].hex()} bad {g[2]}\n  want {w[0].hex()} {w[1].hex()} bad {w[2]}"
    assert len(got) == len(want), f"{name}: {len(got)} packets, expected {len(want)}"


def rates(n, stim, ports, frame_of, partial):
    """Cycles per packet of the repeated lengths against the time of the frame on the wire.

    partial names the ports behind a store that drops. Their stimulus is what came out, and as the input has no gaps
    the store is never empty at a length that takes too long.
    """
    worst = (0,)
    for name, frame in frame_of.items():
        packets, ends = stim[name][1], ports[name].ends
        assert len(ends) == len(packets), f"{name}: {len(ends)} of {len(packets)} packets"
        for _, group in groupby(range(len(packets)), lambda i: (i // REPEAT if name not in partial else len(packets[i].data))):
            group = list(group)
            assert len(group) > REPEAT // 2, f"{name}: {len(group)} packets of {len(packets[group[0]].data)} bytes are left"
            cycles = (ends[group[-1]] - ends[group[3]]) / (len(group) - 4)
            size = frame(packets[group[0]])
            slot = (max(60, size) + 24) / WIRE[n]
            worst = max(worst, (cycles / slot, name, size, cycles, slot))
    load, name, size, cycles, slot = worst
    assert load <= 1, f"rate: {name} needs {cycles:.2f} cycles for {size} bytes, the line gives {slot:.2f}"
    return f", worst load {100 * load:.0f} % ({name}, {size} bytes, {cycles:.2f} of {slot:.2f} cycles)"


def main(parts, partial=()):
    """parts: name to (stimulus, check). check returns the frame length functions of the ports whose rate counts."""
    if len(sys.argv) != 6 or sys.argv[1] not in ("gen", "check") or sys.argv[2] not in parts:
        sys.exit(f"{__doc__}\nparts: {', '.join(parts)}")
    action, part, n, mode, folder = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5]
    stimulus, check = parts[part]
    stim = stimulus(n, mode, random.Random(f"{part} {n} {mode}"))
    if action == "gen":
        return generate(stim, n, folder)
    try:
        ports, events = read_log(n, f"{folder}/run.log")
        frame_of = check(n, mode, stim, ports, events)
        note = rates(n, stim, ports, frame_of, partial) if mode == "free" and frame_of else ""
    except AssertionError as e:
        sys.exit(f"FAIL: {part} n = {n} {mode}: {e}")
    print(f"PASS: {part} n = {n} {mode}, {sum(len(p.packets) for p in ports.values())} packets out{note}")

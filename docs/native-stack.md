# Native protocol stack, design

Status: stages 1 to 3 are implemented in `hdl/src/stack` and tested in simulation, see [Evidence](#evidence): the packet
blocks, the Ethernet, VLAN, ARP, IPv4, ICMP and UDP layers and the ready made endpoint. The native variant of
`mkUdpRgmii` and its registers are still a proposal. Nothing has been synthesized or run on hardware.

## Goal

A set of Bluespec blocks for Ethernet, VLAN, ARP, IPv4, ICMP and UDP from which a design assembles the stack it needs:
a transmit only camera streamer, a full UDP endpoint with ping, raw Ethernet, or a host with its own IP protocol. One
source covers every datapath width, so the same blocks serve 100 Mb/s to 100 Gb/s.

The MAC stays the wrapped verilog-ethernet one. The stack ends at a packet interface, any MAC attaches there.

Left out: IP fragmentation and reassembly (fragments are dropped and counted), IPv4 options, DHCP, TCP. IPv6 is not
planned but the types leave room for it.

## Structure

```
                       application streams (UdpSend_t / UdpHeader_t metadata)
                              |                        ^
                          mkUdpTx                  mkUdpRx          other IpProtocol_t: mkIcmpEcho, user protocols
                              |                        |
                          mkPacketMux             mkPacketDemux     by IPv4 protocol
                              |                        |
      Resolver_ifc ------ mkIpv4Tx                 mkIpv4Rx
      (mkArp, static)         |                        |
                          mkPacketMux             mkPacketDemux     by EtherType: IPv4, ARP, user types
                              |                        |
                          (mkVlanTx)               (mkVlanRx)       optional
                              |                        |
                          mkEthTx                  mkEthRx          address filter
                              |                        |
                              +------ MacPort_ifc -----+            width conversion, clock crossing
                                          |
                             wrapped 1G RGMII, 100M RGMII, 10G/25G
```

Every box is a module that can be used alone. A stack that does not instantiate a block pays nothing for it.

## Core types

### Data

```bsv
//canonical form: count is n on every beat but the last, count 0 only as the single beat of an empty packet
typedef struct {
    Vector#(n, Bit#(8)) bytes;    //byte 0 is first on the wire
    ByteCount_t#(n)     count;
    Bool                last;
    Bool                bad;      //meaningful on the last beat only
} Beat_t#(numeric type n) deriving(Bits, Eq, FShow);
```

`n` is the width in bytes and the only speed parameter. A count replaces the AXI4-Stream `keep` mask, so holes in a
beat cannot be expressed. Adapters to `AXI4_Stream_Rd_Fab#(TMul#(n, 8), 1)` sit at the edge of the library.

### Packets

A packet is one metadata element and its beats, on separate channels, so wide metadata is stored once per packet and not
once per beat. The metadata never waits for the packet's data to be taken: a sink may insist on the metadata first.
The beats may arrive before it.

Metadata that depends on the whole packet, such as a computed checksum, breaks that rule. It has a type of its own,
`PacketLate_ifc`, which only `mkPacketStoreWith` accepts.

```bsv
interface PacketGet_ifc#(numeric type n, type m);
    interface PacketMeta_ifc#(m) meta;    //notEmpty, first and deq
    interface GetS#(Beat_t#(n))  data;
endinterface
```

A block that looks at metadata without taking it has to ask `notEmpty`. bsc drops the condition of `first` when the
value has no bits, as in `NoMeta_t`, or when a function given to `packet_map` ignores it. The block would then act on a
packet that is not there.

### Headers

A header is a plain struct with its fields in wire order. `deriving(Bits)` gives the layout, nothing else is written per
protocol to parse or build it.

```bsv
typedef struct {
    Bit#(16)  src;
    Bit#(16)  dst;
    UInt#(16) length;
    Bit#(16)  checksum;
} UdpHeader_t deriving(Bits, Eq, FShow);
```

Received layers stack up in the metadata type. A block works on the top layer and leaves the type below open:

```bsv
typedef struct {
    h hdr;
    l lower;
} Layer_t#(type h, type l) deriving(Bits, Eq, FShow);

module mkHeaderStrip#(PacketGet_ifc#(n, l) in)(PacketGet_ifc#(n, Layer_t#(h, l)));
module mkHeaderInsert#(PacketGet_ifc#(n, Layer_t#(h, l)) in)(PacketGet_ifc#(n, l));
```

The header length comes from `h` and the alignment from `h` and `n` at elaboration, so the byte shift is wiring and not
a shifter. A wrong stacking order, a missing layer or a width mismatch is a type error.

## Rules every block keeps

1. **Pull.** A block takes its source as a module argument and returns its output. A chain is a list of instances
   without `mkConnection`, and each boundary has one buffer. A group of blocks that gets its own synthesis boundary
   adds an input FIFO.
2. **Registered output.** Outputs are FIFOs. No combinational path runs through a block.
3. **Short stages.** One rule per concern, checksums and header decisions in stages of their own beside the data.
4. **Errors travel.** A block passes data on and sets `bad` on the last beat, it does not buffer to decide. Dropping
   happens in one place, `mkPacketStore`, where the design wants it.
5. **Receive never stalls on one consumer.** Each demultiplexer output that can block ends in a buffer that drops whole
   packets when full and counts them. Otherwise a slow UDP consumer would stop ARP.
6. **No reliance on bsc flags.** The blocks work with and without `-aggressive-conditions`.
7. **State is visible in one place.** Layers take `settings` as plain values and have a variant with the suffix `With`
   whose argument `on_event` is called with an enum value for every packet that is dropped or marked bad. Counters and
   sticky bits live in the register map.
8. **Metadata and data need room beside each other.** While the metadata of a packet passes register stages its beats
   wait. On wide paths a packet is one or two beats, so a layer with such stages puts `mkPacketSlack` ahead of them. The
   other way round a store takes the metadata with the last beat, so `mkInetCheck` holds it for all packets in its adder.
9. **A layer checks that a packet is for it.** `mkIpv4Rx` looks at the EtherType and `mkUdpRx` at the protocol, so both
   work without a demultiplexer in front.

## Configuration

Three levels, by when the choice is made:

| When | Mechanism | Examples |
| --- | --- | --- |
| Types | Type parameters | Width `n`, link address `l`, network address `a`, metadata below `m` |
| Elaboration | `Cfg_t` struct with `DefaultValue` | ARP entries, buffer depths, checksum mode |
| Run time | `settings` | MAC, IP, mask, gateway, TTL, DSCP, ECN, VLAN ID |

```bsv
typedef enum {
    UDP_SUM_NONE,     //send zero, which IPv4 allows
    UDP_SUM_STORE,    //hold each packet to compute it, one packet of latency and block RAM
    UDP_SUM_APP       //the application supplies it in the metadata
} UdpSum_t deriving(Bits, Eq, FShow);

typedef struct {
    ArpCfg_t   arp;           //entries, requests, interval, hold. Without entries all goes to settings.peer
    Integer    icmp_bytes;    //room for ping requests, 0 leaves ping out
    UdpTxCfg_t udp_tx;        //checksum mode and store
    Integer    rx_bytes;      //room for received datagrams, 0 passes them through and leaves bad to the application
    Integer    rx_packets;
} UdpStackCfg_t;
```

Defaults: one UDP endpoint as today, plus ping, the checksum check and a receive store of 4096 bytes that drops when it is
full. A received checksum is always checked, unless it is zero. With `rx_bytes` 0 a slow application also stops ARP and
ping.

## Blocks

| Package | Modules | Function |
| --- | --- | --- |
| `PacketStream` | `mkPacketFifo`, `packet_map`, `mkMetaStage`, `mkPacketSlack` | Types above, header and byte conversion, register stages for metadata, *done* |
| `NetHeaders` | | Header structs and protocol numbers, *done* |
| `HeaderEngine` | `mkHeaderStrip`, `mkHeaderInsert` | Any header at any width, *done* |
| `PacketRoute` | `mkPacketDemux`, `mkPacketFilter`, `mkPacketMux` | Whole packets, demultiplexer by a vector of match functions, multiplexer by order or round robin, *done* |
| `PacketStore` | `mkPacketStore` | Whole packets in block RAM, drops bad or overflowing ones or holds back the input, *done* |
| `PacketTrim` | `mkPacketTrim` | Cuts Ethernet padding to the length in the metadata, marks packets that are too short, *done* |
| `PacketWidth` | `mkWidthConvert`, `mkPacketCross` | Change `n`, cross clocks |
| `InetSum` | `mkInetSum`, `mkInetCheck` | One's complement sum over beats, into the metadata or checked into `bad`, adder tree registered by width, *done* |
| `NetLayer` | `mkStaticResolver`, `mkFunctionResolver` | What the layers ask of each other: send requests, typeclasses for received metadata, resolver interface, *done* |
| `EthLayer` | `mkEthRx`, `mkEthTx`, `mkVlanRx`, `mkVlanTx` | Addresses, filter, tags, *done* |
| `ArpLayer` | `mkArp` | Answers requests, resolves next hops, *done* |
| `Ipv4Layer` | `mkIpv4Rx`, `mkIpv4Tx`, `mkIpv4Host` | Header check and build, next hop choice, protocol list, *done* |
| `IcmpLayer` | `mkIcmpEcho` | Ping, *done* |
| `UdpLayer` | `mkUdpRx`, `mkUdpTx`, `udp_reply` | Ports, length, checksum, *done* |
| `UdpStack` | `mkUdpStack` | Ready made endpoint from `UdpStackCfg_t`, *done* |

The names avoid the existing `UDP` package and bluerf's `Pipe`, `Ctrl`, `Crc` and `PacketBuffer`, which may share a
search path. `BlueEthernet` does not export the stack, a design imports the packages it uses.

Packet blocks that drop or mark packets have a variant with the suffix `With` that takes an `Action` per event.

### Sending: each layer asks for what it needs

The application does not fill in raw headers. Each layer defines a small request type, builds its header from it and
passes a request to the layer below:

```bsv
typedef struct {
    a         dst;
    Maybe#(l) link;        //replies already know it and skip the resolver
    Bit#(8)   protocol;
    UInt#(16) length;
} NetSend_t#(type a, type l) deriving(Bits, Eq, FShow);
```

`mkUdpTx` works for every network address type `a`, `mkIpv4Tx` for every link address type `l`. The IPv4 block never
mentions a MAC address.

The length in a request has to be right, except with `UDP_SUM_STORE`: the store has the whole packet and counts it, so
the application need not know the length in advance. TTL, DSCP and ECN are settings of the IPv4 layer, not of a packet.

### Address resolution is an interface

```bsv
interface Resolver_ifc#(type a, type l);
    interface Put#(a)         request;
    interface Get#(Maybe#(l)) response;    //Invalid: no answer, the packet is dropped
endinterface
```

The IPv4 layer asks for the next hop: the destination on its own network, the gateway for others, all ones for a
broadcast. `mkArp` is one provider, `mkStaticResolver` another, a testbench or a CSR table a third. Replies carry the link
address they came from and pass through without a lookup. They still queue behind a waiting packet.

`mkArp` keeps these rules:

- **Table:** as in RFC 826, a known sender is updated by every ARP packet, a new one is added only when it talks to this
  host. The oldest entry makes room. Entries do not age, a host that moves announces itself. `clear` forgets everything.
- **Asking:** `requests` broadcasts, `interval` cycles apart (3 and 0.1 s at 125 MHz). The packet at the head waits and
  the ones behind it too. Without an answer the packet is dropped.
- **Hold:** after that, packets to the same address are dropped at once for `hold` cycles (1 s), so an absent peer does
  not stop the traffic to others again and again.
- **Not remembered:** address probes from 0.0.0.0 are answered only. Packets from a group MAC address or with this host's
  own IP address and another MAC are dropped, the second is reported as a conflict.
- **Receiving never waits.** A reply that finds no room on the transmit side is left out and counted.
- **Groups:** broadcast and multicast addresses give their MAC address without a request.

### UDP over any network layer

`mkUdpRx` needs the addresses and the protocol from the layer below and gets them from a typeclass:

```bsv
typeclass NetMeta#(type m, type a) dependencies(m determines a);
    function a       net_src(m meta);
    function a       net_dst(m meta);
    function Bit#(8) net_protocol(m meta);
endtypeclass
```

The pseudo header of the checksum is a sum of 16 bit words, so it works for an address of any size. IPv4 has an instance.
An IPv6 layer would add its own and use the same UDP block. `LinkMeta` does the same for Ethernet with and without a
VLAN tag.

### Protocols as a list

```bsv
typedef struct {
    Bit#(8) protocol;
    function Module#(PacketGet_ifc#(n, NetSend_t#(Ipv4Addr_t, l))) f(PacketGet_ifc#(n, Layer_t#(Ipv4Header_t, m)) rx) attach;
} IpProtocol_t#(numeric type n, type l, type m);
```

`mkIpv4Host` takes a vector of these and builds the demultiplexer, the handlers and the transmit multiplexer. ICMP and
UDP are two entries, and a user protocol is a third without a change to the library. This is the `TxFraming_t` idea from
bluerf. The handlers are modules passed as values, so `mkIpv4Host` is a plain `Module` and needs `liftModule` inside a
register map context.

## Example stacks

The tests build these stacks, the protocol list with a raw echo in place of `mkIcmpEcho`. `ipv4` is an `Ipv4Settings_t`
and `eth` an `EthSettings_t`.

The ready made endpoint with ARP and ping. `keep` picks the header fields the application needs, the rest is not stored:

```bsv
function UdpHeader_t keep(EthUdpMeta_t x) = x.hdr;

UdpStack_ifc#(1, UdpHeader_t) i_stack <- mkUdpStackWith(on_event, keep, defaultValue, settings);
```

A camera streamer to one fixed peer, without ARP or a receive path:

```bsv
let i_resolver <- mkStaticResolver(peer);
let i_udp      <- mkUdpTx(defaultValue, ipv4.addr, i_app.out);
let i_ip       <- mkIpv4Tx(ipv4, i_resolver, i_udp);
let i_eth      <- mkEthTx(eth.mac, i_ip);
```

The same on a VLAN:

```bsv
let i_ip       <- mkIpv4Tx(ipv4, i_resolver, i_udp);
let i_vlan     <- mkVlanTx(priority_code, vid, i_ip);
let i_eth      <- mkEthTx(eth.mac, i_vlan);
```

A host that answers ping and has a UDP service:

```bsv
Vector#(2, IpProtocol_t#(n, MacAddr_t, EthMeta_t)) protocols = newVector;
protocols[0] = IpProtocol_t { protocol: 1,  attach: mkIcmpEcho(ipv4.addr) };
protocols[1] = IpProtocol_t { protocol: 17, attach: mkUdpService };

let i_eth_rx   <- mkEthRx(eth, i_mac.out);
let i_host     <- mkIpv4Host(ipv4, i_resolver, protocols, i_eth_rx);
let i_eth_tx   <- mkEthTx(eth.mac, i_host);
```

## Speed

Speed is the width `n` times the clock. The hard part of a wider path is alignment, since a 14 byte header ends in the
middle of an 8 byte beat. The header engine handles that for all widths, so it is not a reason to stay at 1 Gb/s.
Adding width later would touch every block, which is why it is a parameter from the start.

Worst load at the packet length with the least margin. The endpoint is `mkUdpStack` with ARP and ping, and without
either. Send and receive are stacks from UDP to Ethernet put together from the layers, with and without a VLAN tag,
receive includes the host with two protocols. The header chains insert and strip five headers (Ethernet, VLAN, IPv4, UDP
and a 3 byte one that makes the alignment odd) or two (Ethernet, ARP). The other blocks are stores, trim, checksums and a
multiplexer, each alone. The slot is the frame with preamble, FCS and gap at line rate. At or below 100 % a block keeps
up with back to back packets of any tested length.

| Line rate | n | Clock | Endpoint | Send | Receive | Header chains | Other blocks |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1G | 1 | 125 MHz | 82 % | 82 % | 80 % | 80 % | 48 % |
| 2.5G | 2 | 156.25 MHz | 88 % | 86 % | 84 % | 81 % | 48 % |
| 5G | 4 | 156.25 MHz | 93 % | 93 % | 89 % | 83 % | 48 % |
| 10G | 8 | 156.25 MHz | 97 % | 97 % | 89 % | 86 % | 48 % |
| 25G | 16 | 195.3 MHz | 91 % | 91 % | 91 % | 91 % | 57 % |
| 40G | 32 | 200 MHz | 84 % | 84 % | 84 % | 84 % | 84 % |
| 100G | 64 | 322.3 MHz | 87 % | 87 % | 87 % | 87 % | 87 % |

The test fails when a load exceeds 100 %. It measures one direction at a time. Pings and datagrams to send share the
transmit side, together they can ask for more than the line has.

40G at 156.25 MHz fails for a reason no block can fix: a 65 byte frame needs three 32 byte beats and its slot is 2.78
cycles. It needs a clock of 169 MHz or more, or beats that carry two packets, which this design leaves out.

These loads are cycle counts from simulation. Whether each clock closes is open, see below.

### Size and timing

Vivado estimates after synthesis for the prototype of three header blocks and one input buffer on the XC7A200T-2, no
placement. The stage 1 code has not been synthesized:

| Chain | LUTs | FFs | Longest register path |
| --- | --- | --- | --- |
| Transmit, n = 1 | 269 | 836 | 3.7 ns |
| Receive, n = 1 | 157 | 1148 | 3.8 ns |
| Transmit, n = 8 | 746 | 1488 | 4.1 ns |

- There are no checksums, checks or ARP in these, so they do not compare directly with the 1511 LUTs and 2358 FFs of
  the wrapped `udp_complete`. The size of the full native stack is not known yet.
- The first prototype, with a two entry FIFO on both sides of every connection, took 1497, 1727 and 2146 LUTs for the
  same chains. That is why rule 1 asks for one buffer per boundary. Metadata buffers have one entry below n = 16 and
  two from there on.
- Flip-flops are now the larger part, because each layer stores every header below it in full. Blocks should take a
  function that keeps only the fields a design uses.
- Receive at n = 8 and everything for the XCKU3P is not measured. The clocks for 25G and above are assumptions.

### Hardware

- **PA200T:** 1 Gb/s over RGMII only. The four GTP lanes are not connected on the schematic (sheet 8).
- **Alibaba AS02MC04:** planned for tests above 1 Gb/s. XCKU3P-FFVB676-2-E with two SFP cages on one GTY quad and a
  156.25 MHz reference, according to a [third party write-up](https://controlpaths.pages.dev/2026/01/18/as02mc04-kintex-ultrascale-plus)
  that sets the transceivers up for 10GBASE-R. It does not say whether the cages take 25G modules, check before
  planning for `n = 16`.
- **MAC for 10G:** the verilog-ethernet submodule already has `eth_mac_10g` and `eth_mac_phy_10g` with a 64 bit path,
  which fits `n = 8`. They would be wrapped like the 1G MAC.

## Compatibility

`mkUdpRgmii` keeps its interface and gets a native variant beside it, so `UdpRgmiiCsr`, PA200T and bluejpeg do not
change. The register map keeps its offsets. New bits are the UDP checksum error, dropped packets and echo replies.

| Today | Native |
| --- | --- |
| `UdpTxHeader`, `UdpRxHeader` | Filled from `UdpSend_t` and the received `Layer_t` stack |
| `UdpStatus` early termination and header bits | Events of the matching layer |
| `UdpStatus` busy bits | A packet is open in that layer |
| `ip_tx_error_arp_failed` | Resolver answered `Invalid` |
| `UdpParameters` | Mapped to `UdpStackCfg_t`, the ARP cache is a number of entries instead of an address width |
| Clear ARP cache | `clear_arp` |

Open for stage 4: `UdpTxHeader` carries TTL, DSCP, ECN and the source address with every datagram, the native layers have
them as settings. `UdpRgmiiCsr` fills them from registers, so settings do for it. Another user of
`mkUdpRgmii` that varies them per datagram would need fields in `NetSend_t`.

### Differences from the wrapped stack

The comparison test accepts these and nothing else:

| Case | Wrapped | Native |
| --- | --- | --- |
| Checksum of a sent datagram computes to zero | Sends zero, which means no checksum | Sends `ffff`, as RFC 768 asks |
| Application marks a datagram bad | Sends the frame with the error flag | Does not send it (`UDP_SUM_STORE`) |
| Frame for another MAC or IP address, multicast not enabled | Accepted | Dropped |
| Fragments | Each one accepted as a packet | Dropped |
| Wrong UDP checksum | Accepted | Marked bad |
| Length field smaller than its header | Accepted and marked bad | Dropped |
| Datagram without payload | Dropped, or its padding accepted and marked bad | Accepted, empty |
| Ping | Not answered | Answered |
| ARP request in a frame for another MAC address, from a group MAC address or from another device with this host's IP address | Answered | Dropped |
| Inverse ARP request | Answered | Dropped |

These follow from the code but the test does not compare them:

- **Multicast on transmit:** the native layer uses the MAC address of the group, the wrapped one sends to the gateway.
- **ARP between other hosts:** the wrapped stack remembers every sender, the native one updates only those it knows.
- **An address without an answer:** the wrapped stack asks again for the next packet, the native one drops packets to it
  for `hold` cycles.
- **ARP replies** go to the MAC address in the ARP packet, the wrapped stack takes the one in the Ethernet header.
- **No room for an ARP reply:** the native stack leaves it out, the wrapped one stops receiving.

## Verification

1. **Packet blocks (done):** the simulation plays packets from files and logs beats, a Python model that shares no code
   with the blocks judges them.
2. **Layers and endpoint (done):** the same method with valid, truncated, padded, fragmented and corrupted packets, random
   stalls and all widths. The endpoint is on a simulated network whose hosts answer ARP.
3. **Against the wrapped stack (done):** the same frames into both in Icarus Verilog, comparing accepted packets and sent
   bytes, ARP included, see [Differences](#differences-from-the-wrapped-stack).
4. **Board, 1 Gb/s:** `ping`, the existing `udp_bitrate.py` and the camera stream, before the native stack becomes the
   default.

Steps 1 and 2 run in Bluesim.

## Order of work

| Stage | Content | Done when |
| --- | --- | --- |
| 1, done | `PacketStream`, `NetHeaders`, `HeaderEngine`, `PacketRoute`, `PacketStore`, `PacketTrim`, `InetSum` | Tests pass at n = 1 to 64 |
| 2, done | `NetLayer`, `EthLayer`, `Ipv4Layer`, `UdpLayer`, static resolver | The streamer matches the wrapped stack byte for byte |
| 3, done | `ArpLayer`, `IcmpLayer`, `UdpStack` | A simulated host answers ARP and ping |
| 4 | Native variant of `mkUdpRgmii`, register map | PA200T builds with either stack |
| 5 | Board test at 1 Gb/s | Native becomes the default, the BVI stack stays as reference |
| Later | 10G on the AS02MC04, VLAN on hardware, native MAC, IPv6 | |

## Open decisions

1. **UDP checksum on transmit.** `UDP_SUM_STORE` is what the wrapped stack does today and is the default for now.
   `UDP_SUM_NONE` saves the packet of latency and a block RAM, which suits a camera stream on a direct cable.
2. **ARP cache size.** Proposed default 4 entries. The wrapped cache has 512.
3. **Packet drop on a full receive buffer.** Proposed as the default. The wrapped stack stalls instead, and the MAC FIFO
   then drops for all protocols.

## Evidence

### Stage 1

`make -C hdl test-stack-headers-<n>` and `test-stack-packets-<n>`, n = 1, 2, 4, 8, 16, 32 and 64, in Bluesim with bsc
2024.07. Each runs twice, with random packets under random stalls and with every length repeated back to back.

- **Lengths:** every payload length from 0 to max(40, 2n + 12) bytes, under stalls with `bad` on a quarter of the packets.
- **Headers:** wire bytes, metadata, payload, `bad` and the beat form of both header chains. Packets that end at any
  byte of the five headers leave nothing and are counted.
- **Trim and checksums:** packets shorter and longer than announced, right and wrong checksums, sums over 9000 bytes of
  `ff`.
- **Routes:** overlapping routes, packets without a route, both multiplexer policies with three sources.
- **Stores:** all three drop settings with packets of exactly, just over and three times the store size. When a store
  drops on overflow, the packets that pass are intact and in order and the events account for the others.
- **Faults:** 14 deliberate faults across the five packages with rules were each caught.
- **Builds:** the same results with and without `-aggressive-conditions` at every width, and from the generated Verilog
  in Icarus Verilog at n = 8.
- **Not covered:** synthesis, timing and size of this code, clock crossing, hardware.

### Stage 2

`make -C hdl test-stack-send-<n>` and `test-stack-receive-<n>` at the same widths and in the same two modes. The model
builds its frames from the field layouts in the RFCs, which also checks the structs in `NetHeaders`.

- **Send:** UDP with the checksum from the store, from the application behind a VLAN tag, and none. Destinations on the
  network, behind the gateway, broadcast, multicast and without a link address, and packets the store has to refuse.
- **Receive:** plain, tagged, and a host that echoes UDP and a second protocol. Frames cut at any byte, padded, with
  wrong addresses, tags, versions, lengths and checksums, and fragments. Every event of the receive layers occurs and is
  counted.
- **Faults:** 17 deliberate faults across the layers were each caught, one of them only after a frame with a provider
  tag was added to the test.
- **Builds:** the same results with and without `-aggressive-conditions` at every width, and from the generated Verilog
  at n = 8.
- **Not covered:** synthesis, timing and size, hardware.

### Stage 3

`make -C hdl test-stack-arp-<n>` and `test-stack-full-<n>` at the same widths and in the same two modes, and
`test-stack-wrapped`, which now has the whole endpoint beside the wrapped stack at n = 1 in Icarus Verilog.

- **ARP:** a script of lookups and frames against a model of the RFC 826 table. Lookups that are answered at once, after
  each of the requests and not at all, the hold time, `clear`, replaced entries, group addresses, and wrong, cut and
  damaged ARP frames. Requests on a VLAN faster than the replies can leave.
- **Endpoint:** pings, ARP, datagrams in both directions and absent hosts, all together under stalls and with an
  application that stops reading at times. What full stores drop is counted, the rest is intact and in order. The
  smallest configuration, without ARP, ping and receive store, runs beside it and talks to itself.
- **Wrapped stack, sent:** 626 frames are equal byte for byte, except that 81 of them have a computed checksum of zero
  and differ in that field. ARP requests are equal. The native stack does not send the 40 datagrams that the application
  marked bad.
- **Wrapped stack, received:** 752 datagrams are equal in header fields, payload and `bad`, and 43 ARP replies are equal.
  Both drop another 130 frames. 185 frames, 30 ARP requests, 4 empty datagrams and 31 pings fall under the
  [listed differences](#differences-from-the-wrapped-stack), each checked for the behaviour given there.
- **Faults:** 32 deliberate faults were tried and 31 caught. The other one cut the slack in `mkIpv4Tx` from 4 to 1, which
  at n = 64 raises the worst load from 87 % to 95 % and so stays within the limit. Without any slack the test fails.
- **Found on the way:** a multiplexer acted on metadata without bits when there was no packet, and one with a single
  source passed no data. Both are fixed and have a test. The checksum check and the multiplexer held up n = 64.
- **Builds:** as in stage 2.
- **Not covered:** synthesis, timing and size, hardware.

### Prototype

- The composition sketch (layers, resolver, protocol list, example stacks) compiles. Its echo host was simulated at
  n = 1, 8 and 16 with 600 frames of UDP, ICMP and an unknown protocol under random stalls. Every reply was correct and
  the unknown protocol was dropped. The ICMP handler is a stand-in that returns the packet unchanged, checksums are zero
  and the peer is static. Its code is not in the repository.
- The sizes under [Size and timing](#size-and-timing) come from this prototype.

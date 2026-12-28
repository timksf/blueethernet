package TestHeaders;

import Connectable :: *;

import HeaderEngine :: *;
import NetHeaders :: *;
import PacketStream :: *;
import PacketTb :: *;

interface TestHeaders_ifc#(numeric type n);
endinterface

//an odd length on top, so every alignment below it occurs
typedef struct {
    Bit#(24) value;
} OddTag_t deriving(Bits, Eq, FShow);

typedef Layer_t#(OddTag_t, UdpMeta_t#(Ipv4Meta_t#(Layer_t#(VlanTag_t, EthMeta_t)))) TestMeta_t;

/*
 * Header chains at width n, judged by stack_test.py:
 *   tx   metadata and payload -> five inserts -> frames
 *   rx   frames, some truncated -> five strips -> metadata and payload
 *   arp  ARP and Ethernet header inserted and, behind an input buffer, stripped again
 *   same the same header on every packet, it must wait for the packet
 */
module mkTestHeaders(TestHeaders_ifc#(n));
    TbClock_ifc                                    i_tb       <- mkTbClock;

    PacketGet_ifc#(n, TestMeta_t)                  i_tx       <- mkPlayer("tx", i_tb, 0);
    let                                            i_tx_tag   <- mkHeaderInsert(i_tx);
    let                                            i_tx_udp   <- mkHeaderInsert(i_tx_tag);
    let                                            i_tx_ip    <- mkHeaderInsert(i_tx_udp);
    let                                            i_tx_vlan  <- mkHeaderInsert(i_tx_ip);
    let                                            i_tx_eth   <- mkHeaderInsert(i_tx_vlan);
    mkSink("tx", i_tb, i_tb.go(2), i_tb.go(3), i_tx_eth);

    PacketGet_ifc#(n, NoMeta_t)                    i_rx       <- mkPlayer("rx", i_tb, 4);
    let                                            i_rx_eth   <- mkHeaderStripWith(tb_event("rx_short"), i_rx);
    let                                            i_rx_vlan  <- mkHeaderStripWith(tb_event("rx_short"), i_rx_eth);
    let                                            i_rx_ip    <- mkHeaderStripWith(tb_event("rx_short"), i_rx_vlan);
    let                                            i_rx_udp   <- mkHeaderStripWith(tb_event("rx_short"), i_rx_ip);
    PacketGet_ifc#(n, TestMeta_t)                  i_rx_tag   <- mkHeaderStripWith(tb_event("rx_short"), i_rx_udp);
    mkSink("rx", i_tb, i_tb.go(6), i_tb.go(7), i_rx_tag);

    PacketGet_ifc#(n, Layer_t#(ArpPacket_t, EthMeta_t)) i_arp      <- mkPlayer("arp", i_tb, 8);
    let                                                 i_arp_tx   <- mkHeaderInsert(i_arp);
    let                                                 i_arp_eth  <- mkHeaderInsert(i_arp_tx);
    PacketPipe_ifc#(n, NoMeta_t, NoMeta_t)              i_arp_fifo <- mkPacketFifo;
    let                                                 i_arp_link <- mkHeaderStrip(i_arp_fifo.out);
    PacketGet_ifc#(n, Layer_t#(ArpPacket_t, EthMeta_t)) i_arp_rx   <- mkHeaderStrip(i_arp_link);
    mkConnection(i_arp_eth, i_arp_fifo.in);
    mkSink("arp", i_tb, i_tb.go(10), i_tb.go(11), i_arp_rx);

    function Ipv4Meta_t#(NoMeta_t) fixed(NoMeta_t x) = Layer_t { hdr: unpack('h000102030405060708090a0b0c0d0e0f10111213), lower: 0 };

    PacketGet_ifc#(n, NoMeta_t)                    i_same     <- mkPlayer("same", i_tb, 12);
    let                                            i_same_tx  <- mkHeaderInsert(packet_map(fixed, i_same));
    mkSink("same", i_tb, i_tb.go(14), i_tb.go(15), i_same_tx);
endmodule

module mkTestHeaders1(Empty);
    TestHeaders_ifc#(1) i_test <- mkTestHeaders;
endmodule

module mkTestHeaders2(Empty);
    TestHeaders_ifc#(2) i_test <- mkTestHeaders;
endmodule

module mkTestHeaders4(Empty);
    TestHeaders_ifc#(4) i_test <- mkTestHeaders;
endmodule

module mkTestHeaders8(Empty);
    TestHeaders_ifc#(8) i_test <- mkTestHeaders;
endmodule

module mkTestHeaders16(Empty);
    TestHeaders_ifc#(16) i_test <- mkTestHeaders;
endmodule

module mkTestHeaders32(Empty);
    TestHeaders_ifc#(32) i_test <- mkTestHeaders;
endmodule

module mkTestHeaders64(Empty);
    TestHeaders_ifc#(64) i_test <- mkTestHeaders;
endmodule

endpackage

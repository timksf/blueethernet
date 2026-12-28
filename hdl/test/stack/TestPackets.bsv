package TestPackets;

import Vector :: *;

import InetSum :: *;
import PacketRoute :: *;
import PacketStore :: *;
import PacketStream :: *;
import PacketTb :: *;
import PacketTrim :: *;

interface TestPackets_ifc#(numeric type n);
endinterface

typedef struct {
    UInt#(16) length;
    Bit#(16)  id;
} TrimMeta_t deriving(Bits, Eq, FShow);

function PacketStoreEvents_t store_events(String name) = PacketStoreEvents_t { on_bad: tb_event(name + "_bad"), on_full: tb_event(name + "_full") };

function PacketGet_ifc#(n, m) as_get(PacketLate_ifc#(n, m) x);
    return interface PacketGet_ifc;
        interface meta = x.meta;
        interface data = x.data;
    endinterface;
endfunction

/*
 * The blocks between the layers at width n, each on its own, judged by stack_test.py. The stores differ in their
 * settings: keep holds back the input and passes bad packets, wait holds it back and drops them, drop never holds it
 * back and has a slow sink. late is a store behind mkInetSum.
 */
module mkTestPackets(TestPackets_ifc#(n)) provisos(Add#(TLog#(TAdd#(n, 1)), a__, 16));
    TbClock_ifc                             i_tb    <- mkTbClock;

    //trim
    PacketGet_ifc#(n, Bit#(32))             i_trim  <- mkPlayer("trim", i_tb, 0);
    function UInt#(16) trim_length(TrimMeta_t m) = m.length;
    let                                     i_cut   <- mkPacketTrimWith(tb_event("trim_short"), trim_length, packet_map(unpack, i_trim));
    mkSink("trim", i_tb, i_tb.go(2), i_tb.go(3), i_cut);

    //checksum
    PacketGet_ifc#(n, InetPart_t)           i_sum   <- mkPlayer("sum", i_tb, 1);
    let                                     i_summed <- mkInetSum(id, i_sum);
    mkSinkWith(True, "sum", i_tb, i_tb.go(3), i_tb.go(4), as_get(i_summed));

    PacketGet_ifc#(n, InetCheck_t)          i_check <- mkPlayer("check", i_tb, 2);
    let                                     i_checked <- mkInetCheckWith(tb_event("check_error"), id, i_check);
    mkSink("check", i_tb, i_tb.go(4), i_tb.go(5), i_checked);

    //routes, the first two overlap
    function Bool route_0(Bit#(8) m) = m[1:0] == 0;
    function Bool route_1(Bit#(8) m) = m[1:0] <= 1;
    function Bool route_2(Bit#(8) m) = m >= 128;
    Vector#(3, function Bool f(Bit#(8) m))  routes = cons(route_0, cons(route_1, cons(route_2, nil)));
    PacketGet_ifc#(n, Bit#(8))              i_demux <- mkPlayer("demux", i_tb, 3);
    Vector#(3, PacketGet_ifc#(n, Bit#(8)))  i_routed <- mkPacketDemuxWith(tb_event("demux_drop"), routes, i_demux);
    for(Integer i = 0; i < 3; i = i + 1) mkSink("demux" + integerToString(i), i_tb, i_tb.go(5 + i), i_tb.go(8 + i), i_routed[i]);

    Vector#(3, PacketGet_ifc#(n, Bit#(16))) i_fair  = newVector;
    Vector#(3, PacketGet_ifc#(n, Bit#(16))) i_order = newVector;
    for(Integer i = 0; i < 3; i = i + 1) begin
        i_fair[i]  <- mkPlayer("fair" + integerToString(i),  i_tb, 4 + 2 * i);
        i_order[i] <- mkPlayer("order" + integerToString(i), i_tb, 5 + 2 * i);
    end
    let                                     i_mux_fair  <- mkPacketMux(MUX_FAIR, i_fair);
    let                                     i_mux_order <- mkPacketMux(MUX_ORDERED, i_order);
    mkSink("fair",  i_tb, i_tb.go(12), i_tb.go(13), i_mux_fair);
    mkSink("order", i_tb, i_tb.go(13), i_tb.go(14), i_mux_order);

    //one source, and metadata without bits
    PacketGet_ifc#(n, NoMeta_t)             i_single     <- mkPlayer("single", i_tb, 10);
    let                                     i_mux_single <- mkPacketMux(MUX_FAIR, cons(i_single, nil));
    mkSink("single", i_tb, i_tb.go(14), i_tb.go(15), i_mux_single);

    //stores
    PacketGet_ifc#(n, Bit#(16))             i_keep  <- mkPlayer("keep", i_tb, 6);
    let                                     i_keep_out <- mkPacketStoreWith(store_events("keep"), PacketStoreCfg_t { bytes: 256, packets: 4, drop_bad: False, drop_full: False }, packet_late(i_keep));
    mkSink("keep", i_tb, i_tb.go(8), i_tb.go(9), i_keep_out);

    PacketGet_ifc#(n, Bit#(16))             i_wait  <- mkPlayer("wait", i_tb, 7);
    let                                     i_wait_out <- mkPacketStoreWith(store_events("wait"), PacketStoreCfg_t { bytes: 256, packets: 4, drop_bad: True, drop_full: False }, packet_late(i_wait));
    mkSink("wait", i_tb, i_tb.go(9), i_tb.go(10), i_wait_out);

    PacketGet_ifc#(n, Bit#(16))             i_drop  <- mkPlayer("drop", i_tb, 8);
    let                                     i_drop_out <- mkPacketStoreWith(store_events("drop"), PacketStoreCfg_t { bytes: 512, packets: 4, drop_bad: True, drop_full: True }, packet_late(i_drop));
    mkSink("drop", i_tb, i_tb.go_slow(10), i_tb.go_slow(11), i_drop_out);

    PacketGet_ifc#(n, Bit#(160))            i_late  <- mkPlayer("late", i_tb, 9);
    let                                     i_late_sum <- mkInetSum(inet_words, i_late);
    let                                     i_late_out <- mkPacketStoreWith(store_events("late"), PacketStoreCfg_t { bytes: 512, packets: 4, drop_bad: True, drop_full: False }, i_late_sum);
    mkSink("late", i_tb, i_tb.go(11), i_tb.go(12), i_late_out);
endmodule

module mkTestPackets1(Empty);
    TestPackets_ifc#(1) i_test <- mkTestPackets;
endmodule

module mkTestPackets2(Empty);
    TestPackets_ifc#(2) i_test <- mkTestPackets;
endmodule

module mkTestPackets4(Empty);
    TestPackets_ifc#(4) i_test <- mkTestPackets;
endmodule

module mkTestPackets8(Empty);
    TestPackets_ifc#(8) i_test <- mkTestPackets;
endmodule

module mkTestPackets16(Empty);
    TestPackets_ifc#(16) i_test <- mkTestPackets;
endmodule

module mkTestPackets32(Empty);
    TestPackets_ifc#(32) i_test <- mkTestPackets;
endmodule

module mkTestPackets64(Empty);
    TestPackets_ifc#(64) i_test <- mkTestPackets;
endmodule

endpackage

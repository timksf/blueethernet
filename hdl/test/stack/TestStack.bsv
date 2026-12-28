package TestStack;

import Connectable :: *;
import GetPut :: *;
import Vector :: *;

import ArpLayer :: *;
import LayerTb :: *;
import NetHeaders :: *;
import PacketRoute :: *;
import PacketStream :: *;
import PacketTb :: *;
import UdpLayer :: *;
import UdpStack :: *;

UdpStackCfg_t tb_stack = UdpStackCfg_t {
    arp:        ArpCfg_t { entries: 4, requests: 2, interval: 1500, hold: 6000 },
    icmp_bytes: 512,
    udp_tx:     UdpTxCfg_t { sum: UDP_SUM_STORE, bytes: 512, packets: 4 },
    rx_bytes:   512,
    rx_packets: 4
};

//the smallest endpoint: UDP to one peer
UdpStackCfg_t tb_plain = UdpStackCfg_t {
    arp:        ArpCfg_t { entries: 0, requests: 0, interval: 0, hold: 0 },
    icmp_bytes: 0,
    udp_tx:     UdpTxCfg_t { sum: UDP_SUM_STORE, bytes: 512, packets: 4 },
    rx_bytes:   0,
    rx_packets: 0
};

UdpStackSettings_t tb_settings = UdpStackSettings_t { eth: tb_eth(False, False), ipv4: tb_ipv4(False), peer: tb_mac };

function Action tb_stack_event(String name, StackEvent_t what);
    action
        case(what) matches
            tagged Eth .x:  tb_code(name + "_eth", x);
            tagged Arp .x:  tb_code(name + "_arp", x);
            tagged Ipv4 .x: tb_code(name + "_ipv4", x);
            tagged Icmp .x: tb_code(name + "_icmp", x);
            tagged Udp .x:  tb_code(name + "_udp", x);
            tagged RxBad:   tb_event(name + "_rx_bad");
            tagged RxFull:  tb_event(name + "_rx_full");
        endcase
    endaction
endfunction

module mkGate#(Bool open, PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, m)) provisos(Bits#(m, m_w));
    PacketPipe_ifc#(n, m, m) i_buffer <- mkPacketFifo;

    rule r_meta (open);
        in.meta.deq;
        i_buffer.in.meta.put(in.meta.first);
    endrule

    rule r_data (open);
        in.data.deq;
        i_buffer.in.data.put(in.data.first);
    endrule

    return i_buffer.out;
endmodule

/*
 * The UDP endpoint on a network with other hosts, judged by layer_test.py:
 *   ping    frames for ARP and ICMP
 *   recv    frames for UDP; the datagrams that come out
 *   send    datagrams of the application
 *   wire    frames of the host
 *   plain   datagrams of the smallest endpoint, which talks to itself
 * Without stalls one runs after the other for the rate, else all together.
 */
module mkTestStack#(TbClock_ifc i_tb, UdpStack_ifc#(n, EthUdpMeta_t) i_stack)(Empty) provisos(Add#(a__, TLog#(TAdd#(n, 1)), 8), Add#(b__, TLog#(TAdd#(n, 1)), 16));
    //under stalls the input of wide paths comes slower, else it only sees full stores, and the application naps now and then
    Bit#(32)                      cycle        = pack(i_tb.cycle);
    Bool                          calm         = cycle % fromInteger(max(1, valueOf(n) / 8)) == 0;
    Bool                          awake        = valueOf(n) < 4 ? cycle[11:0] > 1800 : cycle[10:0] > 900;

    Reg#(UInt#(2))                rg_phase    <- mkReg(0);
    PacketGet_ifc#(n, NoMeta_t)   i_ping      <- mkPlayer("ping", i_tb, 0);
    PacketGet_ifc#(n, NoMeta_t)   i_recv      <- mkPlayer("recv", i_tb, 2);
    PacketGet_ifc#(n, TestSend_t) i_send      <- mkPlayer("send", i_tb, 4);
    PacketGet_ifc#(n, NoMeta_t)   i_ping_gate <- mkGate(i_tb.free || calm, i_ping);
    PacketGet_ifc#(n, NoMeta_t)   i_recv_gate <- mkGate(i_tb.free ? rg_phase >= 1 : calm, i_recv);
    PacketGet_ifc#(n, TestSend_t) i_send_gate <- mkGate(!i_tb.free || rg_phase >= 2, i_send);
    Peers_ifc#(n)                 i_peers     <- mkPeers(i_stack.mac_tx);
    PacketGet_ifc#(n, NoMeta_t)   i_wire      <- mkPacketMux(MUX_FAIR, cons(i_ping_gate, cons(i_recv_gate, cons(i_peers.answers, nil))));

    rule r_phase (i_tb.idle == 400 && rg_phase != 2);
        rg_phase <= rg_phase + 1;
        i_tb.busy;
    endrule

    mkConnection(i_wire, i_stack.mac_rx);
    mkConnection(packet_map(tb_send, i_send_gate), i_stack.tx);
    mkSink("wire", i_tb, i_tb.go(6), i_tb.go(7), i_peers.seen);
    mkSink("recv", i_tb, (i_tb.free || awake) && i_tb.go(8), (i_tb.free || awake) && i_tb.go(9), i_stack.rx);

    PacketGet_ifc#(n, TestSend_t)  i_plain       <- mkPlayer("plain", i_tb, 10);
    UdpStack_ifc#(n, EthUdpMeta_t) i_plain_stack <- mkUdpStackWith(tb_stack_event("plain"), id, tb_plain, tb_settings);
    mkConnection(packet_map(tb_send, i_plain), i_plain_stack.tx);
    mkConnection(i_plain_stack.mac_tx,         i_plain_stack.mac_rx);
    mkSink("plain", i_tb, i_tb.go(12), i_tb.go(13), i_plain_stack.rx);
endmodule

module mkStackDut(UdpStack_ifc#(n, EthUdpMeta_t)) provisos(Add#(TLog#(TAdd#(n, 1)), a__, 16));
    let i_stack <- mkUdpStackWith(tb_stack_event("stack"), id, tb_stack, tb_settings);
    return i_stack;
endmodule

//the stack has its own synthesis boundary, as in a design
module mkStackDut1(UdpStack_ifc#(1, EthUdpMeta_t));
    let i_stack <- mkStackDut;
    return i_stack;
endmodule

module mkTestStack1(Empty);
    let i_tb    <- mkTbClock;
    let i_stack <- mkStackDut1;
    mkTestStack(i_tb, i_stack);
endmodule

module mkStackDut2(UdpStack_ifc#(2, EthUdpMeta_t));
    let i_stack <- mkStackDut;
    return i_stack;
endmodule

module mkTestStack2(Empty);
    let i_tb    <- mkTbClock;
    let i_stack <- mkStackDut2;
    mkTestStack(i_tb, i_stack);
endmodule

module mkStackDut4(UdpStack_ifc#(4, EthUdpMeta_t));
    let i_stack <- mkStackDut;
    return i_stack;
endmodule

module mkTestStack4(Empty);
    let i_tb    <- mkTbClock;
    let i_stack <- mkStackDut4;
    mkTestStack(i_tb, i_stack);
endmodule

module mkStackDut8(UdpStack_ifc#(8, EthUdpMeta_t));
    let i_stack <- mkStackDut;
    return i_stack;
endmodule

module mkTestStack8(Empty);
    let i_tb    <- mkTbClock;
    let i_stack <- mkStackDut8;
    mkTestStack(i_tb, i_stack);
endmodule

module mkStackDut16(UdpStack_ifc#(16, EthUdpMeta_t));
    let i_stack <- mkStackDut;
    return i_stack;
endmodule

module mkTestStack16(Empty);
    let i_tb    <- mkTbClock;
    let i_stack <- mkStackDut16;
    mkTestStack(i_tb, i_stack);
endmodule

module mkStackDut32(UdpStack_ifc#(32, EthUdpMeta_t));
    let i_stack <- mkStackDut;
    return i_stack;
endmodule

module mkTestStack32(Empty);
    let i_tb    <- mkTbClock;
    let i_stack <- mkStackDut32;
    mkTestStack(i_tb, i_stack);
endmodule

module mkStackDut64(UdpStack_ifc#(64, EthUdpMeta_t));
    let i_stack <- mkStackDut;
    return i_stack;
endmodule

module mkTestStack64(Empty);
    let i_tb    <- mkTbClock;
    let i_stack <- mkStackDut64;
    mkTestStack(i_tb, i_stack);
endmodule

endpackage

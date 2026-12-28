package TestArp;

import FIFOF :: *;
import GetPut :: *;
import Vector :: *;

import ArpLayer :: *;
import EthLayer :: *;
import Ipv4Layer :: *;
import LayerTb :: *;
import NetHeaders :: *;
import NetLayer :: *;
import PacketStream :: *;
import PacketTb :: *;

interface TestArp_ifc#(numeric type n);
endinterface

//a step of the script, the packet beside it is a frame for the host
typedef struct {
    Bit#(8)   kind;      //0 receive the frame, 1 resolve value, 2 clear, 3 wait value cycles
    UInt#(8)  answer;    //resolve: the frame comes after this many requests, 0 never
    Bit#(32)  value;
} ArpStep_t deriving(Bits, Eq, FShow);

typedef struct {
    Bit#(8)   found;
    MacAddr_t mac;
    UInt#(8)  requests;    //frames sent until the answer
} ArpResult_t deriving(Bits, Eq, FShow);

typedef enum {
    STEP_START,
    STEP_RESOLVE,
    STEP_FRAME,
    STEP_WAIT,
    STEP_SETTLE
} StepState_t deriving(Bits, Eq, FShow);

/*
 * The ARP layer at width n, judged by layer_test.py:
 *   script   one step after the other, frames in, frames out, lookups
 *   links    results of the lookups
 *   burst    frames on a VLAN back to back, the replies leave slowly under stalls
 */
module mkTestArp(TestArp_ifc#(n));
    TbClock_ifc                            i_tb        <- mkTbClock;
    PacketGet_ifc#(n, ArpStep_t)           i_script    <- mkPlayer("script", i_tb, 0);
    PacketPipe_ifc#(n, NoMeta_t, NoMeta_t) i_frames    <- mkPacketFifo;
    FIFOF#(ArpResult_t)                    f_result    <- mkFIFOF;
    FIFOF#(Beat_t#(n))                     f_empty     <- mkFIFOF;
    Reg#(StepState_t)                      rg_state    <- mkReg(STEP_START);
    Reg#(Bit#(32))                         rg_count    <- mkRegU;
    Reg#(Bool)                             rg_fed      <- mkRegU;         //the frame of this step is used up
    Reg#(Bool)                             rg_first    <- mkRegU;
    Reg#(Bool)                             rg_done     <- mkRegU;         //resolve: the answer has come
    Reg#(UInt#(8))                         rg_requests <- mkReg(0);
    PulseWire                              pw_sent     <- mkPulseWire;    //end of a frame from the host
    PulseWire                              pw_start    <- mkPulseWire;

    ArpCfg_t                               cfg          = ArpCfg_t { entries: 4, requests: 3, interval: 600, hold: 20000 };
    let                                    i_eth       <- mkEthRxWith(tb_code("script_eth"), tb_eth(False, False), i_frames.out);
    Arp_ifc#(n)                            i_arp       <- mkArpWith(tb_code("script_arp"), cfg, tb_mac, tb_ipv4(False).addr, i_eth);
    PacketGet_ifc#(n, NoMeta_t)            i_out       <- mkEthTx(tb_mac, i_arp.out);

    PacketGet_ifc#(n, NoMeta_t) watched = interface PacketGet_ifc;
        interface meta = i_out.meta;
        interface GetS data;
            method first = i_out.data.first;
            method Action deq;
                i_out.data.deq;
                if(i_out.data.first.last) pw_sent.send;
            endmethod
        endinterface
    endinterface;

    mkSink("script", i_tb, i_tb.go(2), i_tb.go(3), watched);
    mkSink("links",  i_tb, True,       True,       packet_get(f_result, f_empty));

    ArpStep_t step = i_script.meta.first;

    rule r_start (rg_state == STEP_START);
        pw_start.send;
        rg_fed   <= False;
        rg_first <= True;
        rg_done  <= False;
        rg_count <= step.kind == 3 ? step.value : 0;
        case(step.kind)
            0:       rg_state <= STEP_FRAME;
            1:       rg_state <= STEP_RESOLVE;
            default: rg_state <= STEP_WAIT;
        endcase
    endrule

    rule r_ask (rg_state == STEP_START && step.kind == 1);
        i_arp.resolver.request.put(step.value);
    endrule

    rule r_clear (rg_state == STEP_START && step.kind == 2);
        i_arp.clear;
    endrule

    rule r_requests;
        if(pw_start)     rg_requests <= 0;
        else if(pw_sent) rg_requests <= rg_requests + 1;
    endrule

    //resolve: the frame goes in when enough requests are out
    Bool feed = rg_state == STEP_FRAME || (rg_state == STEP_RESOLVE && !rg_done && step.answer != 0 && rg_requests >= step.answer);

    rule r_feed (feed && !rg_fed);
        i_script.data.deq;
        i_frames.in.data.put(i_script.data.first);
        i_tb.busy;
        rg_first <= False;
        rg_fed   <= i_script.data.first.last;
    endrule

    rule r_feed_meta (feed && !rg_fed && rg_first);
        i_frames.in.meta.put(0);
    endrule

    rule r_answer (rg_state == STEP_RESOLVE && !rg_done);
        let link <- i_arp.resolver.response.get;
        f_result.enq(ArpResult_t { found: isValid(link) ? 1 : 0, mac: fromMaybe(0, link), requests: rg_requests });
        f_empty.enq(empty_beat);
        rg_done <= True;
    endrule

    //frames that were not used are thrown away
    rule r_skip (!rg_fed && (rg_state == STEP_WAIT || (rg_state == STEP_RESOLVE && rg_done && rg_first)));
        i_script.data.deq;
        rg_fed <= i_script.data.first.last;
    endrule

    rule r_wait (rg_state == STEP_WAIT && rg_count != 0);
        i_tb.busy;
        rg_count <= rg_count - 1;
    endrule

    rule r_step_done (rg_fed && (rg_state == STEP_FRAME || (rg_state == STEP_WAIT && rg_count == 0) || (rg_state == STEP_RESOLVE && rg_done)));
        rg_state <= STEP_SETTLE;
    endrule

    //the next step starts when nothing has moved for a while
    rule r_settle (rg_state == STEP_SETTLE && i_tb.idle > 60);
        i_script.meta.deq;
        i_tb.busy;
        rg_state <= STEP_START;
    endrule

    PacketGet_ifc#(n, NoMeta_t)          i_burst     <- mkPlayer("burst", i_tb, 4);
    let                                  i_burst_eth <- mkEthRxWith(tb_code("burst_eth"), tb_eth(False, False), i_burst);
    let                                  i_burst_tag <- mkVlanRxWith(tb_code("burst_tag"), tb_vid, i_burst_eth);
    Arp_ifc#(n)                          i_burst_arp <- mkArpWith(tb_code("burst_arp"), cfg, tb_mac, tb_ipv4(False).addr, i_burst_tag);
    let                                  i_burst_vtx <- mkVlanTx(5, tb_vid, i_burst_arp.out);
    let                                  i_burst_tx  <- mkEthTx(tb_mac, i_burst_vtx);
    mkSink("burst", i_tb, i_tb.go_slow(6), i_tb.go_slow(7), i_burst_tx);
endmodule

module mkTestArp1(Empty);
    TestArp_ifc#(1) i_test <- mkTestArp;
endmodule

module mkTestArp2(Empty);
    TestArp_ifc#(2) i_test <- mkTestArp;
endmodule

module mkTestArp4(Empty);
    TestArp_ifc#(4) i_test <- mkTestArp;
endmodule

module mkTestArp8(Empty);
    TestArp_ifc#(8) i_test <- mkTestArp;
endmodule

module mkTestArp16(Empty);
    TestArp_ifc#(16) i_test <- mkTestArp;
endmodule

module mkTestArp32(Empty);
    TestArp_ifc#(32) i_test <- mkTestArp;
endmodule

module mkTestArp64(Empty);
    TestArp_ifc#(64) i_test <- mkTestArp;
endmodule

endpackage

package PacketTb;

import FIFOF :: *;
import GetPut :: *;
import LFSR :: *;
import RegFile :: *;

import PacketStream :: *;

typedef UInt#(17) TbIndex_t;

//what the players and sinks of a testbench share
interface TbClock_ifc;
    method UInt#(32) cycle;
    method Bool      go(Integer slot);         //random stalls, 3 of 4 cycles, slot 0 to 15; always with +free
    method Bool      go_slow(Integer slot);    //1 of 4 cycles
    method Bool      free;                     //no stalls
    method Action    busy;                     //something moved
    method UInt#(12) idle;                     //cycles since then
endinterface

//ends the simulation when nothing has moved for a while
module mkTbClock(TbClock_ifc);
    LFSR#(Bit#(32)) i_rand   <- mkLFSR_32;
    Reg#(UInt#(32)) rg_cycle <- mkReg(0);
    Reg#(UInt#(12)) rg_idle  <- mkReg(0);
    Reg#(Bool)      rg_free  <- mkReg(False);
    PulseWire       pw_busy  <- mkPulseWireOR;

    function Bit#(2) dice(Integer slot) = i_rand.value[2 * slot + 1:2 * slot];

    rule r_start (rg_cycle == 0);
        let free <- $test$plusargs("free");
        rg_free <= free;
        i_rand.seed('h1b2c3d4f);
    endrule

    rule r_random (rg_cycle != 0);
        i_rand.next;
    endrule

    rule r_cycle;
        rg_cycle <= rg_cycle + 1;
        rg_idle  <= pw_busy ? 0 : rg_idle + 1;
        if(rg_idle == 2000) begin
            $display("END %0d", rg_cycle);
            $finish(0);
        end
    endrule

    method cycle                      = rg_cycle;
    method Bool go(Integer slot)      = rg_cycle > 1 && (rg_free || dice(slot) != 0);
    method Bool go_slow(Integer slot) = rg_cycle > 1 && (rg_free || dice(slot) == 0);
    method free                       = rg_free;
    method idle                       = rg_idle;
    method Action busy;
        pw_busy.send;
    endmethod
endmodule

//plays the metadata of <name>_meta.hex and the beats of <name>_data.hex, the top bit of a word is set on valid ones
module mkPlayer#(String name, TbClock_ifc tb, Integer slot)(PacketGet_ifc#(n, m)) provisos(Bits#(m, m_w));
    Integer n_beats = max(4096, div(65536, valueOf(n)));    //file length, see packet_model.py

    RegFile#(TbIndex_t, Maybe#(m))          i_meta  <- mkRegFileLoad(name + "_meta.hex", 0, 1023);
    RegFile#(TbIndex_t, Maybe#(Beat_t#(n))) i_data  <- mkRegFileLoad(name + "_data.hex", 0, fromInteger(n_beats - 1));
    Reg#(TbIndex_t)                         rg_meta <- mkReg(0);
    Reg#(TbIndex_t)                         rg_data <- mkReg(0);
    FIFOF#(m)                               f_meta  <- mkFIFOF;
    FIFOF#(Beat_t#(n))                      f_data  <- mkFIFOF;

    //the registers are out of range before reset
    Maybe#(m)          next_meta = i_meta.sub(rg_meta < 1024 ? rg_meta : 1023);
    Maybe#(Beat_t#(n)) next_data = i_data.sub(rg_data < fromInteger(n_beats) ? rg_data : fromInteger(n_beats - 1));

    rule r_meta (rg_meta < 1024 &&& tb.go(slot) &&& next_meta matches tagged Valid .x);
        f_meta.enq(x);
        rg_meta <= rg_meta + 1;
    endrule

    rule r_data (rg_data < fromInteger(n_beats) &&& tb.go(slot + 1) &&& next_data matches tagged Valid .x);
        f_data.enq(x);
        tb.busy;
        rg_data <= rg_data + 1;
    endrule

    return packet_get(f_meta, f_data);
endmodule

//logs what arrives, under stalls the data of every other packet waits until its metadata is taken
module mkSinkWith#(Bool late, String name, TbClock_ifc tb, Bool go_meta, Bool go_data, PacketGet_ifc#(n, m) in)(Empty) provisos(Bits#(m, m_w));
    Reg#(UInt#(16)) rg_metas   <- mkReg(0);
    Reg#(UInt#(16)) rg_packets <- mkReg(0);

    Bool meta_first = !late && !tb.free && lsb(rg_packets) == 1;

    rule r_meta (go_meta);
        in.meta.deq;
        tb.busy;
        $display("M %s %0d %h", name, tb.cycle, pack(in.meta.first));
        rg_metas <= rg_metas + 1;
    endrule

    rule r_data (go_data && (!meta_first || rg_metas > rg_packets));
        let x = in.data.first;
        in.data.deq;
        tb.busy;
        $display("D %s %0d %0d %0d %0d %h", name, tb.cycle, x.count, x.last, x.bad, pack(x.bytes));
        if(x.last) rg_packets <= rg_packets + 1;
    endrule
endmodule

module mkSink#(String name, TbClock_ifc tb, Bool go_meta, Bool go_data, PacketGet_ifc#(n, m) in)(Empty) provisos(Bits#(m, m_w));
    mkSinkWith(False, name, tb, go_meta, go_data, in);
endmodule

function Action tb_event(String name) = $display("E %s", name);

//for the on_event argument of a layer, logs the number of the event
function Action tb_code(String name, e what) provisos(Bits#(e, e_w)) = $display("E %s_%0d", name, pack(what));

endpackage

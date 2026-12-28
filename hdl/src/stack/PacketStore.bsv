package PacketStore;

import BRAMCore :: *;
import ConfigReg :: *;
import DefaultValue :: *;
import FIFOF :: *;
import GetPut :: *;

import PacketStream :: *;

typedef struct {
    Integer bytes;        //room for data, rounded up to a power of two of beats
    Integer packets;      //room for metadata
    Bool    drop_bad;     //bad packets are dropped, else they keep the mark
    Bool    drop_full;    //packets that do not fit are dropped, else the input waits
} PacketStoreCfg_t;

instance DefaultValue#(PacketStoreCfg_t);
    defaultValue = PacketStoreCfg_t {
        bytes:     4096,
        packets:   8,
        drop_bad:  True,
        drop_full: True
    };
endinstance

//called once per dropped packet
typedef struct {
    Action on_bad;
    Action on_full;
} PacketStoreEvents_t;

PacketStoreEvents_t no_store_events = PacketStoreEvents_t { on_bad: noAction, on_full: noAction };

typedef UInt#(20) StorePtr_t;

/*
 * Holds packets in block RAM and offers a packet only when all of it has arrived. A packet larger than the store is
 * dropped with either setting of drop_full. One beat per cycle in and out.
 */
module mkPacketStoreWith#(PacketStoreEvents_t events, PacketStoreCfg_t cfg, PacketLate_ifc#(n, m) in)(PacketGet_ifc#(n, m)) provisos(Bits#(m, m_w));
    Integer    n_beats = 2 ** max(1, log2(div(cfg.bytes + valueOf(n) - 1, valueOf(n))));
    StorePtr_t mask    = fromInteger(2 * n_beats - 1);    //pointers count to twice the size, so full and empty differ
    if(cfg.bytes < 1 || cfg.packets < 2) error("mkPacketStore: needs room for data and for the metadata of two packets");
    if(n_beats > 2 ** 19)                error("mkPacketStore: at most 2^19 beats");

    BRAM_DUAL_PORT#(StorePtr_t, Beat_t#(n)) i_mem       <- mkBRAMCore2(n_beats, False);
    FIFOF#(m)                               f_meta      <- mkSizedFIFOF(cfg.packets);
    FIFOF#(Beat_t#(n))                      f_data      <- mkGSizedFIFOF(True, False, 3);    //enq unguarded: rg_credit counts the room

    //write side
    Reg#(StorePtr_t)                        rg_wr       <- mkReg(0);
    Reg#(StorePtr_t)                        rg_commit   <- mkConfigReg(0);    //end of the last whole packet, read late: it shows a cycle later
    Reg#(Bool)                              rg_drop     <- mkReg(False);      //the rest of this packet is dropped

    //read side
    Reg#(StorePtr_t)                        rg_rd       <- mkConfigReg(0);    //read late on the write side: room shows a cycle later
    Reg#(UInt#(2))                          rg_credit   <- mkReg(3);          //free places in f_data without the read under way
    Reg#(Bool)                              rg_reading  <- mkReg(False);
    PulseWire                               pw_read     <- mkPulseWire;
    PulseWire                               pw_taken    <- mkPulseWire;

    Beat_t#(n) x        = in.data.first;
    Bool       full     = ((rg_wr - rg_rd) & mask) == fromInteger(n_beats);
    Bool       only_one = rg_commit == rg_rd;                                 //nothing in the store but the packet arriving
    Bool       rejected = cfg.drop_bad && x.last && x.bad;
    Bool       give_up  = full ? cfg.drop_full || only_one : cfg.drop_full && x.last && !f_meta.notFull;

    function StorePtr_t next(StorePtr_t p)    = (p + 1) & mask;
    function StorePtr_t address(StorePtr_t p) = p & fromInteger(n_beats - 1);

    rule r_store (!rg_drop && !x.last && !full);
        in.data.deq;
        i_mem.a.put(True, address(rg_wr), x);
        rg_wr <= next(rg_wr);
    endrule

    rule r_commit (!rg_drop && x.last && !rejected && !full);
        in.data.deq;
        in.meta.deq;
        i_mem.a.put(True, address(rg_wr), x);
        f_meta.enq(in.meta.first);
        rg_wr     <= next(rg_wr);
        rg_commit <= next(rg_wr);
    endrule

    if(cfg.drop_bad) begin
        rule r_reject (!rg_drop && rejected);
            in.data.deq;
            in.meta.deq;
            events.on_bad;
            rg_wr <= rg_commit;
        endrule
    end

    rule r_give_up (!rg_drop && !rejected && give_up);
        rg_wr   <= rg_commit;
        rg_drop <= True;
    endrule

    rule r_drop (rg_drop && !x.last);
        in.data.deq;
    endrule

    rule r_drop_end (rg_drop && x.last);
        in.data.deq;
        in.meta.deq;
        events.on_full;
        rg_drop <= False;
    endrule

    rule r_read (rg_rd != rg_commit && rg_credit != 0);
        i_mem.b.put(False, address(rg_rd), ?);
        rg_rd <= next(rg_rd);
        pw_read.send;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_reading;
        rg_reading <= pw_read;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_credit;
        rg_credit <= rg_credit + (pw_taken ? 1 : 0) - (pw_read ? 1 : 0);
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_collect (rg_reading);
        f_data.enq(i_mem.b.read);
    endrule

    interface meta = fifof_meta(f_meta);
    interface GetS data;
        method first = f_data.first;
        method Action deq;
            f_data.deq;
            pw_taken.send;
        endmethod
    endinterface
endmodule

module mkPacketStore#(PacketStoreCfg_t cfg, PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, m)) provisos(Bits#(m, m_w));
    let i_store <- mkPacketStoreWith(no_store_events, cfg, packet_late(in));
    return i_store;
endmodule

endpackage

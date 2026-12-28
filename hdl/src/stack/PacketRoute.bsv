package PacketRoute;

import FIFOF :: *;
import GetPut :: *;
import Vector :: *;

import PacketStream :: *;

/*
 * Sends each packet to the first route whose function accepts its metadata, constFn(True) as the last route takes the
 * rest. A packet that no route accepts is dropped and calls on_drop. A packet waits for its own output only, but the
 * ones behind it wait with it, so an output that can block needs a store that drops (mkPacketStore).
 */
module mkPacketDemuxWith#(Action on_drop, Vector#(k, function Bool f(m meta)) routes, PacketGet_ifc#(n, m) in)(Vector#(k, PacketGet_ifc#(n, m))) provisos(Bits#(m, m_w));
    //enq unguarded: the rules check notFull of the selected output
    Vector#(k, FIFOF#(m))          f_meta <- replicateM(mkMetaFIFOF(valueOf(n), True));
    Vector#(k, FIFOF#(Beat_t#(n))) f_data <- replicateM(mkGFIFOF(True, False));
    FIFOF#(Vector#(k, Bool))       f_sel  <- mkFIFOF;    //one hot output of the packets whose data is due, none to drop

    function Bool accepts(function Bool f(m meta)) = f(in.meta.first);
    function Bool has_room(FIFOF#(t) f)            = f.notFull;
    function Bool stalls(Bool sel, Bool room)      = sel && !room;

    Vector#(k, Bool) hits     = map(accepts, routes);
    Vector#(k, Bool) sel_meta = newVector;
    for(Integer i = 0; i < valueOf(k); i = i + 1) begin
        Bool taken = False;
        for(Integer j = 0; j < i; j = j + 1) taken = taken || hits[j];
        sel_meta[i] = hits[i] && !taken;
    end

    //metadata stage: pick the output
    rule r_meta (!any(id, zipWith(stalls, sel_meta, map(has_room, f_meta))));
        in.meta.deq;
        f_sel.enq(sel_meta);
        for(Integer i = 0; i < valueOf(k); i = i + 1) if(sel_meta[i]) f_meta[i].enq(in.meta.first);
        if(!any(id, sel_meta)) on_drop;
    endrule

    rule r_data (!any(id, zipWith(stalls, f_sel.first, map(has_room, f_data))));
        in.data.deq;
        for(Integer i = 0; i < valueOf(k); i = i + 1) if(f_sel.first[i]) f_data[i].enq(in.data.first);
        if(in.data.first.last) f_sel.deq;
    endrule

    return zipWith(packet_get, f_meta, f_data);
endmodule

module mkPacketDemux#(Vector#(k, function Bool f(m meta)) routes, PacketGet_ifc#(n, m) in)(Vector#(k, PacketGet_ifc#(n, m))) provisos(Bits#(m, m_w));
    let i_demux <- mkPacketDemuxWith(noAction, routes, in);
    return i_demux;
endmodule

//passes the packets that keep accepts, the others are dropped and call on_drop
module mkPacketFilterWith#(Action on_drop, function Bool keep(m meta), PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, m)) provisos(Bits#(m, m_w));
    Vector#(1, function Bool f(m meta)) routes  = replicate(keep);
    Vector#(1, PacketGet_ifc#(n, m))    i_demux <- mkPacketDemuxWith(on_drop, routes, in);
    return i_demux[0];
endmodule

module mkPacketFilter#(function Bool keep(m meta), PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, m)) provisos(Bits#(m, m_w));
    let i_filter <- mkPacketFilterWith(noAction, keep, in);
    return i_filter;
endmodule

typedef enum {
    MUX_ORDERED,    //the lowest waiting input first
    MUX_FAIR        //round robin
} MuxPolicy_t deriving(Bits, Eq, FShow);

//index of one of k sources. One bit at least, bsc takes a comparison of values without bits that come from a FIFO as False
typedef UInt#(TMax#(1, TLog#(k))) MuxSource_t#(numeric type k);

/*
 * Merges packets from k sources, whole packets at a time. A source is taken when its metadata is there, so a source
 * that offers metadata long before the data blocks the others.
 */
module mkPacketMux#(MuxPolicy_t policy, Vector#(k, PacketGet_ifc#(n, m)) sources)(PacketGet_ifc#(n, m)) provisos(Bits#(m, m_w));
    Vector#(k, PacketGet_ifc#(n, m)) in <- mapM(mkPacketSlack(1), sources);    //a beat waits a cycle for the grant

    FIFOF#(m)                    f_meta  <- mkMetaFIFOF(valueOf(n), False);
    FIFOF#(Beat_t#(n))           f_data  <- mkFIFOF;
    FIFOF#(MuxSource_t#(k))      f_owner <- mkFIFOF;               //sources of the packets whose data is due

    Vector#(k, RWire#(m))        w_offer <- replicateM(mkRWire);
    Vector#(k, PulseWire)        pw_take <- replicateM(mkPulseWire);
    Reg#(MuxSource_t#(k))        rg_last <- mkReg(0);              //the source taken last

    function Bool waits(RWire#(m) w)          = isValid(w.wget);
    function Bool is_later(MuxSource_t#(k) i) = i > rg_last;
    function Bool both(Bool a, Bool b)        = a && b;

    function MuxSource_t#(k) lowest(Vector#(k, Bool) v);
        MuxSource_t#(k) found = 0;
        for(Integer i = valueOf(k) - 1; i >= 0; i = i - 1) if(v[i]) found = fromInteger(i);
        return found;
    endfunction

    Vector#(k, Bool) waiting = map(waits, w_offer);
    Vector#(k, Bool) later   = zipWith(both, waiting, map(is_later, genWith(fromInteger)));
    MuxSource_t#(k)  winner  = policy == MUX_FAIR && any(id, later) ? lowest(later) : lowest(waiting);

    rule r_grant (any(id, waiting));
        f_meta.enq(fromMaybe(?, w_offer[winner].wget));
        f_owner.enq(winner);
        rg_last <= winner;
        pw_take[winner].send;
    endrule

    for(Integer i = 0; i < valueOf(k); i = i + 1) begin
        rule r_offer (in[i].meta.notEmpty);
            w_offer[i].wset(in[i].meta.first);
        endrule

        //first and deq of a source are ready together, the grant saw first
        (* fire_when_enabled *)
        rule r_take (pw_take[i]);
            in[i].meta.deq;
        endrule

        rule r_data (f_owner.first == fromInteger(i));
            in[i].data.deq;
            f_data.enq(in[i].data.first);
            if(in[i].data.first.last) f_owner.deq;
        endrule
    end

    return packet_get(f_meta, f_data);
endmodule

endpackage

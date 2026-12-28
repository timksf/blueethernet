package PacketTrim;

import FIFOF :: *;
import GetPut :: *;

import PacketStream :: *;

/*
 * Cuts each packet to the length its metadata gives, which removes Ethernet padding. The last beat waits for the end
 * of the packet, because only that carries bad. A packet with fewer bytes passes as it is with bad set and calls
 * on_short. One beat per cycle.
 */
module mkPacketTrimWith#(Action on_short, function UInt#(16) length(m meta), PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, m)) provisos(
    Bits#(m, m_w),
    Add#(TLog#(TAdd#(n, 1)), a__, 16)
);
    FIFOF#(m)                f_meta   <- mkMetaFIFOF(valueOf(n), False);
    FIFOF#(Beat_t#(n))       f_data   <- mkFIFOF;
    FIFOF#(UInt#(16))        f_length <- mkFIFOF;

    Reg#(Bool)               rg_open  <- mkReg(False);             //past the first beat
    Reg#(UInt#(16))          rg_left  <- mkRegU;
    Reg#(Maybe#(Beat_t#(n))) rg_final <- mkReg(tagged Invalid);    //the last beat, the padding behind it is not over

    Beat_t#(n) x    = in.data.first;
    UInt#(16)  left = rg_open ? rg_left : f_length.first;
    Bool       cut  = zeroExtend(x.count) >= left;

    rule r_meta;
        in.meta.deq;
        f_meta.enq(in.meta.first);
        f_length.enq(length(in.meta.first));
    endrule

    rule r_pass (!isValid(rg_final) && !x.last && !cut);
        in.data.deq;
        f_data.enq(x);
        rg_left <= left - zeroExtend(x.count);
        rg_open <= True;
    endrule

    rule r_cut (!isValid(rg_final) && !x.last && cut);
        in.data.deq;
        rg_final <= tagged Valid Beat_t { bytes: x.bytes, count: truncate(left), last: True, bad: False };
    endrule

    rule r_end (!isValid(rg_final) && x.last);
        in.data.deq;
        f_length.deq;
        f_data.enq(Beat_t { bytes: x.bytes, count: cut ? truncate(left) : x.count, last: True, bad: x.bad || !cut });
        rg_open <= False;
        if(!cut) on_short;
    endrule

    rule r_padding (isValid(rg_final) && !x.last);
        in.data.deq;
    endrule

    rule r_padding_end (rg_final matches tagged Valid .f &&& x.last);
        in.data.deq;
        f_length.deq;
        f_data.enq(Beat_t { bytes: f.bytes, count: f.count, last: True, bad: x.bad });
        rg_final <= tagged Invalid;
        rg_open  <= False;
    endrule

    return packet_get(f_meta, f_data);
endmodule

module mkPacketTrim#(function UInt#(16) length(m meta), PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, m)) provisos(Bits#(m, m_w), Add#(TLog#(TAdd#(n, 1)), a__, 16));
    let i_trim <- mkPacketTrimWith(noAction, length, in);
    return i_trim;
endmodule

endpackage

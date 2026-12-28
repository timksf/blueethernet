package HeaderEngine;

import ConfigReg :: *;
import FIFOF :: *;
import GetPut :: *;
import Vector :: *;

import PacketStream :: *;

//what is left of a packet when its end does not fit into the output beat, the bytes stay in the carry register
typedef struct {
    ByteCount_t#(n) count;
    Bool            bad;
} Spill_t#(numeric type n) deriving(Bits, Eq, FShow);

/*
 * Moves the first bytes of each packet into its metadata, on top of what is there. The type of the header sets how
 * many. One beat per cycle, header beats overlap the end of the packet ahead. A packet shorter than its header leaves
 * nothing and calls on_short.
 */
module mkHeaderStripWith#(Action on_short, PacketGet_ifc#(n, l) in)(PacketGet_ifc#(n, Layer_t#(h, l))) provisos(
    Bits#(l, l_w),
    Bits#(h, h_w),
    Mul#(hb, 8, h_w)
);
    Integer n_n    = valueOf(n);
    Integer n_hb   = valueOf(hb);
    Integer n_end  = div(n_hb + n_n - 1, n_n) - 1;    //index of the beat that completes the header
    Integer n_used = n_hb - n_end * n_n;              //header bytes in that beat, 1 to n
    Integer n_k    = n_n - n_used;                    //payload bytes in that beat, every later beat is shifted by them
    if(n_hb == 0) error("mkHeaderStrip: the header has no bytes");

    FIFOF#(Layer_t#(h, l))           f_meta     <- mkMetaFIFOF(n_n, False);
    FIFOF#(Beat_t#(n))               f_data     <- mkFIFOF;

    Reg#(Vector#(hb, Bit#(8)))       rg_hdr     <- mkRegU;
    Reg#(UInt#(TLog#(TAdd#(hb, 1)))) rg_idx     <- mkReg(0);        //header beats taken
    Reg#(Bool)                       rg_body    <- mkReg(False);    //the header is complete
    Reg#(Vector#(n, Bit#(8)))        rg_carry   <- mkRegU;
    Reg#(Maybe#(Spill_t#(n)))        rg_spill   <- mkConfigReg(tagged Invalid);    //r_head_end needs the old value, pw_spilled is the news
    PulseWire                        pw_spilled <- mkPulseWire;

    Beat_t#(n) x        = in.data.first;
    Bool       head_end = rg_idx == fromInteger(n_end);
    Bool       is_short = x.last && (!head_end || x.count < fromInteger(n_used));

    //the header with k more bytes shifted in
    function Vector#(hb, Bit#(8)) collect(Integer k);
        Vector#(hb, Bit#(8)) hdr = rg_hdr;
        for(Integer i = 0; i < n_hb; i = i + 1) hdr[i] = i + k < n_hb ? rg_hdr[i + k] : x.bytes[i + k - n_hb];
        return hdr;
    endfunction

    //the payload bytes of the beat that completes the header
    function Vector#(n, Bit#(8)) after_header;
        Vector#(n, Bit#(8)) bytes = replicate(0);
        for(Integer i = 0; i < n_k; i = i + 1) bytes[i] = x.bytes[n_used + i];
        return bytes;
    endfunction

    if(n_end > 0) begin
        rule r_head (!rg_body && !head_end && !x.last);
            in.data.deq;
            rg_hdr <= collect(n_n);
            rg_idx <= rg_idx + 1;
        endrule
    end

    rule r_head_end (!rg_body && head_end && !x.last && (!isValid(rg_spill) || pw_spilled));
        in.data.deq;
        in.meta.deq;
        f_meta.enq(Layer_t { hdr: bytes_header(collect(n_used)), lower: in.meta.first });
        rg_carry <= after_header;
        rg_body  <= True;
        rg_idx   <= 0;
    endrule

    //the packet ends with the beat that completes its header
    rule r_head_last (!rg_body && head_end && x.last && !is_short && !isValid(rg_spill));
        in.data.deq;
        in.meta.deq;
        f_meta.enq(Layer_t { hdr: bytes_header(collect(n_used)), lower: in.meta.first });
        f_data.enq(Beat_t { bytes: after_header, count: x.count - fromInteger(n_used), last: True, bad: x.bad });
        rg_idx <= 0;
    endrule

    rule r_short (!rg_body && is_short);
        in.data.deq;
        in.meta.deq;
        on_short;
        rg_idx <= 0;
    endrule

    rule r_body (rg_body && !isValid(rg_spill));
        match {.bytes, .rest} = join_bytes(n_k, rg_carry, x.bytes);
        Bool spills = x.last && x.count > fromInteger(n_n - n_k);
        in.data.deq;
        f_data.enq(Beat_t { bytes: bytes, count: x.last && !spills ? x.count + fromInteger(n_k) : fromInteger(n_n), last: x.last && !spills, bad: x.bad });
        rg_carry <= rest;
        rg_body  <= !x.last;
        if(spills) rg_spill <= tagged Valid Spill_t { count: x.count - fromInteger(n_n - n_k), bad: x.bad };
    endrule

    rule r_spill (rg_spill matches tagged Valid .s);
        f_data.enq(Beat_t { bytes: rg_carry, count: s.count, last: True, bad: s.bad });
        rg_spill <= tagged Invalid;
        pw_spilled.send;
    endrule

    return packet_get(f_meta, f_data);
endmodule

module mkHeaderStrip#(PacketGet_ifc#(n, l) in)(PacketGet_ifc#(n, Layer_t#(h, l))) provisos(Bits#(l, l_w), Bits#(h, h_w), Mul#(hb, 8, h_w));
    let i_strip <- mkHeaderStripWith(noAction, in);
    return i_strip;
endmodule

/*
 * Counterpart of mkHeaderStrip: sends the top header of the metadata ahead of the packet's bytes and passes the rest
 * of the metadata on. One beat per cycle.
 */
module mkHeaderInsert#(PacketGet_ifc#(n, Layer_t#(h, l)) in)(PacketGet_ifc#(n, l)) provisos(
    Bits#(l, l_w),
    Bits#(h, h_w),
    Mul#(hb, 8, h_w)
);
    Integer n_n    = valueOf(n);
    Integer n_hb   = valueOf(hb);
    Integer n_full = div(n_hb, n_n);    //beats of header bytes only
    Integer n_k    = mod(n_hb, n_n);    //header bytes ahead of the first payload byte in its beat
    if(n_hb == 0) error("mkHeaderInsert: the header has no bytes");

    FIFOF#(l)                        f_meta   <- mkMetaFIFOF(n_n, True);    //enq unguarded: go checks notFull
    FIFOF#(Beat_t#(n))               f_data   <- mkFIFOF;

    Reg#(UInt#(TLog#(TAdd#(hb, 1)))) rg_idx   <- mkReg(0);        //header beats sent
    Reg#(Bool)                       rg_body  <- mkReg(False);    //the first payload beat has passed
    Reg#(Vector#(n, Bit#(8)))        rg_carry <- mkRegU;
    Reg#(Maybe#(Spill_t#(n)))        rg_spill <- mkReg(tagged Invalid);

    Vector#(hb, Bit#(8)) hdr      = header_bytes(in.meta.first.hdr);
    Bool                 start    = rg_idx == 0 && !rg_body;
    Bool                 in_head  = rg_idx != fromInteger(n_full);
    Bool                 head_end = rg_idx == fromInteger(n_full - 1);
    Bool                 go       = in.meta.notEmpty && !isValid(rg_spill) && (!start || f_meta.notFull);

    function Vector#(n, Bit#(8)) head_beat;
        Vector#(n, Bit#(8)) bytes = replicate(0);
        for(Integer i = 0; i < n_full * n_n; i = i + 1)
            if(rg_idx == fromInteger(div(i, n_n))) bytes[mod(i, n_n)] = hdr[i];
        return bytes;
    endfunction

    function Vector#(n, Bit#(8)) head_tail;
        Vector#(n, Bit#(8)) bytes = replicate(0);
        for(Integer i = 0; i < n_k; i = i + 1) bytes[i] = hdr[n_full * n_n + i];
        return bytes;
    endfunction

    if(n_full > 1 || (n_full == 1 && n_k != 0)) begin
        rule r_head (go && in_head && (n_k != 0 || !head_end));
            f_data.enq(Beat_t { bytes: head_beat, count: fromInteger(n_n), last: False, bad: False });
            rg_idx <= rg_idx + 1;
            if(start) f_meta.enq(in.meta.first.lower);
        endrule
    end

    //the last beat of an aligned header ends the packet when there is no payload
    if(n_k == 0) begin
        rule r_head_aligned (go && in_head && head_end);
            Bool empty = in.data.first.last && in.data.first.count == 0;
            f_data.enq(Beat_t { bytes: head_beat, count: fromInteger(n_n), last: empty, bad: in.data.first.bad });
            rg_idx <= empty ? 0 : rg_idx + 1;
            if(start) f_meta.enq(in.meta.first.lower);
            if(empty) in.data.deq;
            if(empty) in.meta.deq;
        endrule
    end

    rule r_body (go && !in_head);
        let x = in.data.first;
        match {.bytes, .rest} = join_bytes(n_k, rg_body ? rg_carry : head_tail, x.bytes);
        Bool spills = x.last && x.count > fromInteger(n_n - n_k);
        in.data.deq;
        f_data.enq(Beat_t { bytes: bytes, count: x.last && !spills ? x.count + fromInteger(n_k) : fromInteger(n_n), last: x.last && !spills, bad: x.bad });
        rg_carry <= rest;
        rg_body  <= !x.last;
        if(start)  f_meta.enq(in.meta.first.lower);
        if(x.last) in.meta.deq;
        if(x.last) rg_idx   <= 0;
        if(spills) rg_spill <= tagged Valid Spill_t { count: x.count - fromInteger(n_n - n_k), bad: x.bad };
    endrule

    rule r_spill (rg_spill matches tagged Valid .s);
        f_data.enq(Beat_t { bytes: rg_carry, count: s.count, last: True, bad: s.bad });
        rg_spill <= tagged Invalid;
    endrule

    return packet_get(f_meta, f_data);
endmodule

endpackage

package InetSum;

import FIFOF :: *;
import GetPut :: *;
import Vector :: *;

import PacketStream :: *;

//one's complement sums (RFC 1071): plain sums of 16 bit words in network order, folded at the end

typedef Bit#(24) InetPart_t;    //sum of at most 256 words, e.g. of a pseudo header

function Bit#(16) inet_fold(Bit#(32) sum);
    Bit#(17) a = zeroExtend(sum[31:16]) + zeroExtend(sum[15:0]);
    return a[15:0] + zeroExtend(a[16]);
endfunction

//sum of the words of a header or an address
function InetPart_t inet_words(t x) provisos(Bits#(t, t_w), Mul#(words, 16, t_w), Add#(1, a__, words));
    Vector#(words, Bit#(16)) v = unpack(pack(x));
    return valueOf(words) > 256 ? error("inet_words: more than 256 words") : fold(\+ , map(zeroExtend, v));
endfunction

typedef struct {
    Vector#(w, InetPart_t) parts;
    Bool                   last;
} InetTerms_t#(numeric type w) deriving(Bits, Eq, FShow);

interface InetAdder_ifc#(numeric type n);
    interface Put#(Beat_t#(n))  beat;
    interface GetS#(Bit#(17))   sum;        //one per packet, folded once
    method    Integer           latency;    //cycles from the last beat to the sum
endinterface

/*
 * Adds the bytes of each packet, one beat per cycle. The words of a beat go through a tree with a register every two
 * adders, a second stage accumulates over the beats.
 */
module mkInetAdder(InetAdder_ifc#(n)) provisos(Max#(1, TDiv#(n, 2), w));
    Integer n_n = valueOf(n);
    Integer n_w = valueOf(w);
    if(n_n > 1 && mod(n_n, 2) != 0) error("mkInetAdder: the width must be 1 or an even number of bytes");

    FIFOF#(InetTerms_t#(w)) f_words <- mkFIFOF;
    FIFOF#(Bit#(32))        f_total <- mkFIFOF;
    FIFOF#(Bit#(17))        f_sum   <- mkFIFOF;
    Reg#(Bool)              rg_odd  <- mkReg(False);    //n = 1: the next byte is the low half of a word
    Reg#(Bit#(32))          rg_acc  <- mkReg(0);

    FIFOF#(InetTerms_t#(w)) f_terms = f_words;
    Integer                 stages  = 0;
    for(Integer left = n_w; left > 1; left = div(left + 3, 4)) begin
        FIFOF#(InetTerms_t#(w)) f_from <- mkFIFOF;
        FIFOF#(InetTerms_t#(w)) f_src  = f_terms;

        rule r_reduce;
            Vector#(w, InetPart_t) parts = replicate(0);
            for(Integer i = 0; i < left; i = i + 1) parts[div(i, 4)] = parts[div(i, 4)] + f_src.first.parts[i];
            f_src.deq;
            f_from.enq(InetTerms_t { parts: parts, last: f_src.first.last });
        endrule

        f_terms = f_from;
        stages  = stages + 1;
    end

    Bit#(32) total = rg_acc + zeroExtend(f_terms.first.parts[0]);

    rule r_accumulate (!f_terms.first.last);
        f_terms.deq;
        rg_acc <= total;
    endrule

    rule r_total (f_terms.first.last);
        f_terms.deq;
        f_total.enq(total);
        rg_acc <= 0;
    endrule

    rule r_fold;
        f_total.deq;
        f_sum.enq(zeroExtend(f_total.first[31:16]) + zeroExtend(f_total.first[15:0]));
    endrule

    interface Put beat;
        method Action put(Beat_t#(n) x);
            Vector#(w, InetPart_t) parts = replicate(0);
            for(Integer i = 0; i < n_n; i = i + 1) begin
                Bool     low = n_n == 1 ? rg_odd : mod(i, 2) == 1;
                Bit#(8)  b   = fromInteger(i) < x.count ? x.bytes[i] : 0;
                parts[div(i, 2)] = parts[div(i, 2)] | (low ? zeroExtend(b) : zeroExtend({b, 8'h00}));
            end
            f_words.enq(InetTerms_t { parts: parts, last: x.last });
            rg_odd <= !x.last && !rg_odd;
        endmethod
    endinterface
    interface sum  = fifof_gets(f_sum);
    method latency = stages + 3;
endmodule

typedef struct {
    m         meta;
    Bit#(16)  sum;
    UInt#(16) length;    //bytes in the packet
} Summed_t#(type m) deriving(Bits, Eq, FShow);

/*
 * Adds the length of each packet and the sum of its bytes and init of its metadata to the metadata, the sum folded but
 * not inverted. Both exist only after the last beat, so the result goes to a store.
 */
module mkInetSum#(function InetPart_t init(m meta), PacketGet_ifc#(n, m) in)(PacketLate_ifc#(n, Summed_t#(m))) provisos(
    Bits#(m, m_w),
    Add#(TLog#(TAdd#(n, 1)), a__, 16)
);
    InetAdder_ifc#(n)    i_adder   <- mkInetAdder;
    Integer              n_pending  = valueOf(n) < 16 ? 2 : i_adder.latency + 1;
    FIFOF#(m)            f_wait    <- mkSizedFIFOF(n_pending);
    FIFOF#(UInt#(16))    f_length  <- mkSizedFIFOF(n_pending);
    FIFOF#(Summed_t#(m)) f_meta    <- mkFIFOF;
    FIFOF#(Beat_t#(n))   f_data    <- mkSizedFIFOF(i_adder.latency + 2);
    Reg#(UInt#(16))      rg_length <- mkReg(0);

    Beat_t#(n) x      = in.data.first;
    UInt#(16)  length = rg_length + zeroExtend(x.count);

    rule r_meta;
        in.meta.deq;
        f_wait.enq(in.meta.first);
    endrule

    rule r_data (!x.last);
        in.data.deq;
        f_data.enq(x);
        i_adder.beat.put(x);
        rg_length <= length;
    endrule

    rule r_last (x.last);
        in.data.deq;
        f_data.enq(x);
        i_adder.beat.put(x);
        f_length.enq(length);
        rg_length <= 0;
    endrule

    rule r_sum;
        i_adder.sum.deq;
        f_wait.deq;
        f_length.deq;
        f_meta.enq(Summed_t { meta: f_wait.first, sum: inet_fold(zeroExtend(i_adder.sum.first) + zeroExtend(init(f_wait.first))), length: f_length.first });
    endrule

    interface meta = fifof_meta(f_meta);
    interface data = fifof_gets(f_data);
endmodule

typedef struct {
    Bool       enable;    //False passes the packet unchecked
    InetPart_t init;      //what the checksum covers besides the packet's bytes, with the checksum itself
} InetCheck_t deriving(Bits, Eq, FShow);

/*
 * Checks the checksum of each packet and sets bad on its last beat when it does not match, which also calls on_error.
 * The last beat waits for the sum, the metadata does not. A store behind takes the metadata with the last beat, so on
 * wide paths there is room for that of all packets in the adder.
 */
module mkInetCheckWith#(Action on_error, function InetCheck_t check(m meta), PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, m)) provisos(Bits#(m, m_w));
    InetAdder_ifc#(n)    i_adder <- mkInetAdder;
    FIFOF#(m)            f_meta  <- mkSizedFIFOF(valueOf(n) < 16 ? 2 : i_adder.latency + 3);
    FIFOF#(InetCheck_t)  f_check <- mkSizedFIFOF(valueOf(n) < 16 ? 2 : i_adder.latency + 1);
    FIFOF#(Beat_t#(n))   f_wait  <- mkSizedFIFOF(i_adder.latency + 2);
    FIFOF#(Beat_t#(n))   f_data  <- mkFIFOF;
    FIFOF#(Bool)         f_wrong <- mkFIFOF;

    rule r_meta;
        in.meta.deq;
        f_meta.enq(in.meta.first);
        f_check.enq(check(in.meta.first));
    endrule

    rule r_data;
        in.data.deq;
        f_wait.enq(in.data.first);
        i_adder.beat.put(in.data.first);
    endrule

    rule r_sum;
        i_adder.sum.deq;
        f_check.deq;
        f_wrong.enq(f_check.first.enable && inet_fold(zeroExtend(i_adder.sum.first) + zeroExtend(f_check.first.init)) != 'hffff);
    endrule

    rule r_pass (!f_wait.first.last);
        f_wait.deq;
        f_data.enq(f_wait.first);
    endrule

    rule r_last (f_wait.first.last);
        let x = f_wait.first;
        x.bad = x.bad || f_wrong.first;
        f_wait.deq;
        f_wrong.deq;
        f_data.enq(x);
        if(f_wrong.first) on_error;
    endrule

    return packet_get(f_meta, f_data);
endmodule

module mkInetCheck#(function InetCheck_t check(m meta), PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, m)) provisos(Bits#(m, m_w));
    let i_check <- mkInetCheckWith(noAction, check, in);
    return i_check;
endmodule

endpackage

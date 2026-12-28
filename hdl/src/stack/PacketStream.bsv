package PacketStream;

import Connectable :: *;
import FIFOF :: *;
import GetPut :: *;
import Vector :: *;

typedef UInt#(TLog#(TAdd#(n, 1))) ByteCount_t#(numeric type n);

//n bytes of a packet, count is n on every beat but the last and 0 only on the single beat of an empty packet
typedef struct {
    Vector#(n, Bit#(8)) bytes;    //byte 0 is first on the wire
    ByteCount_t#(n)     count;
    Bool                last;
    Bool                bad;      //the packet is damaged, meaningful on the last beat only
} Beat_t#(numeric type n) deriving(Bits, Eq, FShow);

//a header on top of the metadata of the layers below it
typedef struct {
    h hdr;
    l lower;
} Layer_t#(type h, type l) deriving(Bits, Eq, FShow);

typedef Bit#(0) NoMeta_t;

/*
 * Metadata of the next packet. A block that looks at it without taking it asks notEmpty: bsc drops the condition of
 * first when the value has no bits or a function ignores it, and the block would see a packet that is not there.
 */
interface PacketMeta_ifc#(type m);
    method Bool   notEmpty;
    method m      first;
    method Action deq;
endinterface

//one metadata element per packet, it never waits for the packet's data to be taken, so a sink may take it first
interface PacketGet_ifc#(numeric type n, type m);
    interface PacketMeta_ifc#(m) meta;
    interface GetS#(Beat_t#(n))  data;
endinterface

interface PacketPut_ifc#(numeric type n, type m);
    interface Put#(m)          meta;
    interface Put#(Beat_t#(n)) data;
endinterface

interface PacketPipe_ifc#(numeric type n, type a, type b);
    interface PacketPut_ifc#(n, a) in;
    interface PacketGet_ifc#(n, b) out;
endinterface

//metadata that may wait until the packet's last beat is taken, only a store can handle that (mkPacketStoreWith)
interface PacketLate_ifc#(numeric type n, type m);
    interface PacketMeta_ifc#(m) meta;
    interface GetS#(Beat_t#(n))  data;
endinterface

function PacketLate_ifc#(n, m) packet_late(PacketGet_ifc#(n, m) x);
    return interface PacketLate_ifc;
        interface meta = x.meta;
        interface data = x.data;
    endinterface;
endfunction

function GetS#(t) fifof_gets(FIFOF#(t) f);
    return interface GetS;
        method first = f.first;
        method deq   = f.deq;
    endinterface;
endfunction

function PacketMeta_ifc#(m) fifof_meta(FIFOF#(m) f);
    return interface PacketMeta_ifc;
        method notEmpty = f.notEmpty;
        method first    = f.first;
        method deq      = f.deq;
    endinterface;
endfunction

function PacketGet_ifc#(n, m) packet_get(FIFOF#(m) f_meta, FIFOF#(Beat_t#(n)) f_data);
    return interface PacketGet_ifc;
        interface meta = fifof_meta(f_meta);
        interface data = fifof_gets(f_data);
    endinterface;
endfunction

function PacketPut_ifc#(n, m) packet_put(FIFOF#(m) f_meta, FIFOF#(Beat_t#(n)) f_data);
    return interface PacketPut_ifc;
        interface meta = toPut(f_meta);
        interface data = toPut(f_data);
    endinterface;
endfunction

//the packets of x with their metadata replaced
function PacketGet_ifc#(n, b) packet_map(function b f(a meta), PacketGet_ifc#(n, a) x);
    return interface PacketGet_ifc;
        interface PacketMeta_ifc meta;
            method notEmpty = x.meta.notEmpty;
            method first    = f(x.meta.first);
            method deq      = x.meta.deq;
        endinterface
        interface data = x.data;
    endinterface;
endfunction

//the only beat of a packet without bytes
function Beat_t#(n) empty_beat = Beat_t { bytes: replicate(0), count: 0, last: True, bad: False };

instance Connectable#(PacketGet_ifc#(n, m), PacketPut_ifc#(n, m));
    module mkConnection#(PacketGet_ifc#(n, m) a, PacketPut_ifc#(n, m) b)(Empty);
        mkConnection(a.data, b.data);

        rule r_meta;
            a.meta.deq;
            b.meta.put(a.meta.first);
        endrule
    endmodule
endinstance

//metadata buffer of a block of n bytes, narrow paths spend several beats on a packet and need one element only
//with ugenq the enq side is unguarded and the block checks notFull
module mkMetaFIFOF#(Integer n, Bool ugenq)(FIFOF#(t)) provisos(Bits#(t, t_w));
    FIFOF#(t) f_meta;
    if(n < 16) f_meta <- mkGFIFOF1(ugenq, False);
    else       f_meta <- mkGFIFOF(ugenq, False);
    return f_meta;
endmodule

/*
 * Room for the beats that arrive while the metadata beside them passes a number of register stages. Without it a wide
 * path is limited to the two beats of the block ahead, which can be one packet. On narrow paths a packet takes longer
 * than the stages and the data passes straight through.
 */
module mkPacketSlack#(Integer stages, PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, m));
    GetS#(Beat_t#(n)) beats = in.data;

    if(valueOf(n) >= 16) begin
        FIFOF#(Beat_t#(n)) f_data <- mkSizedFIFOF(stages + 1);

        rule r_data;
            in.data.deq;
            f_data.enq(in.data.first);
        endrule

        beats = fifof_gets(f_data);
    end

    interface meta = in.meta;
    interface data = beats;
endmodule

//metadata with a value computed from it
typedef struct {
    m meta;
    v value;
} Derived_t#(type m, type v) deriving(Bits, Eq, FShow);

/*
 * Register stage for a value computed from the metadata, the data passes beside it (mkPacketSlack). Below 32 bytes the
 * metadata is not copied but waits for the value, which costs a cycle per packet and stage.
 */
module mkMetaStage#(function v f(m meta), PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, Derived_t#(m, v))) provisos(Bits#(m, m_w), Bits#(v, v_w));
    PacketMeta_ifc#(Derived_t#(m, v)) stage;

    if(valueOf(n) < 32) begin
        Reg#(v)    rg_value <- mkRegU;
        Reg#(Bool) rg_valid <- mkReg(False);
        PulseWire  pw_value <- mkPulseWire;
        PulseWire  pw_taken <- mkPulseWire;

        rule r_value (in.meta.notEmpty && !rg_valid);
            rg_value <= f(in.meta.first);
            pw_value.send;
        endrule

        (* fire_when_enabled, no_implicit_conditions *)
        rule r_valid;
            rg_valid <= pw_value || (rg_valid && !pw_taken);
        endrule

        stage = interface PacketMeta_ifc;
            method notEmpty = rg_valid;
            method first if(rg_valid) = Derived_t { meta: in.meta.first, value: rg_value };
            method Action deq if(rg_valid);
                in.meta.deq;
                pw_taken.send;
            endmethod
        endinterface;
    end else begin
        FIFOF#(Derived_t#(m, v)) f_meta <- mkFIFOF;

        rule r_value;
            in.meta.deq;
            f_meta.enq(Derived_t { meta: in.meta.first, value: f(in.meta.first) });
        endrule

        stage = fifof_meta(f_meta);
    end

    interface meta = stage;
    interface data = in.data;
endmodule

//input buffer for blocks behind a synthesis boundary, inside one the blocks pull from their source
module mkPacketFifo(PacketPipe_ifc#(n, m, m)) provisos(Bits#(m, m_w));
    FIFOF#(m)          f_meta <- mkMetaFIFOF(valueOf(n), False);
    FIFOF#(Beat_t#(n)) f_data <- mkFIFOF;

    interface in  = packet_put(f_meta, f_data);
    interface out = packet_get(f_meta, f_data);
endmodule

//a header on the wire: its fields in order, most significant bit first
function Vector#(hb, Bit#(8)) header_bytes(h x) provisos(Bits#(h, h_w), Mul#(hb, 8, h_w)) = reverse(unpack(pack(x)));

function h bytes_header(Vector#(hb, Bit#(8)) b) provisos(Bits#(h, h_w), Mul#(hb, 8, h_w)) = unpack(pack(reverse(b)));

//the first k bytes of carry followed by next, split into the beat they fill and the rest
//k is known at elaboration, so this is wiring
function Tuple2#(Vector#(n, Bit#(8)), Vector#(n, Bit#(8))) join_bytes(Integer k, Vector#(n, Bit#(8)) carry, Vector#(n, Bit#(8)) next);
    Integer             n_n  = valueOf(n);
    Vector#(n, Bit#(8)) beat = replicate(0);
    Vector#(n, Bit#(8)) rest = replicate(0);
    for(Integer i = 0; i < n_n; i = i + 1) begin
        beat[i] = i < k ? carry[i] : next[i - k];
        rest[i] = i < k ? next[n_n - k + i] : 0;
    end
    return tuple2(beat, rest);
endfunction

endpackage

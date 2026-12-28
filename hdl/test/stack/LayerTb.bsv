package LayerTb;

import FIFOF :: *;
import GetPut :: *;
import Vector :: *;

import NetHeaders :: *;
import NetLayer :: *;
import Ipv4Layer :: *;
import EthLayer :: *;
import PacketStream :: *;
import UdpLayer :: *;

//the host under test and its peers, the same numbers as in layer_test.py

MacAddr_t tb_mac = 'h021122334455;
Bit#(12)  tb_vid = 'h123;

function EthSettings_t tb_eth(Bool multicast, Bool promiscuous) = EthSettings_t { mac: tb_mac, multicast: multicast, promiscuous: promiscuous };

function Ipv4Settings_t tb_ipv4(Bool multicast);
    return Ipv4Settings_t {
        addr:      'hc0a80164,
        mask:      'hffffff00,
        gateway:   'hc0a80101,
        ttl:       61,
        dscp:      'h2a,
        ecn:       1,
        multicast: multicast
    };
endfunction

//a MAC that shows which address was looked up, none for addresses that end in 254
function Maybe#(MacAddr_t) tb_lookup(Ipv4Addr_t addr) = addr[7:0] == 254 ? tagged Invalid : tagged Valid ({16'h0200, addr});

//a datagram to send with every field on a byte boundary
typedef struct {
    Bit#(8)    has_link;
    MacAddr_t  link;
    Ipv4Addr_t dst;
    Bit#(16)   src_port;
    Bit#(16)   dst_port;
    UInt#(16)  length;
    Bit#(16)   sum;
} TestSend_t deriving(Bits, Eq, FShow);

function UdpSend_t#(Ipv4Addr_t, MacAddr_t) tb_send(TestSend_t x) = UdpSend_t { dst: x.dst, link: x.has_link == 0 ? tagged Invalid : tagged Valid x.link, src_port: x.src_port, dst_port: x.dst_port, length: x.length, sum: x.sum };

typedef Vector#(64, Bit#(8)) Frame_t;

interface Peers_ifc#(numeric type n);
    interface PacketGet_ifc#(n, NoMeta_t) seen;       //the frames of the host
    interface PacketGet_ifc#(n, NoMeta_t) answers;
endinterface

/*
 * The other hosts on the network, they answer the ARP requests of the host under test for every address but those that
 * end in 254. Works on bytes and does not use the packet types of the stack.
 */
module mkPeers#(PacketGet_ifc#(n, NoMeta_t) in)(Peers_ifc#(n)) provisos(Add#(a__, TLog#(TAdd#(n, 1)), 8));
    Integer            n_n      = valueOf(n);
    FIFOF#(NoMeta_t)   f_meta   <- mkFIFOF;
    FIFOF#(Beat_t#(n)) f_data   <- mkFIFOF;
    Reg#(Frame_t)      rg_frame <- mkRegU;
    Reg#(UInt#(16))    rg_at    <- mkReg(0);
    FIFOF#(Frame_t)    f_answer <- mkSizedFIFOF(8);
    FIFOF#(NoMeta_t)   f_due    <- mkSizedFIFOF(8);
    Reg#(UInt#(8))     rg_sent  <- mkReg(0);

    Beat_t#(n) x     = in.data.first;
    Frame_t    frame = rg_frame;
    for(Integer i = 0; i < 64; i = i + 1) if(rg_at == fromInteger(div(i, n_n) * n_n)) frame[i] = x.bytes[mod(i, n_n)];

    function Bit#(16) half(Integer i)  = {frame[i], frame[i + 1]};
    Bool is_request = half(12) == 'h0806 && half(20) == 1 && frame[41] != 254;

    function Frame_t answer;
        Vector#(6, Bit#(8)) mac = newVector;
        mac[0] = 'h02;
        mac[1] = 0;
        for(Integer i = 0; i < 4; i = i + 1) mac[2 + i] = frame[38 + i];
        Frame_t y = replicate(0);
        for(Integer i = 0; i < 6; i = i + 1) begin
            y[i]      = frame[6 + i];
            y[6 + i]  = mac[i];
            y[22 + i] = mac[i];
            y[32 + i] = frame[22 + i];
        end
        for(Integer i = 0; i < 4; i = i + 1) begin
            y[28 + i] = frame[38 + i];
            y[38 + i] = frame[28 + i];
        end
        for(Integer i = 12; i < 21; i = i + 1) y[i] = frame[i];    //type and format as in the request
        y[21] = 2;
        return y;
    endfunction

    function Action pass;
        action
            in.data.deq;
            f_data.enq(x);
            rg_frame <= frame;
            rg_at    <= x.last ? 0 : rg_at + fromInteger(n_n);
        endaction
    endfunction

    rule r_data (!(x.last && is_request));
        pass;
    endrule

    rule r_answer (x.last && is_request);
        pass;
        f_answer.enq(answer);
        f_due.enq(0);
    endrule

    rule r_meta;
        in.meta.deq;
        f_meta.enq(0);
    endrule

    Bool last = rg_sent + fromInteger(n_n) >= 60;

    interface seen = packet_get(f_meta, f_data);
    interface PacketGet_ifc answers;
        interface meta = fifof_meta(f_due);
        interface GetS data;
            method Beat_t#(n) first;
                Vector#(n, Bit#(8)) bytes = newVector;
                for(Integer i = 0; i < n_n; i = i + 1) bytes[i] = f_answer.first[rg_sent + fromInteger(i)];
                return Beat_t { bytes: bytes, count: last ? truncate(60 - rg_sent) : fromInteger(n_n), last: last, bad: False };
            endmethod
            method Action deq;
                rg_sent <= last ? 0 : rg_sent + fromInteger(n_n);
                if(last) f_answer.deq;
            endmethod
        endinterface
    endinterface
endmodule

endpackage

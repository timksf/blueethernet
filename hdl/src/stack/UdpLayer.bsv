package UdpLayer;

import DefaultValue :: *;
import GetPut :: *;

import HeaderEngine :: *;
import InetSum :: *;
import NetHeaders :: *;
import NetLayer :: *;
import PacketRoute :: *;
import PacketStore :: *;
import PacketStream :: *;
import PacketTrim :: *;

//a datagram to send
typedef struct {
    a         dst;
    Maybe#(l) link;        //see NetSend_t
    Bit#(16)  src_port;
    Bit#(16)  dst_port;
    UInt#(16) length;      //payload bytes, not used with UDP_SUM_STORE, which counts them
    Bit#(16)  sum;         //one's complement sum of the payload, used with UDP_SUM_APP only
} UdpSend_t#(type a, type l) deriving(Bits, Eq, FShow);

typedef enum {
    UDP_SUM_NONE,     //send zero, which IPv4 allows
    UDP_SUM_STORE,    //hold each packet to compute it, one packet of latency and block RAM
    UDP_SUM_APP       //the application supplies the sum of the payload
} UdpSum_t deriving(Bits, Eq, FShow);

typedef struct {
    UdpSum_t sum;
    Integer  bytes;      //UDP_SUM_STORE: room for payload, a longer packet is dropped
    Integer  packets;    //UDP_SUM_STORE: room for metadata
} UdpTxCfg_t;

instance DefaultValue#(UdpTxCfg_t);
    defaultValue = UdpTxCfg_t {
        sum:     UDP_SUM_STORE,
        bytes:   2048,
        packets: 4
    };
endinstance

typedef enum {
    UDP_HEADER_CUT,        //dropped, the packet ends inside its header
    UDP_OTHER_PROTOCOL,    //dropped, not UDP by the network header
    UDP_INVALID,           //dropped, the length field is less than a header
    UDP_PAYLOAD_CUT,       //marked bad, the packet is shorter than its header says
    UDP_CHECKSUM,          //marked bad
    UDP_TX_BAD,            //not sent, the application marked it bad (UDP_SUM_STORE)
    UDP_TX_LONG            //not sent, longer than the store (UDP_SUM_STORE)
} UdpEvent_t deriving(Bits, Eq, FShow);

typedef 8 UdpHeaderBytes;

//what the UDP checksum covers besides header and payload, the same for every network layer. Without the UDP length.
function InetPart_t udp_pseudo_sum(a src, a dst) provisos(Bits#(a, a_w), Mul#(a_words, 16, a_w), Add#(1, a__, a_words));
    return inet_words(src) + inet_words(dst) + zeroExtend(protocol_udp);
endfunction

/*
 * UDP receive: moves the header into the metadata, cuts the payload to the length in the header and checks the
 * checksum unless it is zero. The bytes may be followed by others the network layer counts as payload.
 */
module mkUdpRxWith#(function Action on_event(UdpEvent_t what), PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, UdpMeta_t#(m))) provisos(
    Bits#(m, m_w),
    NetMeta#(m, a),
    Bits#(a, a_w),
    Mul#(a_words, 16, a_w),
    Add#(1, a__, a_words),
    Add#(TLog#(TAdd#(n, 1)), b__, 16)
);
    function Bool is_udp(UdpMeta_t#(m) x)              = net_protocol(x.lower) == protocol_udp;
    function Bool accepts(UdpMeta_t#(m) x)             = is_udp(x) && x.hdr.length >= fromInteger(valueOf(UdpHeaderBytes));
    function UInt#(16) payload_length(UdpMeta_t#(m) x) = x.hdr.length - fromInteger(valueOf(UdpHeaderBytes));
    function InetCheck_t check(UdpMeta_t#(m) x)        = InetCheck_t { enable: x.hdr.checksum != 0, init: udp_pseudo_sum(net_src(x.lower), net_dst(x.lower)) + zeroExtend(pack(x.hdr.length)) + inet_words(x.hdr) };

    let i_strip  <- mkHeaderStripWith(on_event(UDP_HEADER_CUT), in);
    let i_filter <- mkPacketFilterWith(on_event(is_udp(i_strip.meta.first) ? UDP_INVALID : UDP_OTHER_PROTOCOL), accepts, i_strip);
    let i_trim   <- mkPacketTrimWith(on_event(UDP_PAYLOAD_CUT), payload_length, i_filter);
    let i_check  <- mkInetCheckWith(on_event(UDP_CHECKSUM), check, i_trim);
    return i_check;
endmodule

module mkUdpRx#(PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, UdpMeta_t#(m))) provisos(
    Bits#(m, m_w),
    NetMeta#(m, a),
    Bits#(a, a_w),
    Mul#(a_words, 16, a_w),
    Add#(1, a__, a_words),
    Add#(TLog#(TAdd#(n, 1)), b__, 16)
);
    let i_rx <- mkUdpRxWith(no_event, in);
    return i_rx;
endmodule

/*
 * UDP transmit from network address src. With UDP_SUM_STORE a packet leaves when all of it has arrived, bad or too long
 * ones are not sent. The other settings pass the data through, length and bad are up to the application.
 */
module mkUdpTxWith#(function Action on_event(UdpEvent_t what), UdpTxCfg_t cfg, a src, PacketGet_ifc#(n, UdpSend_t#(a, l)) in)(PacketGet_ifc#(n, NetSend_t#(a, l))) provisos(
    Bits#(l, l_w),
    Bits#(a, a_w),
    Mul#(a_words, 16, a_w),
    Add#(1, a__, a_words),
    Add#(TLog#(TAdd#(n, 1)), b__, 16)
);
    //everything the checksum covers but the payload and the two length fields
    function InetPart_t base_sum(UdpSend_t#(a, l) x) = udp_pseudo_sum(src, x.dst) + zeroExtend(x.src_port) + zeroExtend(x.dst_port);

    //the checksum from the sum of all but the length fields, a zero is sent as ones because it means no checksum
    function Bit#(16) checksum(InetPart_t sum, UInt#(16) length);
        InetPart_t both = zeroExtend({pack(length + fromInteger(valueOf(UdpHeaderBytes))), 1'b0});
        Bit#(16)   full = ~inet_fold(zeroExtend(sum + both));
        return full == 0 ? '1 : full;
    endfunction

    function Layer_t#(UdpHeader_t, NetSend_t#(a, l)) layer(UdpSend_t#(a, l) x, UInt#(16) payload_length, Bit#(16) sum);
        UInt#(16) length = payload_length + fromInteger(valueOf(UdpHeaderBytes));
        return Layer_t { hdr: UdpHeader_t { src: x.src_port, dst: x.dst_port, length: length, checksum: sum }, lower: NetSend_t { dst: x.dst, link: x.link, protocol: protocol_udp, length: length } };
    endfunction

    PacketGet_ifc#(n, Layer_t#(UdpHeader_t, NetSend_t#(a, l))) ready = ?;

    if(cfg.sum == UDP_SUM_STORE) begin
        function Bit#(16) stored_sum(Summed_t#(UdpSend_t#(a, l)) x) = checksum(zeroExtend(x.sum), x.length);
        function Layer_t#(UdpHeader_t, NetSend_t#(a, l)) stored(Derived_t#(Summed_t#(UdpSend_t#(a, l)), Bit#(16)) x) = layer(x.meta.meta, x.meta.length, x.value);

        let i_sum   <- mkInetSum(base_sum, in);
        let i_store <- mkPacketStoreWith(PacketStoreEvents_t { on_bad: on_event(UDP_TX_BAD), on_full: on_event(UDP_TX_LONG) }, PacketStoreCfg_t { bytes: cfg.bytes, packets: cfg.packets, drop_bad: True, drop_full: False }, i_sum);
        let i_final <- mkMetaStage(stored_sum, i_store);
        ready = packet_map(stored, i_final);
    end else if(cfg.sum == UDP_SUM_APP) begin
        function InetPart_t app_base(UdpSend_t#(a, l) x) = base_sum(x) + zeroExtend(x.sum);
        function Bit#(16) app_sum(Derived_t#(UdpSend_t#(a, l), InetPart_t) x) = checksum(x.value, x.meta.length);
        function Layer_t#(UdpHeader_t, NetSend_t#(a, l)) app(Derived_t#(Derived_t#(UdpSend_t#(a, l), InetPart_t), Bit#(16)) x) = layer(x.meta.meta, x.meta.meta.length, x.value);

        let i_slack <- mkPacketSlack(2, in);
        let i_base  <- mkMetaStage(app_base, i_slack);
        let i_final <- mkMetaStage(app_sum, i_base);
        ready = packet_map(app, i_final);
    end else begin
        function Layer_t#(UdpHeader_t, NetSend_t#(a, l)) plain(UdpSend_t#(a, l) x) = layer(x, x.length, 0);

        ready = packet_map(plain, in);
    end

    let i_insert <- mkHeaderInsert(ready);
    return i_insert;
endmodule

module mkUdpTx#(UdpTxCfg_t cfg, a src, PacketGet_ifc#(n, UdpSend_t#(a, l)) in)(PacketGet_ifc#(n, NetSend_t#(a, l))) provisos(
    Bits#(l, l_w),
    Bits#(a, a_w),
    Mul#(a_words, 16, a_w),
    Add#(1, a__, a_words),
    Add#(TLog#(TAdd#(n, 1)), b__, 16)
);
    let i_tx <- mkUdpTxWith(no_event, cfg, src, in);
    return i_tx;
endmodule

//sends to where a datagram came from, straight back over the link it arrived on
function UdpSend_t#(a, l) udp_reply(UdpMeta_t#(Layer_t#(h, m)) x) provisos(NetMeta#(Layer_t#(h, m), a), LinkMeta#(m, l));
    return UdpSend_t { dst: net_src(x.lower), link: tagged Valid link_src(x.lower.lower), src_port: x.hdr.dst, dst_port: x.hdr.src, length: x.hdr.length - fromInteger(valueOf(UdpHeaderBytes)), sum: 0 };
endfunction

endpackage

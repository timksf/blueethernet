package Ipv4Layer;

import FIFOF :: *;
import GetPut :: *;
import Vector :: *;

import HeaderEngine :: *;
import InetSum :: *;
import NetHeaders :: *;
import NetLayer :: *;
import PacketRoute :: *;
import PacketStream :: *;
import PacketTrim :: *;

//a change while packets pass can damage one of them
typedef struct {
    Ipv4Addr_t addr;
    Ipv4Addr_t mask;         //the network addr is in
    Ipv4Addr_t gateway;      //next hop to other networks
    Bit#(8)    ttl;
    Bit#(6)    dscp;
    Bit#(2)    ecn;
    Bool       multicast;    //receive every multicast packet
} Ipv4Settings_t deriving(Bits, Eq, FShow);

typedef enum {
    IPV4_ACCEPT,         //not reported
    IPV4_HEADER_CUT,     //dropped, the packet ends inside its header
    IPV4_OTHER_TYPE,     //dropped, not IPv4 by its EtherType
    IPV4_INVALID,        //dropped, wrong version or length, or it has options
    IPV4_CHECKSUM,       //dropped, wrong header checksum
    IPV4_FRAGMENT,       //dropped, reassembly is not supported
    IPV4_ADDRESS,        //dropped, for somebody else
    IPV4_PAYLOAD_CUT,    //marked bad, the packet is shorter than its header says
    IPV4_NO_PROTOCOL,    //dropped, mkIpv4Host has no handler for it
    IPV4_NO_LINK         //not sent, the resolver found no link address
} Ipv4Event_t deriving(Bits, Eq, FShow);

typedef 20 Ipv4HeaderBytes;

//a received packet with the sums of both halves of its header
typedef Derived_t#(Ipv4Meta_t#(m), Vector#(2, InetPart_t)) Ipv4Sums_t#(type m);

function Bool ipv4_is_multicast(Ipv4Addr_t a) = a[31:28] == 'he;

//the limited broadcast address or the one of the own network
function Bool ipv4_is_broadcast(Ipv4Settings_t settings, Ipv4Addr_t a) = a == '1 || a == (settings.addr | ~settings.mask);

//whose link address a packet needs, all ones for a broadcast
function Ipv4Addr_t ipv4_next_hop(Ipv4Settings_t settings, Ipv4Addr_t dst);
    Bool on_link = ((dst ^ settings.addr) & settings.mask) == 0;
    if(ipv4_is_broadcast(settings, dst))        return '1;
    else if(on_link || ipv4_is_multicast(dst))  return dst;
    else                                        return settings.gateway;
endfunction

/*
 * IPv4 receive: checks the header, moves it into the metadata and cuts the padding off the payload. A packet that is
 * not for this host or cannot be handled is dropped, one with missing bytes passes with bad set.
 */
module mkIpv4RxWith#(function Action on_event(Ipv4Event_t what), Ipv4Settings_t settings, PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, Ipv4Meta_t#(m))) provisos(
    Bits#(m, m_w),
    LinkMeta#(m, l),
    Add#(TLog#(TAdd#(n, 1)), a__, 16)
);
    //stage 1: the header words in two sums
    function Vector#(2, InetPart_t) sums(Ipv4Meta_t#(m) x);
        Tuple2#(Bit#(80), Bit#(80)) halves = split(pack(x.hdr));
        return cons(inet_words(tpl_1(halves)), cons(inet_words(tpl_2(halves)), nil));
    endfunction

    //stage 2: the verdict
    function Ipv4Event_t verdict(Ipv4Sums_t#(m) x);
        let  hdr      = x.meta.hdr;
        Bool sum_ok   = inet_fold(zeroExtend(x.value[0] + x.value[1])) == 'hffff;
        Bool for_us   = hdr.dst == settings.addr || ipv4_is_broadcast(settings, hdr.dst) || (settings.multicast && ipv4_is_multicast(hdr.dst));
        Bool fragment = hdr.flags[0] == 1 || hdr.fragment_offset != 0;
        if(link_type(x.meta.lower) != ethertype_ipv4)                                                   return IPV4_OTHER_TYPE;
        else if(hdr.version != 4 || hdr.ihl != 5 || hdr.length < fromInteger(valueOf(Ipv4HeaderBytes))) return IPV4_INVALID;
        else if(!sum_ok)                                                                                return IPV4_CHECKSUM;
        else if(fragment)                                                                               return IPV4_FRAGMENT;
        else if(!for_us)                                                                                return IPV4_ADDRESS;
        else                                                                                            return IPV4_ACCEPT;
    endfunction

    function Bool accepted(Derived_t#(Ipv4Sums_t#(m), Ipv4Event_t) x)          = x.value == IPV4_ACCEPT;
    function Ipv4Meta_t#(m) headers(Derived_t#(Ipv4Sums_t#(m), Ipv4Event_t) x) = x.meta.meta;
    function UInt#(16) payload_length(Ipv4Meta_t#(m) x)                        = x.hdr.length - fromInteger(valueOf(Ipv4HeaderBytes));

    let i_strip   <- mkHeaderStripWith(on_event(IPV4_HEADER_CUT), in);
    let i_slack   <- mkPacketSlack(3, i_strip);
    let i_sums    <- mkMetaStage(sums, i_slack);
    let i_verdict <- mkMetaStage(verdict, i_sums);
    let i_filter  <- mkPacketFilterWith(on_event(i_verdict.meta.first.value), accepted, i_verdict);
    let i_trim    <- mkPacketTrimWith(on_event(IPV4_PAYLOAD_CUT), payload_length, packet_map(headers, i_filter));
    return i_trim;
endmodule

module mkIpv4Rx#(Ipv4Settings_t settings, PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, Ipv4Meta_t#(m))) provisos(Bits#(m, m_w), LinkMeta#(m, l), Add#(TLog#(TAdd#(n, 1)), a__, 16));
    let i_rx <- mkIpv4RxWith(no_event, settings, in);
    return i_rx;
endmodule

typedef struct {
    NetSend_t#(Ipv4Addr_t, l) send;
    v                         sum;
} Ipv4Pending_t#(type l, type v) deriving(Bits, Eq, FShow);

/*
 * IPv4 transmit: finds the link address of the next hop, builds the header and sends it ahead of the packet. While the
 * resolver works the packets behind wait too. One without an answer is dropped.
 */
module mkIpv4TxWith#(function Action on_event(Ipv4Event_t what), Ipv4Settings_t settings, Resolver_ifc#(Ipv4Addr_t, l) resolver, PacketGet_ifc#(n, NetSend_t#(Ipv4Addr_t, l)) in)(PacketGet_ifc#(n, LinkSend_t#(l))) provisos(Bits#(l, l_w));
    FIFOF#(Ipv4Pending_t#(l, InetPart_t)) f_wait  <- mkMetaFIFOF(valueOf(n), False);
    FIFOF#(Ipv4Pending_t#(l, Bit#(16)))   f_send  <- mkMetaFIFOF(valueOf(n), False);
    let                                   i_slack <- mkPacketSlack(4, in);    //one of them in the resolver

    function Ipv4Header_t header(NetSend_t#(Ipv4Addr_t, l) x, Bit#(16) checksum);
        return Ipv4Header_t {
            version:         4,
            ihl:             5,
            dscp:            settings.dscp,
            ecn:             settings.ecn,
            length:          x.length + fromInteger(valueOf(Ipv4HeaderBytes)),
            id:              0,
            flags:           'b010,    //do not fragment
            fragment_offset: 0,
            ttl:             settings.ttl,
            protocol:        x.protocol,
            checksum:        checksum,
            src:             settings.addr,
            dst:             x.dst
        };
    endfunction

    //stage 1: ask for the link address if it is not known, sum the header
    NetSend_t#(Ipv4Addr_t, l) x = i_slack.meta.first;

    rule r_known (isValid(x.link));
        i_slack.meta.deq;
        f_wait.enq(Ipv4Pending_t { send: x, sum: inet_words(header(x, 0)) });
    endrule

    rule r_ask (!isValid(x.link));
        i_slack.meta.deq;
        resolver.request.put(ipv4_next_hop(settings, x.dst));
        f_wait.enq(Ipv4Pending_t { send: x, sum: inet_words(header(x, 0)) });
    endrule

    //stage 2: the checksum and the answer
    function Action send(Maybe#(l) link);
        action
            NetSend_t#(Ipv4Addr_t, l) y = f_wait.first.send;
            y.link = link;
            f_wait.deq;
            f_send.enq(Ipv4Pending_t { send: y, sum: ~inet_fold(zeroExtend(f_wait.first.sum)) });
        endaction
    endfunction

    rule r_send (isValid(f_wait.first.send.link));
        send(f_wait.first.send.link);
    endrule

    rule r_answer (!isValid(f_wait.first.send.link));
        let link <- resolver.response.get;
        send(link);
    endrule

    PacketGet_ifc#(n, Ipv4Pending_t#(l, Bit#(16))) pending = interface PacketGet_ifc;
        interface meta = fifof_meta(f_send);
        interface data = i_slack.data;
    endinterface;

    function Bool has_link(Ipv4Pending_t#(l, Bit#(16)) y) = isValid(y.send.link);
    function Layer_t#(Ipv4Header_t, LinkSend_t#(l)) layer(Ipv4Pending_t#(l, Bit#(16)) y) = Layer_t { hdr: header(y.send, y.sum), lower: LinkSend_t { dst: fromMaybe(?, y.send.link), ethertype: ethertype_ipv4 } };

    let i_filter <- mkPacketFilterWith(on_event(IPV4_NO_LINK), has_link, pending);
    let i_insert <- mkHeaderInsert(packet_map(layer, i_filter));
    return i_insert;
endmodule

module mkIpv4Tx#(Ipv4Settings_t settings, Resolver_ifc#(Ipv4Addr_t, l) resolver, PacketGet_ifc#(n, NetSend_t#(Ipv4Addr_t, l)) in)(PacketGet_ifc#(n, LinkSend_t#(l))) provisos(Bits#(l, l_w));
    let i_tx <- mkIpv4TxWith(no_event, settings, resolver, in);
    return i_tx;
endmodule

//a protocol on top of IPv4: attach builds its handler, which takes the received packets and returns the ones to send
typedef struct {
    Bit#(8) protocol;
    function Module#(PacketGet_ifc#(n, NetSend_t#(Ipv4Addr_t, l))) f(PacketGet_ifc#(n, Ipv4Meta_t#(m)) rx) attach;
} IpProtocol_t#(numeric type n, type l, type m);

/*
 * An IPv4 host with a list of protocols. A handler that can stall needs a store that drops at its input
 * (mkPacketStore), else it holds up the others.
 */
module [Module] mkIpv4HostWith#(function Action on_event(Ipv4Event_t what), Ipv4Settings_t settings, Resolver_ifc#(Ipv4Addr_t, l) resolver, Vector#(k, IpProtocol_t#(n, l, m)) protocols, PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, LinkSend_t#(l))) provisos(
    Bits#(m, m_w),
    Bits#(l, l_w),
    LinkMeta#(m, l),
    Add#(TLog#(TAdd#(n, 1)), a__, 16)
);
    function Bool is_for(IpProtocol_t#(n, l, m) p, Ipv4Meta_t#(m) x) = x.hdr.protocol == p.protocol;

    let i_rx    <- mkIpv4RxWith(on_event, settings, in);
    let i_demux <- mkPacketDemuxWith(on_event(IPV4_NO_PROTOCOL), map(is_for, protocols), i_rx);

    Vector#(k, PacketGet_ifc#(n, NetSend_t#(Ipv4Addr_t, l))) i_handlers = newVector;
    for(Integer i = 0; i < valueOf(k); i = i + 1) i_handlers[i] <- protocols[i].attach(i_demux[i]);

    let i_mux   <- mkPacketMux(MUX_FAIR, i_handlers);
    let i_tx    <- mkIpv4TxWith(on_event, settings, resolver, i_mux);
    return i_tx;
endmodule

module [Module] mkIpv4Host#(Ipv4Settings_t settings, Resolver_ifc#(Ipv4Addr_t, l) resolver, Vector#(k, IpProtocol_t#(n, l, m)) protocols, PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, LinkSend_t#(l))) provisos(
    Bits#(m, m_w),
    Bits#(l, l_w),
    LinkMeta#(m, l),
    Add#(TLog#(TAdd#(n, 1)), a__, 16)
);
    let i_host <- mkIpv4HostWith(no_event, settings, resolver, protocols, in);
    return i_host;
endmodule

endpackage

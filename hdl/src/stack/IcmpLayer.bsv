package IcmpLayer;

import GetPut :: *;

import HeaderEngine :: *;
import InetSum :: *;
import Ipv4Layer :: *;
import NetHeaders :: *;
import NetLayer :: *;
import PacketRoute :: *;
import PacketStore :: *;
import PacketStream :: *;

typedef enum {
    ICMP_HEADER_CUT,    //dropped, the packet ends inside its header
    ICMP_OTHER,         //dropped, not an echo request to the address of this host
    ICMP_BAD,           //dropped, damaged or with a wrong checksum
    ICMP_NO_ROOM,       //dropped, longer than the store or the replies before it wait for the transmit side
    ICMP_REPLY          //answered
} IcmpEvent_t deriving(Bits, Eq, FShow);

Bit#(8) icmp_echo_reply   = 0;
Bit#(8) icmp_echo_request = 8;

/*
 * Answers ping, a handler for the protocol list of mkIpv4Host. A reply is the request with another type, so only the
 * checksum changes. It leaves when all of the request has arrived, and a request is dropped rather than held back, so
 * ping never stops the receive path. bytes is the room for them. Requests to a broadcast address get no answer.
 */
module mkIcmpEchoWith#(function Action on_event(IcmpEvent_t what), Integer bytes, Ipv4Addr_t addr, PacketGet_ifc#(n, Ipv4Meta_t#(m)) rx)(PacketGet_ifc#(n, NetSend_t#(Ipv4Addr_t, l))) provisos(
    Bits#(m, m_w),
    Bits#(l, l_w),
    LinkMeta#(m, l)
);
    function Bool accepts(Layer_t#(IcmpHeader_t, Ipv4Meta_t#(m)) x)      = net_protocol(x.lower) == protocol_icmp && net_dst(x.lower) == addr && x.hdr.icmp_type == icmp_echo_request && x.hdr.code == 0;
    function InetCheck_t check(Layer_t#(IcmpHeader_t, Ipv4Meta_t#(m)) x) = InetCheck_t { enable: True, init: inet_words(x.hdr) };

    //the type goes from 8 to 0, which leaves the checksum 0x0800 higher. The sum never comes out as 0, which would be wrong for a message of zeros
    function Layer_t#(IcmpHeader_t, NetSend_t#(Ipv4Addr_t, l)) reply(Layer_t#(IcmpHeader_t, Ipv4Meta_t#(m)) x);
        return Layer_t {
            hdr:   IcmpHeader_t { icmp_type: icmp_echo_reply, code: 0, checksum: inet_fold(zeroExtend(x.hdr.checksum) + 'h0800) },
            lower: NetSend_t { dst: net_src(x.lower), link: tagged Valid link_src(x.lower.lower), protocol: protocol_icmp, length: x.lower.hdr.length - fromInteger(valueOf(Ipv4HeaderBytes)) }
        };
    endfunction

    let i_strip  <- mkHeaderStripWith(on_event(ICMP_HEADER_CUT), rx);
    let i_filter <- mkPacketFilterWith(on_event(ICMP_OTHER), accepts, i_strip);
    let i_check  <- mkInetCheck(check, i_filter);
    let i_store  <- mkPacketStoreWith(PacketStoreEvents_t { on_bad: on_event(ICMP_BAD), on_full: on_event(ICMP_NO_ROOM) }, PacketStoreCfg_t { bytes: bytes, packets: 4, drop_bad: True, drop_full: True }, packet_late(packet_map(reply, i_check)));
    let i_insert <- mkHeaderInsert(i_store);

    interface PacketMeta_ifc meta;
        method notEmpty = i_insert.meta.notEmpty;
        method first    = i_insert.meta.first;
        method Action deq;
            i_insert.meta.deq;
            on_event(ICMP_REPLY);
        endmethod
    endinterface
    interface data = i_insert.data;
endmodule

//room for one ping that fills an Ethernet frame, or several short ones
module mkIcmpEcho#(Ipv4Addr_t addr, PacketGet_ifc#(n, Ipv4Meta_t#(m)) rx)(PacketGet_ifc#(n, NetSend_t#(Ipv4Addr_t, l))) provisos(Bits#(m, m_w), Bits#(l, l_w), LinkMeta#(m, l));
    let i_echo <- mkIcmpEchoWith(no_event, 2048, addr, rx);
    return i_echo;
endmodule

endpackage

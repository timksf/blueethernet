package UdpStack;

import Connectable :: *;
import DefaultValue :: *;
import GetPut :: *;
import Vector :: *;

import ArpLayer :: *;
import EthLayer :: *;
import IcmpLayer :: *;
import Ipv4Layer :: *;
import NetHeaders :: *;
import NetLayer :: *;
import PacketRoute :: *;
import PacketStore :: *;
import PacketStream :: *;
import UdpLayer :: *;

typedef struct {
    ArpCfg_t   arp;           //with 0 entries there is no ARP and everything goes to settings.peer
    Integer    icmp_bytes;    //room for ping requests, 0 leaves ping out
    UdpTxCfg_t udp_tx;
    Integer    rx_bytes;      //room for received datagrams, whole and good ones only. With 0 all pass, but a slow application stops ARP and ping
    Integer    rx_packets;    //room for their metadata
} UdpStackCfg_t;

instance DefaultValue#(UdpStackCfg_t);
    defaultValue = UdpStackCfg_t {
        arp:        defaultValue,
        icmp_bytes: 2048,
        udp_tx:     defaultValue,
        rx_bytes:   4096,
        rx_packets: 8
    };
endinstance

typedef struct {
    EthSettings_t  eth;
    Ipv4Settings_t ipv4;
    MacAddr_t      peer;    //used without ARP only
} UdpStackSettings_t deriving(Bits, Eq, FShow);

//what happened in which layer
typedef union tagged {
    EthEvent_t  Eth;
    ArpEvent_t  Arp;
    Ipv4Event_t Ipv4;
    IcmpEvent_t Icmp;
    UdpEvent_t  Udp;
    void        RxBad;     //datagram dropped, damaged or marked bad by a layer (rx_bytes > 0)
    void        RxFull;    //datagram dropped, no room (rx_bytes > 0)
} StackEvent_t deriving(Bits, Eq, FShow);

typedef UdpSend_t#(Ipv4Addr_t, MacAddr_t)  EthUdpSend_t;
typedef UdpMeta_t#(Ipv4Meta_t#(EthMeta_t)) EthUdpMeta_t;

interface UdpStack_ifc#(numeric type n, type r);
    //application
    interface PacketPut_ifc#(n, EthUdpSend_t) tx;
    interface PacketGet_ifc#(n, r)            rx;

    //MAC, frames without preamble and FCS. Short frames are not padded, the MAC does that
    interface PacketPut_ifc#(n, NoMeta_t)     mac_rx;
    interface PacketGet_ifc#(n, NoMeta_t)     mac_tx;

    method Action                             clear_arp;
endinterface

/*
 * A UDP endpoint with ARP and ping. keep picks what the application needs from the headers of a datagram, the rest is
 * not stored. It has buffers at both inputs, so it can have its own synthesis boundary.
 *   mac_rx -> Ethernet -> ARP ----------------> \
 *                      \-> IPv4 -> ping ------>  IPv4 -> Ethernet -> mac_tx
 *                               \-> UDP -> rx  tx -> UDP /
 */
module mkUdpStackWith#(function Action on_event(StackEvent_t what), function r keep(EthUdpMeta_t meta), UdpStackCfg_t cfg, UdpStackSettings_t settings)(UdpStack_ifc#(n, r)) provisos(Bits#(r, r_w), Add#(TLog#(TAdd#(n, 1)), a__, 16));
    function Action on_eth(EthEvent_t what)   = on_event(tagged Eth what);
    function Action on_arp(ArpEvent_t what)   = on_event(tagged Arp what);
    function Action on_ipv4(Ipv4Event_t what) = on_event(tagged Ipv4 what);
    function Action on_icmp(IcmpEvent_t what) = on_event(tagged Icmp what);
    function Action on_udp(UdpEvent_t what)   = on_event(tagged Udp what);

    function Bool is_arp(EthMeta_t x)               = link_type(x) == ethertype_arp;
    function Bool is_icmp(Ipv4Meta_t#(EthMeta_t) x) = net_protocol(x) == protocol_icmp;

    PacketPipe_ifc#(n, NoMeta_t, NoMeta_t)         i_mac  <- mkPacketFifo;
    PacketPipe_ifc#(n, EthUdpSend_t, EthUdpSend_t) i_app  <- mkPacketFifo;
    PacketGet_ifc#(n, EthMeta_t)                   i_eth  <- mkEthRxWith(on_eth, settings.eth, i_mac.out);

    //link layer: ARP takes its packets, the IPv4 layer drops what is neither
    Maybe#(Arp_ifc#(n))                  arp      = tagged Invalid;
    PacketGet_ifc#(n, EthMeta_t)         to_ipv4  = i_eth;
    Resolver_ifc#(Ipv4Addr_t, MacAddr_t) resolver = ?;

    if(cfg.arp.entries > 0) begin
        let i_types <- mkPacketDemux(cons(is_arp, cons(constFn(True), nil)), i_eth);
        let i_arp   <- mkArpWith(on_arp, cfg.arp, settings.eth.mac, settings.ipv4.addr, i_types[0]);
        arp      = tagged Valid i_arp;
        to_ipv4  = i_types[1];
        resolver = i_arp.resolver;
    end else begin
        function Maybe#(MacAddr_t) lookup(Ipv4Addr_t a) = tagged Valid fromMaybe(settings.peer, ipv4_group_mac(a));

        resolver <- mkFunctionResolver(lookup);
    end

    //network layer: ping takes its packets, the UDP layer drops what is neither
    PacketGet_ifc#(n, Ipv4Meta_t#(EthMeta_t))            i_ipv4   <- mkIpv4RxWith(on_ipv4, settings.ipv4, to_ipv4);
    PacketGet_ifc#(n, Ipv4Meta_t#(EthMeta_t))            to_udp    = i_ipv4;
    PacketGet_ifc#(n, NetSend_t#(Ipv4Addr_t, MacAddr_t)) i_udp_tx <- mkUdpTxWith(on_udp, cfg.udp_tx, settings.ipv4.addr, i_app.out);
    PacketGet_ifc#(n, NetSend_t#(Ipv4Addr_t, MacAddr_t)) to_send   = i_udp_tx;

    if(cfg.icmp_bytes > 0) begin
        let i_protocols <- mkPacketDemux(cons(is_icmp, cons(constFn(True), nil)), i_ipv4);
        let i_echo      <- mkIcmpEchoWith(on_icmp, cfg.icmp_bytes, settings.ipv4.addr, i_protocols[0]);
        let i_mux       <- mkPacketMux(MUX_FAIR, cons(i_echo, cons(i_udp_tx, nil)));
        to_udp  = i_protocols[1];
        to_send = i_mux;
    end

    //receive
    PacketGet_ifc#(n, EthUdpMeta_t) i_udp_rx <- mkUdpRxWith(on_udp, to_udp);
    PacketGet_ifc#(n, r)            received  = packet_map(keep, i_udp_rx);

    if(cfg.rx_bytes > 0) begin
        received <- mkPacketStoreWith(PacketStoreEvents_t { on_bad: on_event(tagged RxBad), on_full: on_event(tagged RxFull) }, PacketStoreCfg_t { bytes: cfg.rx_bytes, packets: cfg.rx_packets, drop_bad: True, drop_full: True }, packet_late(packet_map(keep, i_udp_rx)));
    end

    //transmit
    PacketGet_ifc#(n, LinkSend_t#(MacAddr_t)) i_ipv4_tx <- mkIpv4TxWith(on_ipv4, settings.ipv4, resolver, to_send);
    PacketGet_ifc#(n, LinkSend_t#(MacAddr_t)) frames     = i_ipv4_tx;

    if(arp matches tagged Valid .i_arp) begin
        frames <- mkPacketMux(MUX_FAIR, cons(i_arp.out, cons(i_ipv4_tx, nil)));
    end

    let i_eth_tx <- mkEthTx(settings.eth.mac, frames);

    interface tx     = i_app.in;
    interface rx     = received;
    interface mac_rx = i_mac.in;
    interface mac_tx = i_eth_tx;
    method Action clear_arp;
        if(arp matches tagged Valid .i_arp) i_arp.clear;
    endmethod
endmodule

//with all headers of a datagram in its metadata
module mkUdpStack#(UdpStackCfg_t cfg, UdpStackSettings_t settings)(UdpStack_ifc#(n, EthUdpMeta_t)) provisos(Add#(TLog#(TAdd#(n, 1)), a__, 16));
    let i_stack <- mkUdpStackWith(no_event, id, cfg, settings);
    return i_stack;
endmodule

endpackage

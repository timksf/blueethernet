package TestReceive;

import Vector :: *;

import EthLayer :: *;
import Ipv4Layer :: *;
import LayerTb :: *;
import NetHeaders :: *;
import NetLayer :: *;
import PacketStream :: *;
import PacketTb :: *;
import UdpLayer :: *;

interface TestReceive_ifc#(numeric type n);
endinterface

//a UDP service that returns every datagram
module [Module] mkUdpEcho#(Ipv4Settings_t settings, PacketGet_ifc#(n, Ipv4Meta_t#(m)) rx)(PacketGet_ifc#(n, NetSend_t#(Ipv4Addr_t, l))) provisos(
    Bits#(m, m_w),
    Bits#(l, l_w),
    LinkMeta#(m, l),
    Add#(TLog#(TAdd#(n, 1)), a__, 16)
);
    let i_rx <- mkUdpRxWith(tb_code("host_udp"), rx);
    let i_tx <- mkUdpTxWith(tb_code("host_udp"), UdpTxCfg_t { sum: UDP_SUM_STORE, bytes: 512, packets: 4 }, settings.addr, packet_map(udp_reply, i_rx));
    return i_tx;
endmodule

//a protocol without a header of its own that returns every packet
module [Module] mkRawEcho#(PacketGet_ifc#(n, Ipv4Meta_t#(m)) rx)(PacketGet_ifc#(n, NetSend_t#(Ipv4Addr_t, l))) provisos(LinkMeta#(m, l));
    function NetSend_t#(Ipv4Addr_t, l) reply(Ipv4Meta_t#(m) x) = NetSend_t { dst: net_src(x), link: tagged Valid link_src(x.lower), protocol: x.hdr.protocol, length: x.hdr.length - 20 };

    return packet_map(reply, rx);
endmodule

/*
 * Receivers at width n, judged by layer_test.py:
 *   rx     Ethernet, IPv4, UDP
 *   vlan   the same on a VLAN, with multicast
 *   host   a promiscuous IPv4 host with a UDP echo and a raw echo
 */
module [Module] mkTestReceive(TestReceive_ifc#(n)) provisos(Add#(TLog#(TAdd#(n, 1)), a__, 16));
    TbClock_ifc                          i_tb        <- mkTbClock;

    PacketGet_ifc#(n, NoMeta_t)          i_rx        <- mkPlayer("rx", i_tb, 0);
    let                                  i_rx_eth    <- mkEthRxWith(tb_code("rx_eth"), tb_eth(False, False), i_rx);
    let                                  i_rx_ipv4   <- mkIpv4RxWith(tb_code("rx_ipv4"), tb_ipv4(False), i_rx_eth);
    let                                  i_rx_udp    <- mkUdpRxWith(tb_code("rx_udp"), i_rx_ipv4);
    mkSink("rx", i_tb, i_tb.go(2), i_tb.go(3), i_rx_udp);

    PacketGet_ifc#(n, NoMeta_t)          i_vlan      <- mkPlayer("vlan", i_tb, 4);
    let                                  i_vlan_eth  <- mkEthRxWith(tb_code("vlan_eth"), tb_eth(True, False), i_vlan);
    let                                  i_vlan_tag  <- mkVlanRxWith(tb_code("vlan_tag"), tb_vid, i_vlan_eth);
    let                                  i_vlan_ipv4 <- mkIpv4RxWith(tb_code("vlan_ipv4"), tb_ipv4(True), i_vlan_tag);
    let                                  i_vlan_udp  <- mkUdpRxWith(tb_code("vlan_udp"), i_vlan_ipv4);
    mkSink("vlan", i_tb, i_tb.go(6), i_tb.go(7), i_vlan_udp);

    Vector#(2, IpProtocol_t#(n, MacAddr_t, EthMeta_t)) protocols = newVector;
    protocols[0] = IpProtocol_t { protocol: protocol_udp, attach: mkUdpEcho(tb_ipv4(False)) };
    protocols[1] = IpProtocol_t { protocol: 253,          attach: mkRawEcho };

    PacketGet_ifc#(n, NoMeta_t)          i_host      <- mkPlayer("host", i_tb, 8);
    Resolver_ifc#(Ipv4Addr_t, MacAddr_t) i_host_link <- mkFunctionResolver(tb_lookup);
    let                                  i_host_rx   <- mkEthRxWith(tb_code("host_eth"), tb_eth(False, True), i_host);
    let                                  i_host_ipv4 <- mkIpv4HostWith(tb_code("host_ipv4"), tb_ipv4(False), i_host_link, protocols, i_host_rx);
    let                                  i_host_tx   <- mkEthTx(tb_mac, i_host_ipv4);
    mkSink("host", i_tb, i_tb.go(10), i_tb.go(11), i_host_tx);
endmodule

module [Module] mkTestReceive1(Empty);
    TestReceive_ifc#(1) i_test <- mkTestReceive;
endmodule

module [Module] mkTestReceive2(Empty);
    TestReceive_ifc#(2) i_test <- mkTestReceive;
endmodule

module [Module] mkTestReceive4(Empty);
    TestReceive_ifc#(4) i_test <- mkTestReceive;
endmodule

module [Module] mkTestReceive8(Empty);
    TestReceive_ifc#(8) i_test <- mkTestReceive;
endmodule

module [Module] mkTestReceive16(Empty);
    TestReceive_ifc#(16) i_test <- mkTestReceive;
endmodule

module [Module] mkTestReceive32(Empty);
    TestReceive_ifc#(32) i_test <- mkTestReceive;
endmodule

module [Module] mkTestReceive64(Empty);
    TestReceive_ifc#(64) i_test <- mkTestReceive;
endmodule

endpackage

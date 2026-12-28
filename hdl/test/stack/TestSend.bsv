package TestSend;

import EthLayer :: *;
import Ipv4Layer :: *;
import LayerTb :: *;
import NetHeaders :: *;
import NetLayer :: *;
import PacketStream :: *;
import PacketTb :: *;
import UdpLayer :: *;

interface TestSend_ifc#(numeric type n);
endinterface

/*
 * Senders at width n, judged by layer_test.py:
 *   store   checksum computed in a store of 512 bytes
 *   app     payload sum from the application, on a VLAN
 *   plain   no checksum
 */
module mkTestSend(TestSend_ifc#(n)) provisos(Add#(TLog#(TAdd#(n, 1)), a__, 16));
    TbClock_ifc                              i_tb          <- mkTbClock;
    Ipv4Settings_t                           ipv4           = tb_ipv4(False);

    PacketGet_ifc#(n, TestSend_t)            i_store       <- mkPlayer("store", i_tb, 0);
    Resolver_ifc#(Ipv4Addr_t, MacAddr_t)     i_store_link  <- mkFunctionResolver(tb_lookup);
    let                                      i_store_udp   <- mkUdpTxWith(tb_code("store_udp"), UdpTxCfg_t { sum: UDP_SUM_STORE, bytes: 512, packets: 4 }, ipv4.addr, packet_map(tb_send, i_store));
    let                                      i_store_ipv4  <- mkIpv4TxWith(tb_code("store_ipv4"), ipv4, i_store_link, i_store_udp);
    let                                      i_store_eth   <- mkEthTx(tb_mac, i_store_ipv4);
    mkSink("store", i_tb, i_tb.go(2), i_tb.go(3), i_store_eth);

    PacketGet_ifc#(n, TestSend_t)            i_app         <- mkPlayer("app", i_tb, 4);
    Resolver_ifc#(Ipv4Addr_t, MacAddr_t)     i_app_link    <- mkFunctionResolver(tb_lookup);
    let                                      i_app_udp     <- mkUdpTxWith(tb_code("app_udp"), UdpTxCfg_t { sum: UDP_SUM_APP, bytes: 0, packets: 0 }, ipv4.addr, packet_map(tb_send, i_app));
    let                                      i_app_ipv4    <- mkIpv4TxWith(tb_code("app_ipv4"), ipv4, i_app_link, i_app_udp);
    let                                      i_app_vlan    <- mkVlanTx(5, tb_vid, i_app_ipv4);
    let                                      i_app_eth     <- mkEthTx(tb_mac, i_app_vlan);
    mkSink("app", i_tb, i_tb.go(6), i_tb.go(7), i_app_eth);

    PacketGet_ifc#(n, TestSend_t)            i_plain       <- mkPlayer("plain", i_tb, 8);
    Resolver_ifc#(Ipv4Addr_t, MacAddr_t)     i_plain_link  <- mkStaticResolver('h02aabbccddee);
    let                                      i_plain_udp   <- mkUdpTxWith(tb_code("plain_udp"), UdpTxCfg_t { sum: UDP_SUM_NONE, bytes: 0, packets: 0 }, ipv4.addr, packet_map(tb_send, i_plain));
    let                                      i_plain_ipv4  <- mkIpv4TxWith(tb_code("plain_ipv4"), ipv4, i_plain_link, i_plain_udp);
    let                                      i_plain_eth   <- mkEthTx(tb_mac, i_plain_ipv4);
    mkSink("plain", i_tb, i_tb.go(10), i_tb.go(11), i_plain_eth);
endmodule

module mkTestSend1(Empty);
    TestSend_ifc#(1) i_test <- mkTestSend;
endmodule

module mkTestSend2(Empty);
    TestSend_ifc#(2) i_test <- mkTestSend;
endmodule

module mkTestSend4(Empty);
    TestSend_ifc#(4) i_test <- mkTestSend;
endmodule

module mkTestSend8(Empty);
    TestSend_ifc#(8) i_test <- mkTestSend;
endmodule

module mkTestSend16(Empty);
    TestSend_ifc#(16) i_test <- mkTestSend;
endmodule

module mkTestSend32(Empty);
    TestSend_ifc#(32) i_test <- mkTestSend;
endmodule

module mkTestSend64(Empty);
    TestSend_ifc#(64) i_test <- mkTestSend;
endmodule

endpackage

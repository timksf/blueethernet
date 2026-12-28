package TestWrapped;

import Connectable :: *;
import DefaultValue :: *;
import FIFOF :: *;
import GetPut :: *;
import Vector :: *;
import AXI4_Stream :: *;

import EthernetAxisRx :: *;
import EthernetAxisTx :: *;
import EthernetTypes :: *;
import UDP :: *;

import ArpLayer :: *;
import Ipv4Layer :: *;
import LayerTb :: *;
import NetHeaders :: *;
import PacketRoute :: *;
import PacketStream :: *;
import PacketTb :: *;
import UdpLayer :: *;
import UdpStack :: *;

function AXI4_Stream_Pkg#(8, 1) to_axis(Beat_t#(1) x) = AXI4_Stream_Pkg { data: x.bytes[0], user: pack(x.last && x.bad), keep: 1, dest: 0, id: 0, last: x.last };

module mkToAxis#(Bool go, GetS#(Beat_t#(1)) in)(EthernetStreamSource_ifc);
    AXI4_Stream_Wr#(8, 1) i_axis <- mkAXI4_Stream_Wr(2);

    rule r_beat (go);
        in.deq;
        i_axis.pkg.put(to_axis(in.first));
    endrule

    return i_axis.fab;
endmodule

module mkFromAxis#(EthernetStreamSource_ifc in)(GetS#(Beat_t#(1)));
    AXI4_Stream_Rd#(8, 1) i_axis <- mkAXI4_Stream_Rd(2);
    FIFOF#(Beat_t#(1))    f_beat <- mkFIFOF;

    mkConnection(in, i_axis.fab);

    rule r_beat;
        let x <- i_axis.pkg.get;
        f_beat.enq(Beat_t { bytes: cons(x.data, nil), count: 1, last: x.last, bad: x.user == 1 });
    endrule

    return fifof_gets(f_beat);
endmodule

//gives each frame its metadata, which is empty, with the first beat
module mkFrames#(GetS#(Beat_t#(1)) in)(PacketGet_ifc#(1, NoMeta_t));
    FIFOF#(NoMeta_t)   f_meta  <- mkFIFOF;
    FIFOF#(Beat_t#(1)) f_data  <- mkFIFOF;
    Reg#(Bool)         rg_open <- mkReg(False);

    rule r_first (!rg_open && in.first.count != 0);
        f_meta.enq(0);
        rg_open <= True;
    endrule

    rule r_beat (rg_open);
        in.deq;
        f_data.enq(in.first);
        if(in.first.last) rg_open <= False;
    endrule

    return packet_get(f_meta, f_data);
endmodule

module mkMetaSource#(Get#(m) in)(PacketMeta_ifc#(m)) provisos(Bits#(m, m_w));
    FIFOF#(m) f_meta <- mkFIFOF;

    mkConnection(in, toPut(f_meta));
    return fifof_meta(f_meta);
endmodule

/*
 * The wrapped verilog-ethernet stack and the native one with the same input on a network whose hosts answer ARP, judged
 * by layer_test.py:
 *   native_tx, wrapped_tx   datagrams -> frames
 *   native_rx, wrapped_rx   frames -> datagrams
 */
module mkTestWrapped1(Empty);
    TbClock_ifc                          i_tb     <- mkTbClock;
    Ipv4Settings_t                       ipv4      = tb_ipv4(False);
    Bool                                 ready     = i_tb.cycle > 600;    //the wrapped ARP cache clears itself after reset

    PacketGet_ifc#(1, TestSend_t)        i_send   <- mkPlayer("native_tx", i_tb, 0);
    PacketGet_ifc#(1, NoMeta_t)          i_rx     <- mkPlayer("native_rx", i_tb, 4);
    PacketGet_ifc#(1, TestSend_t)        i_wsend  <- mkPlayer("wrapped_tx", i_tb, 8);
    PacketGet_ifc#(1, NoMeta_t)          i_wrx    <- mkPlayer("wrapped_rx", i_tb, 10);

    //native, received datagrams pass without a store because the wrapped stack has none and marks bad ones too
    UdpStackCfg_t                        cfg       = defaultValue;
    cfg.arp.requests = 4;
    cfg.arp.interval = 1500;
    cfg.arp.hold     = 3000;
    cfg.rx_bytes     = 0;

    UdpStack_ifc#(1, EthUdpMeta_t)       i_native <- mkUdpStack(cfg, UdpStackSettings_t { eth: tb_eth(False, False), ipv4: ipv4, peer: 0 });
    Peers_ifc#(1)                        i_peers  <- mkPeers(i_native.mac_tx);
    PacketGet_ifc#(1, NoMeta_t)          i_wire   <- mkPacketMux(MUX_FAIR, cons(i_rx, cons(i_peers.answers, nil)));

    mkConnection(packet_map(tb_send, i_send), i_native.tx);
    mkConnection(i_wire,                      i_native.mac_rx);
    mkSink("native_tx", i_tb, i_tb.go(2), i_tb.go(3), i_peers.seen);
    mkSink("native_rx", i_tb, i_tb.go(6), i_tb.go(7), i_native.rx);

    //wrapped
    UdpParameters                        params    = defaultValue;
    params.arp_request_retry_count    = 4;
    params.arp_request_retry_interval = 1500;
    params.arp_request_timeout        = 1500;

    let                                  i_udp    <- mkUdpComplete(params);
    let                                  i_eth_rx <- mkEthernetAxisRx;
    let                                  i_eth_tx <- mkEthernetAxisTx;
    GetS#(Beat_t#(1))                    i_wtx_bytes  <- mkFromAxis(i_eth_tx.axis);
    PacketGet_ifc#(1, NoMeta_t)          i_wtx        <- mkFrames(i_wtx_bytes);
    Peers_ifc#(1)                        i_wpeers     <- mkPeers(i_wtx);
    PacketGet_ifc#(1, NoMeta_t)          i_wwire      <- mkPacketMux(MUX_FAIR, cons(i_wrx, cons(i_wpeers.answers, nil)));
    let                                  i_wsend_axis <- mkToAxis(True, i_wsend.data);
    let                                  i_wrx_axis   <- mkToAxis(ready, i_wwire.data);

    mkSink("wrapped_tx", i_tb, i_tb.go(3), i_tb.go(4), i_wpeers.seen);

    mkConnection(i_wsend_axis,         i_udp.udp_tx_payload);
    mkConnection(i_udp.eth_tx,         i_eth_tx.header);
    mkConnection(i_udp.eth_tx_payload, i_eth_tx.payload);
    mkConnection(i_wrx_axis,           i_eth_rx.axis);
    mkConnection(i_eth_rx.header,      i_udp.eth_rx);
    mkConnection(i_eth_rx.payload,     i_udp.eth_rx_payload);

    rule r_configure;
        i_udp.configure(EthernetConfig { local_mac: tb_mac, local_ip: ipv4.addr, gateway_ip: ipv4.gateway, subnet_mask: ipv4.mask }, False);
    endrule

    rule r_header (ready);
        let x = i_wsend.meta.first;
        i_wsend.meta.deq;
        i_udp.udp_tx.put(UdpTxHeader { ip_dscp: ipv4.dscp, ip_ecn: ipv4.ecn, ip_ttl: ipv4.ttl, ip_source_ip: ipv4.addr, ip_dest_ip: x.dst, source_port: x.src_port, dest_port: x.dst_port, length: pack(x.length), checksum: x.sum });
    endrule

    rule r_no_meta;
        i_wwire.meta.deq;
    endrule

    //the IPv4 packets of other protocols are not used, as in mkUdpRgmii
    rule r_drop_ip;
        let x <- i_udp.ip_rx.get;
    endrule

    rule r_ip_idle;
        i_udp.ip_rx_payload.ptready(True);
        i_udp.ip_tx_payload.ptvalid(False);
        i_udp.ip_tx_payload.ptdata(0);
        i_udp.ip_tx_payload.ptlast(False);
        i_udp.ip_tx_payload.ptuser(0);
        i_udp.ip_tx_payload.ptkeep(1);
        i_udp.ip_tx_payload.ptDest(0);
        i_udp.ip_tx_payload.ptid(0);
    endrule

    function UdpMeta_t#(Ipv4Meta_t#(EthMeta_t)) headers(UdpRxHeader x);
        return Layer_t {
            hdr:   UdpHeader_t { src: x.source_port, dst: x.dest_port, length: unpack(x.length), checksum: x.checksum },
            lower: Layer_t {
                hdr:   Ipv4Header_t { version: x.ip_version, ihl: x.ip_ihl, dscp: x.ip_dscp, ecn: x.ip_ecn, length: unpack(x.ip_length), id: x.ip_identification, flags: x.ip_flags, fragment_offset: x.ip_fragment_offset, ttl: x.ip_ttl, protocol: x.ip_protocol, checksum: x.ip_header_checksum, src: x.ip_source_ip, dst: x.ip_dest_ip },
                lower: Layer_t { hdr: EthHeader_t { dst: x.eth_dest_mac, src: x.eth_src_mac, ethertype: x.eth_type }, lower: 0 }
            }
        };
    endfunction

    PacketMeta_ifc#(UdpRxHeader)         i_headers <- mkMetaSource(i_udp.udp_rx);
    GetS#(Beat_t#(1))                    i_bytes   <- mkFromAxis(i_udp.udp_rx_payload);
    PacketGet_ifc#(1, UdpRxHeader)       i_wrx_udp  = interface PacketGet_ifc; interface meta = i_headers; interface data = i_bytes; endinterface;
    mkSink("wrapped_rx", i_tb, i_tb.go(5), i_tb.go(6), packet_map(headers, i_wrx_udp));
endmodule

endpackage

package EthLayer;

import HeaderEngine :: *;
import NetHeaders :: *;
import NetLayer :: *;
import PacketRoute :: *;
import PacketStream :: *;

typedef struct {
    MacAddr_t mac;
    Bool      multicast;      //receive every multicast frame
    Bool      promiscuous;    //receive every frame
} EthSettings_t deriving(Bits, Eq, FShow);

typedef enum {
    ETH_HEADER_CUT,    //the frame ends inside its header
    ETH_ADDRESS        //for somebody else
} EthEvent_t deriving(Bits, Eq, FShow);

/*
 * Ethernet receive: moves the header into the metadata and drops frames for other addresses, broadcast always passes.
 * The frame comes without preamble and FCS, padding stays on it.
 */
module mkEthRxWith#(function Action on_event(EthEvent_t what), EthSettings_t settings, PacketGet_ifc#(n, NoMeta_t) in)(PacketGet_ifc#(n, EthMeta_t));
    function Bool accepts(EthMeta_t x);
        Bool group = lsb(x.hdr.dst[47:40]) == 1;
        return settings.promiscuous || x.hdr.dst == settings.mac || x.hdr.dst == '1 || (group && settings.multicast);
    endfunction

    let i_strip  <- mkHeaderStripWith(on_event(ETH_HEADER_CUT), in);
    let i_filter <- mkPacketFilterWith(on_event(ETH_ADDRESS), accepts, i_strip);
    return i_filter;
endmodule

module mkEthRx#(EthSettings_t settings, PacketGet_ifc#(n, NoMeta_t) in)(PacketGet_ifc#(n, EthMeta_t));
    let i_rx <- mkEthRxWith(no_event, settings, in);
    return i_rx;
endmodule

//Ethernet transmit, short frames are not padded, the MAC does that
module mkEthTx#(MacAddr_t mac, PacketGet_ifc#(n, LinkSend_t#(MacAddr_t)) in)(PacketGet_ifc#(n, NoMeta_t));
    function EthMeta_t header(LinkSend_t#(MacAddr_t) x) = Layer_t { hdr: EthHeader_t { dst: x.dst, src: mac, ethertype: x.ethertype }, lower: 0 };

    let i_insert <- mkHeaderInsert(packet_map(header, in));
    return i_insert;
endmodule

typedef enum {
    VLAN_HEADER_CUT,    //the frame ends inside its tag
    VLAN_OTHER          //without a tag or of another VLAN
} VlanEvent_t deriving(Bits, Eq, FShow);

//VLAN receive: moves the tag into the metadata and drops what does not belong to VLAN vid
module mkVlanRxWith#(function Action on_event(VlanEvent_t what), Bit#(12) vid, PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, Layer_t#(VlanTag_t, m))) provisos(Bits#(m, m_w), LinkMeta#(m, l));
    function Bool accepts(Layer_t#(VlanTag_t, m) x) = link_type(x.lower) == ethertype_vlan && x.hdr.vid == vid;

    let i_strip  <- mkHeaderStripWith(on_event(VLAN_HEADER_CUT), in);
    let i_filter <- mkPacketFilterWith(on_event(VLAN_OTHER), accepts, i_strip);
    return i_filter;
endmodule

module mkVlanRx#(Bit#(12) vid, PacketGet_ifc#(n, m) in)(PacketGet_ifc#(n, Layer_t#(VlanTag_t, m))) provisos(Bits#(m, m_w), LinkMeta#(m, l));
    let i_rx <- mkVlanRxWith(no_event, vid, in);
    return i_rx;
endmodule

//VLAN transmit: puts a tag in front of each packet, pcp is its priority
module mkVlanTx#(Bit#(3) pcp, Bit#(12) vid, PacketGet_ifc#(n, LinkSend_t#(l)) in)(PacketGet_ifc#(n, LinkSend_t#(l))) provisos(Bits#(l, l_w));
    function Layer_t#(VlanTag_t, LinkSend_t#(l)) header(LinkSend_t#(l) x) = Layer_t { hdr: VlanTag_t { pcp: pcp, dei: False, vid: vid, ethertype: x.ethertype }, lower: LinkSend_t { dst: x.dst, ethertype: ethertype_vlan } };

    let i_insert <- mkHeaderInsert(packet_map(header, in));
    return i_insert;
endmodule

endpackage

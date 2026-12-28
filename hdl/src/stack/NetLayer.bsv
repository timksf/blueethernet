package NetLayer;

import FIFOF :: *;
import GetPut :: *;

import NetHeaders :: *;
import PacketStream :: *;

//what the layers ask of each other, l is a link address (MAC), a a network address (IP)

//a packet for the link layer
typedef struct {
    l        dst;
    Bit#(16) ethertype;
} LinkSend_t#(type l) deriving(Bits, Eq, FShow);

//a packet for the network layer
typedef struct {
    a         dst;
    Maybe#(l) link;        //where it goes on the link if that is known, as for a reply, else the resolver finds it
    Bit#(8)   protocol;
    UInt#(16) length;      //bytes in the packet
} NetSend_t#(type a, type l) deriving(Bits, Eq, FShow);

//metadata of a packet received over a link
typeclass LinkMeta#(type m, type l) dependencies(m determines l);
    function Bit#(16) link_type(m meta);    //EtherType of the packet's bytes
    function l        link_src(m meta);
endtypeclass

instance LinkMeta#(Layer_t#(EthHeader_t, l), MacAddr_t);
    function Bit#(16)  link_type(Layer_t#(EthHeader_t, l) x) = x.hdr.ethertype;
    function MacAddr_t link_src(Layer_t#(EthHeader_t, l) x)  = x.hdr.src;
endinstance

instance LinkMeta#(Layer_t#(VlanTag_t, m), l) provisos(LinkMeta#(m, l));
    function Bit#(16) link_type(Layer_t#(VlanTag_t, m) x) = x.hdr.ethertype;
    function l        link_src(Layer_t#(VlanTag_t, m) x)  = link_src(x.lower);
endinstance

//metadata of a packet received over a network
typeclass NetMeta#(type m, type a) dependencies(m determines a);
    function a       net_src(m meta);
    function a       net_dst(m meta);
    function Bit#(8) net_protocol(m meta);    //protocol of the packet's bytes
endtypeclass

instance NetMeta#(Layer_t#(Ipv4Header_t, l), Ipv4Addr_t);
    function Ipv4Addr_t net_src(Layer_t#(Ipv4Header_t, l) x)      = x.hdr.src;
    function Ipv4Addr_t net_dst(Layer_t#(Ipv4Header_t, l) x)      = x.hdr.dst;
    function Bit#(8)    net_protocol(Layer_t#(Ipv4Header_t, l) x) = x.hdr.protocol;
endinstance

//finds the link address of a network address, the answers keep the order of the requests
interface Resolver_ifc#(type a, type l);
    interface Put#(a)         request;
    interface Get#(Maybe#(l)) response;    //Invalid: there is none, the packet is dropped
endinterface

//answers from a function
module mkFunctionResolver#(function Maybe#(l) lookup(a addr))(Resolver_ifc#(a, l)) provisos(Bits#(l, l_w));
    FIFOF#(Maybe#(l)) f_link <- mkFIFOF;

    interface Put request;
        method Action put(a addr);
            f_link.enq(lookup(addr));
        endmethod
    endinterface
    interface response = toGet(f_link);
endmodule

//one peer or one gateway for every address
module mkStaticResolver#(l link)(Resolver_ifc#(a, l)) provisos(Bits#(l, l_w));
    function Maybe#(l) lookup(a addr) = tagged Valid link;

    let i_resolver <- mkFunctionResolver(lookup);
    return i_resolver;
endmodule

//for the on_event argument of a layer when nobody listens
function Action no_event(e what) = noAction;

endpackage

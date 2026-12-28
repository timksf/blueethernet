package NetHeaders;

import PacketStream :: *;

typedef Bit#(48) MacAddr_t;
typedef Bit#(32) Ipv4Addr_t;

//fields in wire order
typedef struct {
    MacAddr_t dst;
    MacAddr_t src;
    Bit#(16)  ethertype;
} EthHeader_t deriving(Bits, Eq, FShow);

//follows an Ethernet header with ethertype_vlan, the EtherType of the payload moves behind the tag
typedef struct {
    Bit#(3)  pcp;
    Bool     dei;
    Bit#(12) vid;
    Bit#(16) ethertype;
} VlanTag_t deriving(Bits, Eq, FShow);

typedef struct {
    Bit#(16)   hw_type;
    Bit#(16)   protocol;
    Bit#(8)    hw_length;
    Bit#(8)    protocol_length;
    Bit#(16)   operation;
    MacAddr_t  sender_mac;
    Ipv4Addr_t sender_ip;
    MacAddr_t  target_mac;
    Ipv4Addr_t target_ip;
} ArpPacket_t deriving(Bits, Eq, FShow);

//without options
typedef struct {
    Bit#(4)    version;
    Bit#(4)    ihl;
    Bit#(6)    dscp;
    Bit#(2)    ecn;
    UInt#(16)  length;             //header and payload
    Bit#(16)   id;
    Bit#(3)    flags;
    Bit#(13)   fragment_offset;
    Bit#(8)    ttl;
    Bit#(8)    protocol;
    Bit#(16)   checksum;
    Ipv4Addr_t src;
    Ipv4Addr_t dst;
} Ipv4Header_t deriving(Bits, Eq, FShow);

//the part every ICMP message has
typedef struct {
    Bit#(8)  icmp_type;
    Bit#(8)  code;
    Bit#(16) checksum;
} IcmpHeader_t deriving(Bits, Eq, FShow);

typedef struct {
    Bit#(16)  src;
    Bit#(16)  dst;
    UInt#(16) length;              //header and payload
    Bit#(16)  checksum;
} UdpHeader_t deriving(Bits, Eq, FShow);

//what the layers of a received packet leave in its metadata, l is anything below IPv4
typedef Layer_t#(EthHeader_t, NoMeta_t) EthMeta_t;
typedef Layer_t#(Ipv4Header_t, l)       Ipv4Meta_t#(type l);
typedef Layer_t#(UdpHeader_t, l)        UdpMeta_t#(type l);

Bit#(16) ethertype_ipv4 = 'h0800;
Bit#(16) ethertype_arp  = 'h0806;
Bit#(16) ethertype_vlan = 'h8100;

Bit#(8)  protocol_icmp  = 1;
Bit#(8)  protocol_udp   = 17;

endpackage

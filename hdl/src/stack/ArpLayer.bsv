package ArpLayer;

import DefaultValue :: *;
import FIFOF :: *;
import GetPut :: *;
import List :: *;

import HeaderEngine :: *;
import NetHeaders :: *;
import NetLayer :: *;
import PacketStream :: *;

typedef struct {
    Integer entries;     //addresses it remembers, all compared at once
    Integer requests;    //sent before the packets that wait are given up
    Integer interval;    //clock cycles to wait after each request
    Integer hold;        //clock cycles after giving up in which packets to the same address are dropped at once
} ArpCfg_t;

//0.1 and 1 second at 125 MHz
instance DefaultValue#(ArpCfg_t);
    defaultValue = ArpCfg_t {
        entries:  4,
        requests: 3,
        interval: 12_500_000,
        hold:     125_000_000
    };
endinstance

typedef enum {
    ARP_ACCEPT,        //not reported
    ARP_HEADER_CUT,    //dropped, shorter than an ARP packet
    ARP_OTHER_TYPE,    //dropped, not ARP by its EtherType
    ARP_BAD,           //dropped, damaged on the way
    ARP_INVALID,       //dropped, not for IPv4 over Ethernet, neither request nor reply or from a group address
    ARP_CONFLICT,      //dropped, another device uses the address of this host
    ARP_NO_ROOM,       //a request is not answered, the replies before it wait for the transmit side
    ARP_TIMEOUT        //nobody answered the requests for an address
} ArpEvent_t deriving(Bits, Eq, FShow);

Bit#(16) arp_request = 1;
Bit#(16) arp_reply   = 2;

typedef struct {
    Ipv4Addr_t addr;
    MacAddr_t  mac;
} ArpEntry_t deriving(Bits, Eq, FShow);

//a packet to send: a reply to mac or a request to everybody
typedef struct {
    Bool       is_reply;
    MacAddr_t  mac;
    Ipv4Addr_t addr;
} ArpSend_t deriving(Bits, Eq, FShow);

typedef enum {
    ARP_IDLE,
    ARP_ASK,
    ARP_WAIT
} ArpState_t deriving(Bits, Eq, FShow);

interface Arp_ifc#(numeric type n);
    interface Resolver_ifc#(Ipv4Addr_t, MacAddr_t)      resolver;
    interface PacketGet_ifc#(n, LinkSend_t#(MacAddr_t)) out;         //requests and replies
    method Action                                       clear;       //forgets all addresses
endinterface

//the MAC address that broadcast and multicast packets go to, Invalid for the address of a single host
function Maybe#(MacAddr_t) ipv4_group_mac(Ipv4Addr_t a);
    if(a == '1)               return tagged Valid '1;
    else if(a[31:28] == 'he)  return tagged Valid ({24'h01005e, 1'b0, a[22:0]});
    else                      return tagged Invalid;
endfunction

/*
 * ARP for one IPv4 address: answers requests for it and finds the MAC addresses of others. It adds a host that talks
 * to this one and updates the hosts it knows from every packet (RFC 826), the oldest entry makes room. An unknown
 * address holds up the resolver for at most requests times interval. Receiving never waits for the transmit side.
 */
module mkArpWith#(function Action on_event(ArpEvent_t what), ArpCfg_t cfg, MacAddr_t mac, Ipv4Addr_t addr, PacketGet_ifc#(n, m) in)(Arp_ifc#(n)) provisos(Bits#(m, m_w), LinkMeta#(m, MacAddr_t));
    if(cfg.entries < 1 || cfg.entries > 256)   error("mkArp: 1 to 256 entries");
    if(cfg.requests < 1 || cfg.requests > 255) error("mkArp: 1 to 255 requests");

    List#(Reg#(Maybe#(ArpEntry_t)))      rg_table  <- replicateM(cfg.entries, mkReg(tagged Invalid));
    Reg#(UInt#(8))                       rg_oldest <- mkReg(0);
    PulseWire                            pw_clear  <- mkPulseWire;

    //receive
    PacketGet_ifc#(n, Layer_t#(ArpPacket_t, m)) i_strip <- mkHeaderStripWith(on_event(ARP_HEADER_CUT), in);
    FIFOF#(ArpPacket_t)                  f_packet  <- mkFIFOF;
    FIFOF#(ArpSend_t)                    f_reply   <- mkGFIFOF(True, False);    //enq unguarded: r_learn checks notFull

    //resolver
    FIFOF#(Ipv4Addr_t)                   f_ask     <- mkFIFOF;
    FIFOF#(Maybe#(MacAddr_t))            f_link    <- mkFIFOF;
    Reg#(ArpState_t)                     rg_state  <- mkReg(ARP_IDLE);
    Reg#(UInt#(8))                       rg_left   <- mkRegU;                   //requests that may follow
    Reg#(UInt#(32))                      rg_timer  <- mkRegU;
    Reg#(UInt#(32))                      rg_hold   <- mkReg(0);
    Reg#(Ipv4Addr_t)                     rg_absent <- mkRegU;                   //the address that did not answer last
    PulseWire                            pw_absent <- mkPulseWire;

    //transmit
    FIFOF#(ArpSend_t)                    f_send    <- mkFIFOF;
    FIFOF#(Beat_t#(n))                   f_empty   <- mkFIFOF;                  //ARP packets are all header

    List#(Maybe#(ArpEntry_t)) entries = map(readReg, rg_table);

    function Bool is_entry(Ipv4Addr_t a, Maybe#(ArpEntry_t) e) = isValid(e) && validValue(e).addr == a;

    //receive stage 1: the packet counts when all of it has arrived
    function ArpEvent_t verdict(Layer_t#(ArpPacket_t, m) x, Bool bad);
        ArpPacket_t p      = x.hdr;
        Bool        format = p.hw_type == 1 && p.protocol == ethertype_ipv4 && p.hw_length == 6 && p.protocol_length == 4;
        Bool        known  = p.operation == arp_request || p.operation == arp_reply;
        Bool        group  = lsb(p.sender_mac[47:40]) == 1;
        if(link_type(x.lower) != ethertype_arp)              return ARP_OTHER_TYPE;
        else if(bad)                                         return ARP_BAD;
        else if(!format || !known || group)                  return ARP_INVALID;
        else if(p.sender_ip == addr && p.sender_mac != mac)  return ARP_CONFLICT;
        else                                                 return ARP_ACCEPT;
    endfunction

    ArpEvent_t result = verdict(i_strip.meta.first, i_strip.data.first.bad);

    rule r_padding (!i_strip.data.first.last);
        i_strip.data.deq;
    endrule

    rule r_accept (i_strip.data.first.last && result == ARP_ACCEPT);
        i_strip.data.deq;
        i_strip.meta.deq;
        f_packet.enq(i_strip.meta.first.hdr);
    endrule

    rule r_reject (i_strip.data.first.last && result != ARP_ACCEPT);
        i_strip.data.deq;
        i_strip.meta.deq;
        on_event(result);
    endrule

    //receive stage 2: remember the sender, answer it. An address probe comes from 0.0.0.0, which is not remembered
    rule r_learn (!pw_clear);
        ArpPacket_t p      = f_packet.first;
        Bool        for_us = p.target_ip == addr;
        Bool        known  = any(is_entry(p.sender_ip), entries);
        Bool        add    = !known && for_us && p.sender_ip != 0;
        f_packet.deq;
        for(Integer i = 0; i < cfg.entries; i = i + 1)
            if(is_entry(p.sender_ip, entries[i]) || (add && rg_oldest == fromInteger(i))) rg_table[i] <= tagged Valid ArpEntry_t { addr: p.sender_ip, mac: p.sender_mac };
        if(add) rg_oldest <= rg_oldest == fromInteger(cfg.entries - 1) ? 0 : rg_oldest + 1;
        if(for_us && p.operation == arp_request) begin
            if(f_reply.notFull) f_reply.enq(ArpSend_t { is_reply: True, mac: p.sender_mac, addr: p.sender_ip });
            else                on_event(ARP_NO_ROOM);
        end
    endrule

    rule r_clear (pw_clear);
        for(Integer i = 0; i < cfg.entries; i = i + 1) rg_table[i] <= tagged Invalid;
        rg_oldest <= 0;
    endrule

    //resolver: the address stays at the head of f_ask until there is an answer, which the table shows when it arrives
    function Maybe#(MacAddr_t) lookup(Ipv4Addr_t a);
        MacAddr_t found = 0;
        for(Integer i = 0; i < cfg.entries; i = i + 1) found = found | (is_entry(a, entries[i]) ? validValue(entries[i]).mac : 0);
        return any(is_entry(a), entries) ? tagged Valid found : ipv4_group_mac(a);
    endfunction

    Maybe#(MacAddr_t) link    = lookup(f_ask.first);
    Bool              unknown = !isValid(link);
    Bool              refuse  = f_ask.first == 0 || (rg_hold != 0 && rg_absent == f_ask.first);
    Bool              expired = rg_state == ARP_WAIT && rg_timer == 0;

    rule r_known (!unknown);
        f_ask.deq;
        f_link.enq(link);
        rg_state <= ARP_IDLE;
    endrule

    rule r_refuse (unknown && rg_state == ARP_IDLE && refuse);
        f_ask.deq;
        f_link.enq(tagged Invalid);
    endrule

    rule r_start (unknown && rg_state == ARP_IDLE && !refuse);
        rg_left  <= fromInteger(cfg.requests);
        rg_state <= ARP_ASK;
    endrule

    rule r_request (unknown && rg_state == ARP_ASK);
        f_send.enq(ArpSend_t { is_reply: False, mac: 0, addr: f_ask.first });
        f_empty.enq(empty_beat);
        rg_left  <= rg_left - 1;
        rg_timer <= fromInteger(cfg.interval);
        rg_state <= ARP_WAIT;
    endrule

    rule r_wait (unknown && rg_state == ARP_WAIT && !expired);
        rg_timer <= rg_timer - 1;
    endrule

    rule r_again (unknown && expired && rg_left != 0);
        rg_state <= ARP_ASK;
    endrule

    rule r_give_up (unknown && expired && rg_left == 0);
        f_ask.deq;
        f_link.enq(tagged Invalid);
        on_event(ARP_TIMEOUT);
        rg_absent <= f_ask.first;
        pw_absent.send;
        rg_state  <= ARP_IDLE;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_hold;
        if(pw_absent)         rg_hold <= fromInteger(cfg.hold);
        else if(pw_clear)     rg_hold <= 0;
        else if(rg_hold != 0) rg_hold <= rg_hold - 1;
    endrule

    //transmit
    (* descending_urgency = "r_request, r_reply" *)
    rule r_reply;
        f_reply.deq;
        f_send.enq(f_reply.first);
        f_empty.enq(empty_beat);
    endrule

    function Layer_t#(ArpPacket_t, LinkSend_t#(MacAddr_t)) layer(ArpSend_t x);
        return Layer_t {
            hdr: ArpPacket_t {
                hw_type:         1,
                protocol:        ethertype_ipv4,
                hw_length:       6,
                protocol_length: 4,
                operation:       x.is_reply ? arp_reply : arp_request,
                sender_mac:      mac,
                sender_ip:       addr,
                target_mac:      x.mac,
                target_ip:       x.addr
            },
            lower: LinkSend_t { dst: x.is_reply ? x.mac : '1, ethertype: ethertype_arp }
        };
    endfunction

    let i_insert <- mkHeaderInsert(packet_map(layer, packet_get(f_send, f_empty)));

    interface Resolver_ifc resolver;
        interface request  = toPut(f_ask);
        interface response = toGet(f_link);
    endinterface
    interface out = i_insert;
    method Action clear;
        pw_clear.send;
    endmethod
endmodule

module mkArp#(ArpCfg_t cfg, MacAddr_t mac, Ipv4Addr_t addr, PacketGet_ifc#(n, m) in)(Arp_ifc#(n)) provisos(Bits#(m, m_w), LinkMeta#(m, MacAddr_t));
    let i_arp <- mkArpWith(no_event, cfg, mac, addr, in);
    return i_arp;
endmodule

endpackage

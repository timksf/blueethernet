Ethernet UDP/IPv4/ARP and RGMII MAC configuration and status

| Block Address | Prefix | Name | Description |
| --- | --- | --- | --- |
| 0x40:0x5f | MDIO | MDIO | Clause 22 MDIO master and PHY reset |

| Address | Register | Register Description | Field | Bits | Access | Reset | Field Description |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 0x00 | VERSION | Register map version | VERSION | [31:00] | RC | 0x10000 | Version 1.0. |
| 0x04 | CONTROL | MAC controls, disable and drain traffic before changing configuration | TX_ENABLE | [00:00] | RW | 0x0 | Enable the MAC transmitter. |
|  |  |  | RX_ENABLE | [01:01] | RW | 0x0 | Enable the MAC receiver. |
|  |  |  | IFG | [15:08] | RW | 0xc | Gap in byte times, standard Ethernet uses 12. |
| 0x08 | MAC_LOW | Local MAC bits 31:0 | VALUE | [31:00] | RW | 0x0 | Numeric network-order value. |
| 0x0c | MAC_HIGH | Local MAC bits 47:32 | VALUE | [15:00] | RW | 0x0 | Numeric network-order value. |
| 0x10 | LOCAL_IP | Local IPv4 address | VALUE | [31:00] | RW | 0x0 | Numeric network-order value. |
| 0x14 | GATEWAY_IP | IPv4 gateway | VALUE | [31:00] | RW | 0x0 | Numeric network-order value. |
| 0x18 | SUBNET_MASK | IPv4 subnet mask | VALUE | [31:00] | RW | 0x0 | Numeric network-order value. |
| 0x1c | PEER_IP | Transmit destination IPv4 address | VALUE | [31:00] | RW | 0x0 | Numeric network-order value. |
| 0x20 | UDP_PORTS | Transmit UDP source and destination ports | SOURCE | [15:00] | RW | 0x0 | UDP source port. |
|  |  |  | DEST | [31:16] | RW | 0x0 | UDP destination port. |
| 0x24 | IP_OPTIONS | Transmit IPv4 options | TTL | [07:00] | RW | 0x40 | IPv4 TTL. |
|  |  |  | DSCP | [13:08] | RW | 0x0 | IPv4 differentiated services. |
|  |  |  | ECN | [15:14] | RW | 0x0 | IPv4 explicit congestion notification. |
| 0x28 | ARP_CLEAR | Any successful write pulses ARP cache clear for one logic-clock cycle | COMMAND | [31:00] | WO | 0x0 | Write any value to clear the ARP cache. |
| 0x2c | STATUS | Live MAC speed and protocol busy flags | SPEED | [01:00] | RO | 0x0 | 0: 10M, 1: 100M, 2: 1G. Clock detection, not PHY link status. |
|  |  |  | IP_RX_BUSY | [08:08] | RO | 0x0 | IPv4 receiver busy. |
|  |  |  | IP_TX_BUSY | [09:09] | RO | 0x0 | IPv4 transmitter busy. |
|  |  |  | UDP_RX_BUSY | [10:10] | RO | 0x0 | UDP receiver busy. |
|  |  |  | UDP_TX_BUSY | [11:11] | RO | 0x0 | UDP transmitter busy. |
| 0x30 | PROTOCOL_EVENTS | Sticky events, write one to clear each bit | IP_RX_ERROR_HEADER_EARLY_TERMINATION | [00:00] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | IP_RX_ERROR_PAYLOAD_EARLY_TERMINATION | [01:01] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | IP_RX_ERROR_INVALID_HEADER | [02:02] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | IP_RX_ERROR_INVALID_CHECKSUM | [03:03] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | IP_TX_ERROR_PAYLOAD_EARLY_TERMINATION | [04:04] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | IP_TX_ERROR_ARP_FAILED | [05:05] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | UDP_RX_ERROR_HEADER_EARLY_TERMINATION | [06:06] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | UDP_RX_ERROR_PAYLOAD_EARLY_TERMINATION | [07:07] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | UDP_TX_ERROR_PAYLOAD_EARLY_TERMINATION | [08:08] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | ETH_HEADER_EARLY_TERMINATION | [09:09] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
| 0x34 | MAC_EVENTS | Sticky events, write one to clear each bit | TX_ERROR_UNDERFLOW | [00:00] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | TX_FIFO_OVERFLOW | [01:01] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | TX_FIFO_BAD_FRAME | [02:02] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | TX_FIFO_GOOD_FRAME | [03:03] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | RX_ERROR_BAD_FRAME | [04:04] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | RX_ERROR_BAD_FCS | [05:05] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | RX_FIFO_OVERFLOW | [06:06] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | RX_FIFO_BAD_FRAME | [07:07] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
|  |  |  | RX_FIFO_GOOD_FRAME | [08:08] | W1C | 0x0 | Hardware event wins over a simultaneous software clear. |
| 0x40 | MDIO_ADDRESS | Clause 22 PHY and register addresses | REG | [04:00] | RW | 0x0 | PHY register address, 0 to 31. |
|  |  |  | PHY | [12:08] | RW | 0x0 | MDIO PHY address, 0 to 31. |
| 0x44 | MDIO_WRITE_DATA | Data for the next write | DATA | [15:00] | RW | 0x0 | Latched when COMMAND is accepted. |
| 0x48 | MDIO_COMMAND | Full-word write READ=1 or WRITE=2, busy and invalid commands return SLVERR | OP | [01:00] | WO | 0x0 | Full-word writes only (strobes 0xF). Write exactly 1 for READ or 2 for WRITE. |
| 0x4c | MDIO_STATUS | Busy and sticky completion/error flags | BUSY | [00:00] | RO | 0x0 | A frame or its completion is outstanding. |
|  |  |  | DONE | [01:01] | W1C | 0x0 | Read or write completed, write one to clear. |
|  |  |  | NO_ACK | [02:02] | W1C | 0x0 | PHY did not drive turnaround low on a read, write one to clear. |
| 0x50 | MDIO_READ_DATA | Most recent read result | DATA | [15:00] | RO | 0x0 | Valid after a read completes with NO_ACK clear. Writes retain the last read result. |
| 0x54 | MDIO_DIVIDER | Logic clock cycles per MDC half-period | CYCLES | [15:00] | RW | 0x40 | Values below four use four. Latched when COMMAND is accepted. |
| 0x58 | MDIO_PHY_RESET | Manual active-low PHY reset | RELEASE | [00:00] | RW | 0x0 | Zero holds the PHY in reset. Software supplies reset and settling delays. |

UdpTraffic UDP packet generator and receive counters for throughput tests

| Address | Register | Register Description | Field | Bits | Access | Reset | Field Description |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 0x00 | VERSION | Register map version | VERSION | [31:00] | RC | 0x10000 | Version 1.0. |
| 0x04 | TX_START | Any write starts the generator and clears the TX counters | COMMAND | [31:00] | WO | 0x0 | Write any value. |
| 0x08 | TX_STOP | Any write stops the generator after the current packet | COMMAND | [31:00] | WO | 0x0 | Write any value. |
| 0x0c | RX_CLEAR | Any write clears the RX counters | COMMAND | [31:00] | WO | 0x0 | Write any value. |
| 0x10 | TX_LENGTH | Generated UDP payload length | BYTES | [15:00] | RW | 0x5c0 | 1 to 1472 for a 1500-byte MTU, 0 sends nothing. Latched per packet. |
| 0x14 | TX_COUNT | Packets per generator run | PACKETS | [31:00] | RW | 0x0 | 0 runs until TX_STOP. |
| 0x18 | TX_GAP | Idle cycles after each generated packet | CYCLES | [15:00] | RW | 0x0 | Logic-clock cycles, limits the generated rate. |
| 0x1c | CONTROL | Receive handling | ECHO | [00:00] | RW | 0x0 | Send each accepted packet back to the endpoint's PEER_IP and ports. Keep the generator stopped. |
| 0x20 | RX_PORT | Receive destination port filter | PORT | [15:00] | RW | 0x0 | Only packets to this UDP port are counted, 0 accepts every port. |
| 0x24 | STATUS | Generator state | TX_BUSY | [00:00] | RO | 0x0 | The generator is running. |
| 0x28 | TX_PACKETS | Packets generated in this run | VALUE | [31:00] | RO | 0x0 | Updated when a packet's last byte is accepted. |
| 0x2c | TX_CYCLES | Logic-clock cycles from TX_START to the last accepted byte | VALUE | [31:00] | RO | 0x0 | Payload rate = TX_PACKETS * TX_LENGTH * 8 * f_clk / TX_CYCLES. Wraps after 2^32 cycles. |
| 0x30 | RX_PACKETS | Accepted packets | VALUE | [31:00] | RO | 0x0 | Packets passing the RX_PORT filter. |
| 0x34 | RX_BYTES | Accepted payload bytes | VALUE | [31:00] | RO | 0x0 | Wraps after 2^32 bytes. |
| 0x38 | RX_CYCLES | Logic-clock cycles from the first to the latest accepted packet end | VALUE | [31:00] | RO | 0x0 | Measured from the first payload byte after RX_CLEAR. Wraps after 2^32 cycles. |
| 0x3c | RX_SEQ_ERRORS | Sequence discontinuities | VALUE | [31:00] | RO | 0x0 | Packets whose sequence number is not the previous one plus one. |
| 0x40 | RX_BAD_FRAMES | Packets ending with an error flag | VALUE | [31:00] | RO | 0x0 | Last payload byte had user[0] set. |
| 0x44 | RX_IGNORED | Packets rejected by the RX_PORT filter | VALUE | [31:00] | RO | 0x0 | Their payload is drained. |


# blueethernet

Bluespec bindings over Alex Forencich's [verilog-ethernet](https://github.com/alexforencich/verilog-ethernet),
which does all MAC, IPv4, ARP and UDP work. The RTL is bound through BVI in `hdl/src/wrap` and used unmodified
apart from the replacements in `hdl/rtl`. The register blocks, MDIO master and traffic generator in `hdl/src` are
native Bluespec.

| Package | Constructor | Function |
| --- | --- | --- |
| `RgmiiMac` | `mkRgmiiMac` | `eth_mac_1g_rgmii_fifo`, 10/100/1000 RGMII MAC with frame FIFOs to the logic clock |
| `Rgmii100Mac` | `mkRgmii100Mac` | 100 Mb/s RGMII MAC on a 25 MHz TX clock, `Put`/`Get` of frame bytes |
| `UDP` | `mkUdpComplete` | `udp_complete`, UDP, IPv4 and ARP with the raw IPv4 path |
| `EthernetAxisRx`, `EthernetAxisTx` | `mkEthernetAxisRx`, `mkEthernetAxisTx` | Ethernet header split and merge |
| `UdpRgmii` | `mkUdpRgmii` | MAC, Ethernet header handling and UDP stack in one module |
| `UdpRgmiiCsr` | `mkUdpRgmiiCsr`, `mkUdpRgmiiAxiLite` | UDP endpoint with one [BlueCSR](https://github.com/timksf/bluecsr) map including MDIO, [register table](docs/registers.md) |
| `Mdio`, `MdioCsr` | `mkMdioMaster`, `mdio_csrs`, `mkMdioAxiLite` | Clause 22 MDIO master, alone or as a register block |
| `UdpTraffic` | `mkUdpTraffic`, `mkUdpTrafficAxiLite` | Packet generator and receive counters for throughput tests |

`hdl/src/stack` holds a native protocol stack for datapaths of 1 to 64 bytes: packet blocks (header insert and strip,
routing, stores, trim, checksums), the Ethernet, VLAN, ARP, IPv4, ICMP and UDP layers on top, and `mkUdpStack`, a ready
made UDP endpoint with ARP and ping. All of it is simulated only and `mkUdpRgmii` does not use it yet, see
[the design](docs/native-stack.md).

- Payloads are byte streams on BlueAXI `AXI4_Stream_Rd_Fab#(8, 1)` and `AXI4_Stream_Wr_Fab#(8, 1)`, `last` ends
  a frame and `user[0]` marks a bad one, headers are typed `Get`/`Put`
- Resets are active-low BSV resets, the wrappers invert them for the RTL
- The 1G MAC takes `gtx_clk` at 125 MHz, `gtx_clk90` for the shifted TXC and the PHY's RX clock, the 100 Mb/s MAC
  takes a 25 MHz `tx_clk`, its 90 degree copy and the RX clock
- `target` selects the I/O primitives, `XILINX`, `LATTICE` for ECP5 or `GENERIC` for simulation
- Board pins, PHY bring-up and timing constraints stay in the project

## Replaced RTL

| File | Change |
| --- | --- |
| `udp_checksum_gen.v` | Counts the header still being written as occupied, upstream could accept a header into the last FIFO slot and lose it |
| `eth_mac_1g_rgmii_fifo.v` | Two-stage synchronizers for the enables and IFG into the MAC clocks |
| `iddr.v`, `oddr.v` | ECP5 branch with `IDDRX1F` and `ODDRX1F` |
| `eth_mac_rgmii100*.v`, `rgmii100_phy_if.v` | `eth_mac_1g` in MII mode behind an RGMII interface, new |

## Use

Include `BlueEthernet.mk` in a BSVTools project and `import BlueEthernet :: *;`. It adds the sources, BlueAXI,
BlueCSR and the RTL, preferring the project's `libraries/` copies.

```sh
git submodule update --init --recursive
nix develop ./nix
make -C hdl test -j3    # Bluesim and Icarus Verilog, including RGMII loopbacks of both MACs
make -C hdl csr_docs    # regenerate docs/registers.md
```

MIT licensed, as is verilog-ethernet.

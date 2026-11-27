// SPDX-License-Identifier: MIT

package DocEthernet;

import BlueCSRCore   :: *;
import BlueCSRExport :: *;
import AXI4_Stream   :: *;

import BlueEthernet :: *;

module [BlueCSRCtx_t#(32, 32)] doc_ethernet_csrs(Empty);
    EthernetRegs_ifc i_regs <- ethernet_csrs;

    //idle MDIO line and status, only the map matters
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_inputs;
        i_regs.mdio.mdio_i(1);
        i_regs.observe(unpack(0), unpack(0), False);
    endrule
endmodule

module [BlueCSRCtx_t#(32, 32)] doc_traffic_csrs(Empty);
    UdpTrafficPorts_ifc i_ports <- udp_traffic_csrs;

    //idle streams
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_streams;
        i_ports.tx_payload.ptready(False);
        i_ports.rx_payload.ptvalid(False);
        i_ports.rx_payload.ptdata(0);
        i_ports.rx_payload.ptuser(0);
        i_ports.rx_payload.ptkeep(1);
        i_ports.rx_payload.ptDest(0);
        i_ports.rx_payload.ptid(0);
        i_ports.rx_payload.ptlast(False);
    endrule
endmodule

(* synthesize *)
module [Module] mkDocEthernet(Empty);
    RegMapDoc_t#(32) doc_eth     <- doc_blue_csr_markdown(doc_ethernet_csrs);
    RegMapDoc_t#(32) doc_traffic <- doc_blue_csr_markdown(doc_traffic_csrs);

    rule r_write;
        File fh <- $fopen("registers.md", "w");
        $fwrite(fh, "%s\n%s\n", doc_eth.reg_defs, doc_traffic.reg_defs);
        $fclose(fh);
        $display("registers.md written");
        $finish(0);
    endrule
endmodule

endpackage

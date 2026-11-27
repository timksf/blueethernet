// SPDX-License-Identifier: MIT

package TestRgmii100Mac;

import BuildVector :: *;
import GetPut      :: *;
import StmtFSM     :: *;
import Vector      :: *;

import Rgmii100Mac :: *;

typedef 4 Frames;

//good frame lengths without FCS, from the minimum to a full 1500-byte payload
Vector#(Frames, UInt#(16)) frame_len = vec(60, 61, 333, 1514);

function Bit#(8) frame_byte(UInt#(8) frame, UInt#(16) idx) = truncate(pack(idx)) ^ (pack(frame) << 5) ^ 'h5a;

/*
 * mkRgmii100Mac in loopback, RXD and RX_CTL take TXD and TX_CTL, and the RX clock is the 90 degree TX clock as a
 * PHY loopback would return it. The logic clock is independent of the MAC clocks. A frame marked bad between the
 * good ones must be dropped by the transmit FIFO and never reach the receiver. The receiver applies backpressure.
 */
(* synthesize *)
module mkTestRgmii100Mac#(Clock tx_clk, Clock tx_clk90)(Empty);
    let params = Rgmii100MacParameters_t { target: "GENERIC", tx_fifo_depth: 4096, rx_fifo_depth: 4096 };
    Rgmii100Mac_ifc i_mac <- mkRgmii100Mac(params, tx_clk, tx_clk90, tx_clk90);

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_loopback;
        i_mac.pins.rx(i_mac.pins.txd, i_mac.pins.tx_ctl);
    endrule

    Reg#(UInt#(8))  rg_tx_frame  <- mkReg(0);
    Reg#(UInt#(16)) rg_tx_idx    <- mkReg(0);
    Reg#(UInt#(8))  rg_rx_frame  <- mkReg(0);
    Reg#(UInt#(16)) rg_rx_idx    <- mkReg(0);
    Reg#(UInt#(8))  rg_stall     <- mkReg(0);
    Reg#(UInt#(32)) rg_cycles    <- mkReg(0);

    Reg#(UInt#(8))  rg_tx_good   <- mkReg(0);
    Reg#(UInt#(8))  rg_tx_bad    <- mkReg(0);
    Reg#(UInt#(8))  rg_rx_good   <- mkReg(0);
    Reg#(UInt#(8))  rg_rx_errors <- mkReg(0);

    rule r_cycles;
        rg_cycles <= rg_cycles + 1;
        if(rg_cycles == 2000000) begin
            $display("FAIL: timeout, %0d frames received", rg_rx_frame);
            $finish(1);
        end
    endrule

    rule r_events;
        let e = i_mac.events;
        if(e.tx_fifo_good_frame) rg_tx_good <= rg_tx_good + 1;
        if(e.tx_fifo_bad_frame)  rg_tx_bad  <= rg_tx_bad + 1;
        if(e.rx_fifo_good_frame) rg_rx_good <= rg_rx_good + 1;
        if(e.rx_error_bad_frame || e.rx_error_bad_fcs || e.rx_fifo_overflow || e.rx_fifo_bad_frame || e.tx_fifo_overflow)
            rg_rx_errors <= rg_rx_errors + 1;
    endrule

    //frame index 1 is the bad frame, its 80 bytes end with bad set
    function UInt#(16) tx_len(UInt#(8) f) = f == 1 ? 80 : frame_len[f > 1 ? f - 1 : 0];

    rule r_tx (rg_tx_frame <= fromInteger(valueOf(Frames)) && rg_cycles > 200);
        Bool last = rg_tx_idx == tx_len(rg_tx_frame) - 1;
        i_mac.tx.put(MacBeat_t { data: frame_byte(rg_tx_frame, rg_tx_idx), last: last, bad: last && rg_tx_frame == 1 });
        rg_tx_idx <= last ? 0 : rg_tx_idx + 1;
        if(last) rg_tx_frame <= rg_tx_frame + 1;
    endrule

    //received frame k is transmitted frame k for k = 0 and k + 1 after the bad frame
    rule r_stall;
        rg_stall <= rg_stall == 2 ? 0 : rg_stall + 1;
    endrule

    rule r_rx (rg_stall == 0 && rg_rx_frame < fromInteger(valueOf(Frames)));
        let beat <- i_mac.rx.get;
        UInt#(8)  tx_frame = rg_rx_frame == 0 ? 0 : rg_rx_frame + 1;
        UInt#(16) len      = frame_len[rg_rx_frame];
        Bool      last     = rg_rx_idx == len - 1;
        if(beat.data != frame_byte(tx_frame, rg_rx_idx) || beat.last != last || beat.bad) begin
            $display("FAIL: frame %0d byte %0d got %h last %b bad %b, expected %h last %b", rg_rx_frame, rg_rx_idx,
                beat.data, beat.last, beat.bad, frame_byte(tx_frame, rg_rx_idx), last);
            $finish(1);
        end
        rg_rx_idx <= last ? 0 : rg_rx_idx + 1;
        if(last) rg_rx_frame <= rg_rx_frame + 1;
    endrule

    Stmt s_check = seq
        await(rg_rx_frame == fromInteger(valueOf(Frames)));
        delay(1000);
        if(rg_tx_good != 4 || rg_tx_bad != 1 || rg_rx_good != 4 || rg_rx_errors != 0) seq
            $display("FAIL: events tx good %0d bad %0d, rx good %0d, errors %0d", rg_tx_good, rg_tx_bad, rg_rx_good,
                rg_rx_errors);
            $finish(1);
        endseq
        $display("PASS: Rgmii100Mac loopback, 60 to 1514 byte frames, bad frame dropped, receive backpressure");
        $finish(0);
    endseq;
    mkAutoFSM(s_check);
endmodule

endpackage

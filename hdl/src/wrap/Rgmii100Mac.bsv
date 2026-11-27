package Rgmii100Mac;

import Clocks      :: *;
import FIFOF       :: *;
import GetPut      :: *;
import EthernetBVI :: *;

//one frame byte, bad marks the last byte of a frame the MAC or its FIFO rejected
typedef struct {
    Bit#(8) data;
    Bool    last;
    Bool    bad;
} MacBeat_t deriving(Bits, Eq, FShow);

typedef struct {
    String  target;
    Integer tx_fifo_depth;
    Integer rx_fifo_depth;
} Rgmii100MacParameters_t;

//event pulses in the logic clock domain
typedef struct {
    Bool tx_fifo_overflow;
    Bool tx_fifo_bad_frame;
    Bool tx_fifo_good_frame;
    Bool rx_error_bad_frame;
    Bool rx_error_bad_fcs;
    Bool rx_fifo_overflow;
    Bool rx_fifo_bad_frame;
    Bool rx_fifo_good_frame;
} Rgmii100MacEvents_t deriving(Bits, Eq, FShow);

interface Rgmii100Pins_ifc;
    (* always_ready, always_enabled *)
    method Action  rx(Bit#(4) rxd, Bit#(1) rx_ctl);
    (* always_ready *)
    method Bit#(1) txc;
    (* always_ready *)
    method Bit#(4) txd;
    (* always_ready *)
    method Bit#(1) tx_ctl;
endinterface

interface Rgmii100Mac_ifc;
    interface Put#(MacBeat_t)  tx;
    interface Get#(MacBeat_t)  rx;
    interface Rgmii100Pins_ifc pins;
    method Rgmii100MacEvents_t events;
endinterface

interface RawRgmii100Mac_ifc;
    interface RawStreamSink_ifc   tx;
    interface RawStreamSource_ifc rx;
    method Bool    tx_fifo_overflow;
    method Bool    tx_fifo_bad_frame;
    method Bool    tx_fifo_good_frame;
    method Bool    rx_error_bad_frame;
    method Bool    rx_error_bad_fcs;
    method Bool    rx_fifo_overflow;
    method Bool    rx_fifo_bad_frame;
    method Bool    rx_fifo_good_frame;
    method Action  rx_data(Bit#(4) rxd, Bit#(1) rx_ctl);
    method Bit#(1) txc;
    method Bit#(4) tx_data;
    method Bit#(1) tx_ctl;
endinterface

import "BVI" eth_mac_rgmii100_fifo =
module vMkRgmii100Mac#(
    Reset                   rst_high,
    Rgmii100MacParameters_t params,
    Clock                   tx_clk,
    Clock                   tx_clk90,
    Clock                   rgmii_rx_clk
)(RawRgmii100Mac_ifc);

    default_clock clk(logic_clk);
    //method resets stay in the enclosing BSV domain, the RTL resets are active high
    default_reset rst_bsv();
    input_reset logic_reset(logic_rst) clocked_by(clk) = rst_high;
    input_reset mac_reset(rst)         clocked_by(clk) = rst_high;
    input_clock tx_clock(rgmii_tx_clk_in)              = tx_clk;
    input_clock tx_clock90(rgmii_tx_clk90_in)          = tx_clk90;
    input_clock rx_clock(rgmii_rx_clk)                 = rgmii_rx_clk;

    parameter TARGET            = params.target;
    parameter IODDR_STYLE       = "IODDR";
    parameter CLOCK_INPUT_STYLE = "BUFG";
    parameter TX_FIFO_DEPTH     = params.tx_fifo_depth;
    parameter RX_FIFO_DEPTH     = params.rx_fifo_depth;
    parameter AXIS_DATA_WIDTH   = 8;
    parameter AXIS_KEEP_ENABLE  = 0;

    port tx_axis_tkeep = Bit#(1)'(1);
    port cfg_ifg       = Bit#(8)'(12);
    port cfg_tx_enable = Bit#(1)'(1);
    port cfg_rx_enable = Bit#(1)'(1);

    interface RawStreamSink_ifc tx;
        method ptvalid(tx_axis_tvalid) enable((*inhigh*) EN_tx_valid);
        method ptdata (tx_axis_tdata)  enable((*inhigh*) EN_tx_data);
        method ptlast (tx_axis_tlast)  enable((*inhigh*) EN_tx_last);
        method ptuser (tx_axis_tuser)  enable((*inhigh*) EN_tx_user);
        method tx_axis_tready tready;
    endinterface
    interface RawStreamSource_ifc rx;
        method rx_axis_tvalid tvalid;
        method rx_axis_tdata  tdata;
        method rx_axis_tlast  tlast;
        method rx_axis_tuser  tuser;
        method ptready(rx_axis_tready) enable((*inhigh*) EN_rx_ready);
    endinterface
    method tx_fifo_overflow   tx_fifo_overflow;
    method tx_fifo_bad_frame  tx_fifo_bad_frame;
    method tx_fifo_good_frame tx_fifo_good_frame;
    method rx_error_bad_frame rx_error_bad_frame;
    method rx_error_bad_fcs   rx_error_bad_fcs;
    method rx_fifo_overflow   rx_fifo_overflow;
    method rx_fifo_bad_frame  rx_fifo_bad_frame;
    method rx_fifo_good_frame rx_fifo_good_frame;
    method rx_data(rgmii_rxd, rgmii_rx_ctl) enable((*inhigh*) EN_RX_DATA) clocked_by(rx_clock) reset_by(no_reset);
    method rgmii_tx_clk txc     clocked_by(no_clock) reset_by(no_reset);
    method rgmii_txd    tx_data clocked_by(no_clock) reset_by(no_reset);
    method rgmii_tx_ctl tx_ctl  clocked_by(no_clock) reset_by(no_reset);

    schedule (
        tx.tready, rx.tvalid, rx.tdata, rx.tlast, rx.tuser, tx_fifo_overflow, tx_fifo_bad_frame, tx_fifo_good_frame,
        rx_error_bad_frame, rx_error_bad_fcs, rx_fifo_overflow, rx_fifo_bad_frame, rx_fifo_good_frame, txc, tx_data, tx_ctl
    ) CF (
        tx.tready, rx.tvalid, rx.tdata, rx.tlast, rx.tuser, tx_fifo_overflow, tx_fifo_bad_frame, tx_fifo_good_frame,
        rx_error_bad_frame, rx_error_bad_fcs, rx_fifo_overflow, rx_fifo_bad_frame, rx_fifo_good_frame, txc, tx_data, tx_ctl
    );
    schedule (
        tx.ptvalid, tx.ptdata, tx.ptlast, tx.ptuser, rx.ptready
    ) CF (
        tx.tready, rx.tvalid, rx.tdata, rx.tlast, rx.tuser, tx_fifo_overflow, tx_fifo_bad_frame, tx_fifo_good_frame,
        rx_error_bad_frame, rx_error_bad_fcs, rx_fifo_overflow, rx_fifo_bad_frame, rx_fifo_good_frame, txc, tx_data, tx_ctl
    );
    schedule tx.ptvalid C  tx.ptvalid;
    schedule tx.ptvalid CF (tx.ptdata, tx.ptlast, tx.ptuser, rx.ptready);
    schedule tx.ptdata  C  tx.ptdata;
    schedule tx.ptdata  CF (tx.ptlast, tx.ptuser, rx.ptready);
    schedule tx.ptlast  C  tx.ptlast;
    schedule tx.ptlast  CF (tx.ptuser, rx.ptready);
    schedule tx.ptuser  C  tx.ptuser;
    schedule tx.ptuser  CF rx.ptready;
    schedule rx.ptready C  rx.ptready;
    schedule rx_data    C  rx_data;
endmodule

/*
 * RGMII MAC for 100 Mb/s (eth_mac_rgmii100_fifo): eth_mac_1g in MII mode on the 25 MHz RX clock and the
 * 25 MHz tx_clk, TXC from tx_clk90 (the same clock shifted by 90 degrees), with asynchronous frame FIFOs to the current clock. The receive FIFO drops bad frames, so every
 * frame on rx is complete and has a valid FCS. Bytes cross the boundary through two-entry FIFOs.
 */
module mkRgmii100Mac#(
    Rgmii100MacParameters_t params,
    Clock                   tx_clk,
    Clock                   tx_clk90,
    Clock                   rgmii_rx_clk
)(Rgmii100Mac_ifc);
    Reset              rst_n <- exposeCurrentReset;
    Reset              rst   <- mkResetInverter(rst_n);
    RawRgmii100Mac_ifc i_raw <- vMkRgmii100Mac(rst, params, tx_clk, tx_clk90, rgmii_rx_clk);

    FIFOF#(MacBeat_t) f_rx <- mkUGFIFOF;
    FIFOF#(MacBeat_t) f_tx <- mkUGFIFOF;

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_rx;
        i_raw.rx.ptready(f_rx.notFull);
        if(i_raw.rx.tvalid && f_rx.notFull)
            f_rx.enq(MacBeat_t { data: i_raw.rx.tdata, last: i_raw.rx.tlast, bad: i_raw.rx.tuser == 1 });
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_tx;
        let beat = f_tx.first;
        i_raw.tx.ptvalid(f_tx.notEmpty);
        i_raw.tx.ptdata(beat.data);
        i_raw.tx.ptlast(beat.last);
        i_raw.tx.ptuser(pack(beat.bad));
        if(f_tx.notEmpty && i_raw.tx.tready) f_tx.deq;
    endrule

    interface Put tx;
        method Action put(MacBeat_t beat) if(f_tx.notFull);
            f_tx.enq(beat);
        endmethod
    endinterface

    interface Get rx;
        method ActionValue#(MacBeat_t) get if(f_rx.notEmpty);
            f_rx.deq;
            return f_rx.first;
        endmethod
    endinterface

    interface Rgmii100Pins_ifc pins;
        method rx     = i_raw.rx_data;
        method txc    = i_raw.txc;
        method txd    = i_raw.tx_data;
        method tx_ctl = i_raw.tx_ctl;
    endinterface

    method Rgmii100MacEvents_t events = Rgmii100MacEvents_t {
        tx_fifo_overflow:   i_raw.tx_fifo_overflow,
        tx_fifo_bad_frame:  i_raw.tx_fifo_bad_frame,
        tx_fifo_good_frame: i_raw.tx_fifo_good_frame,
        rx_error_bad_frame: i_raw.rx_error_bad_frame,
        rx_error_bad_fcs:   i_raw.rx_error_bad_fcs,
        rx_fifo_overflow:   i_raw.rx_fifo_overflow,
        rx_fifo_bad_frame:  i_raw.rx_fifo_bad_frame,
        rx_fifo_good_frame: i_raw.rx_fifo_good_frame
    };
endmodule

endpackage

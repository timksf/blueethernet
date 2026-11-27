/*
 * RGMII PHY interface for 10/100 Mb/s only, MII nibble side for eth_mac_1g in MII mode.
 * Replaces mii_phy_if (verilog-ethernet) for an RGMII PHY that runs at 100 Mb/s, so no 125 MHz clock is needed.
 *
 * Receive: RXC (25 MHz at 100 Mb/s) clocks an input DDR register. The rising-edge sample carries RXD and RX_DV,
 * RX_ER is the XOR of both RX_CTL samples (RGMII 2.0). This is the sampling rgmii_phy_if uses in MII mode.
 * Transmit: the MAC nibble is driven on both edges of tx_clk (25 MHz), TX_CTL carries TX_EN on the rising and
 * TX_EN ^ TX_ER on the falling edge. The PHY latches TX_CTL on both TXC edges, so TXC comes from tx_clk90 (tx_clk
 * shifted by 90 degrees) through an identical output DDR cell: both edges sit 10 ns from a data change, with or
 * without the PHY's GTXCLK delay. An inverted TXC would put its falling edge on the data change. TXC is held low
 * during reset, its high phase comes from the reset register rather than a constant.
 */

`resetall
`timescale 1ns / 1ps
`default_nettype none

module rgmii100_phy_if #
(
    // target ("SIM", "GENERIC", "XILINX", "ALTERA", "LATTICE")
    parameter TARGET = "GENERIC",
    parameter IODDR_STYLE = "IODDR2",
    parameter CLOCK_INPUT_STYLE = "BUFG"
)
(
    input  wire        rst,

    /*
     * MII interface to MAC
     */
    output wire        mac_mii_rx_clk,
    output wire        mac_mii_rx_rst,
    output wire [3:0]  mac_mii_rxd,
    output wire        mac_mii_rx_dv,
    output wire        mac_mii_rx_er,
    output wire        mac_mii_tx_clk,
    output wire        mac_mii_tx_rst,
    input  wire [3:0]  mac_mii_txd,
    input  wire        mac_mii_tx_en,
    input  wire        mac_mii_tx_er,

    /*
     * RGMII interface to PHY
     */
    input  wire        phy_rgmii_rx_clk,
    input  wire [3:0]  phy_rgmii_rxd,
    input  wire        phy_rgmii_rx_ctl,
    input  wire        tx_clk,
    input  wire        tx_clk90,
    output wire        phy_rgmii_tx_clk,
    output wire [3:0]  phy_rgmii_txd,
    output wire        phy_rgmii_tx_ctl
);

// receive
wire [3:0] rgmii_rxd_1;
wire [3:0] rgmii_rxd_2;
wire rgmii_rx_ctl_1;
wire rgmii_rx_ctl_2;

ssio_ddr_in #
(
    .TARGET(TARGET),
    .CLOCK_INPUT_STYLE(CLOCK_INPUT_STYLE),
    .IODDR_STYLE(IODDR_STYLE),
    .WIDTH(5)
)
rx_ssio_ddr_inst (
    .input_clk(phy_rgmii_rx_clk),
    .input_d({phy_rgmii_rxd, phy_rgmii_rx_ctl}),
    .output_clk(mac_mii_rx_clk),
    .output_q1({rgmii_rxd_1, rgmii_rx_ctl_1}),
    .output_q2({rgmii_rxd_2, rgmii_rx_ctl_2})
);

assign mac_mii_rxd = rgmii_rxd_1;
assign mac_mii_rx_dv = rgmii_rx_ctl_1;
assign mac_mii_rx_er = rgmii_rx_ctl_1 ^ rgmii_rx_ctl_2;

// transmit
assign mac_mii_tx_clk = tx_clk;

oddr #(
    .TARGET(TARGET),
    .IODDR_STYLE(IODDR_STYLE),
    .WIDTH(1)
)
clk_oddr_inst (
    .clk(tx_clk90),
    .d1(!mac_mii_tx_rst),
    .d2(1'b0),
    .q(phy_rgmii_tx_clk)
);

oddr #(
    .TARGET(TARGET),
    .IODDR_STYLE(IODDR_STYLE),
    .WIDTH(5)
)
data_oddr_inst (
    .clk(tx_clk),
    .d1({mac_mii_txd, mac_mii_tx_en}),
    .d2({mac_mii_txd, mac_mii_tx_en ^ mac_mii_tx_er}),
    .q({phy_rgmii_txd, phy_rgmii_tx_ctl})
);

// reset sync
reg [3:0] tx_rst_reg = 4'hf;
assign mac_mii_tx_rst = tx_rst_reg[0];

always @(posedge mac_mii_tx_clk or posedge rst) begin
    if (rst) begin
        tx_rst_reg <= 4'hf;
    end else begin
        tx_rst_reg <= {1'b0, tx_rst_reg[3:1]};
    end
end

reg [3:0] rx_rst_reg = 4'hf;
assign mac_mii_rx_rst = rx_rst_reg[0];

always @(posedge mac_mii_rx_clk or posedge rst) begin
    if (rst) begin
        rx_rst_reg <= 4'hf;
    end else begin
        rx_rst_reg <= {1'b0, rx_rst_reg[3:1]};
    end
end

endmodule

`resetall

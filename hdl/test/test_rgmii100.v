`timescale 1ns/1ps

//logic clock 50 MHz, MAC clock 25 MHz and its 90 degree copy
module test_rgmii100;
    reg clk = 0;
    reg tx_clk = 0;
    reg tx_clk90 = 0;
    reg rst_n = 0;
    always #10 clk = ~clk;
    always #20 tx_clk = ~tx_clk;
    initial begin
        #10;
        forever #20 tx_clk90 = ~tx_clk90;
    end
    initial #205 rst_n = 1;

    mkTestRgmii100Mac dut (.CLK(clk), .RST_N(rst_n), .CLK_tx_clk(tx_clk), .CLK_tx_clk90(tx_clk90));
endmodule

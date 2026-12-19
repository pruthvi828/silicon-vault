`timescale 1ns/1ps

// Official FIPS-197 Appendix B Testbench for SiliconVault AES-128 Core
// Key:        2b7e151628aed2a6abf7158809cf4f3c
// Plaintext:  3243f6a8885a308d313198a2e0370734
// Ciphertext: 3925841d02dc09fbdc118597196a0b32
module tb_aes128;
    reg          clk = 1'b0;
    reg          rst_n = 1'b0;
    reg          start = 1'b0;
    reg  [127:0] key = 128'h2b7e1516_28aed2a6_abf71588_09cf4f3c;
    reg  [127:0] pt  = 128'h3243f6a8_885a308d_313198a2_e0370734;
    wire         busy, done;
    wire [127:0] ct;

    localparam [127:0] EXPECTED_CT = 128'h3925841d_02dc09fb_dc118597_196a0b32;

    always #10 clk = ~clk; // 50 MHz (20 ns period, matches DE0-Nano CLOCK_50)

    aes128_enc dut (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (start),
        .key        (key),
        .plaintext  (pt),
        .busy       (busy),
        .done       (done),
        .ciphertext (ct)
    );

    integer cyc;
    initial begin
        cyc = 0;
        repeat (3) @(posedge clk);
        rst_n = 1'b1;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;

        while (!done && cyc < 30) begin
            @(posedge clk);
            cyc = cyc + 1;
        end

        $display("========================================================");
        $display("FIPS-197 AES-128 ModelSim Simulation");
        $display("Cycles   : %0d clock cycles (%0d ns @ 50 MHz)", cyc, cyc * 20);
        $display("Got CT   : %032h", ct);
        $display("Expected : %032h", EXPECTED_CT);
        if (ct === EXPECTED_CT)
            $display("RESULT   : PASS (100%% EXACT FIPS-197 MATCH!)");
        else
            $display("RESULT   : FAIL");
        $display("========================================================");
        repeat (3) @(posedge clk);
        $finish;
    end
endmodule

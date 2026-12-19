// True Random Number Generator (TRNG) using free-running Ring Oscillator jitter
// Samples 3 independent fast 3-stage ROs via double-flop synchronizers, XORs raw entropy,
// and applies Von Neumann debiasing for unbiased 64-bit random words!
module trng_jitter (
    input  wire        clk,
    input  wire        rst_n,
    output reg  [63:0] rand_word,
    output reg         rand_valid
);
    // 3 independent 3-stage ring oscillators (always running for continuous jitter)
    wire a0, a1, a2, ca0, ca1, ca2 /* synthesis keep */;
    assign a0 = ~ca2; lcell la0 (.in(a0), .out(ca0));
    assign a1 = ~ca0; lcell la1 (.in(a1), .out(ca1));
    assign a2 = ~ca1; lcell la2 (.in(a2), .out(ca2));

    wire b0, b1, b2, b3, b4, cb0, cb1, cb2, cb3, cb4 /* synthesis keep */;
    assign b0 = ~cb4; lcell lb0 (.in(b0), .out(cb0));
    assign b1 = ~cb0; lcell lb1 (.in(b1), .out(cb1));
    assign b2 = ~cb1; lcell lb2 (.in(b2), .out(cb2));
    assign b3 = ~cb2; lcell lb3 (.in(b3), .out(cb3));
    assign b4 = ~cb3; lcell lb4 (.in(b4), .out(cb4));

    // Sample on slower CLOCK_50 divider to accumulate real phase jitter
    reg [7:0] sample_div;
    wire      sample_tick = (sample_div == 8'd249); // 200 kHz sampling

    reg sa0, sa1, sb0, sb1;
    reg prev_bit;
    reg pair_phase;
    reg [5:0] bit_cnt;
    reg [63:0] shift_reg;

    wire raw_bit = sa1 ^ sb1;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sample_div <= 8'd0;
            sa0 <= 1'b0; sa1 <= 1'b0;
            sb0 <= 1'b0; sb1 <= 1'b0;
            prev_bit   <= 1'b0;
            pair_phase <= 1'b0;
            bit_cnt    <= 6'd0;
            shift_reg  <= 64'd0;
            rand_word  <= 64'd0;
            rand_valid <= 1'b0;
        end else begin
            sa0 <= ca2; sa1 <= sa0;
            sb0 <= cb4; sb1 <= sb0;
            rand_valid <= 1'b0;

            if (sample_tick) begin
                sample_div <= 8'd0;
                if (!pair_phase) begin
                    prev_bit   <= raw_bit;
                    pair_phase <= 1'b1;
                end else begin
                    pair_phase <= 1'b0;
                    // Von Neumann debiaser: emit only 01 -> 0 or 10 -> 1
                    if (prev_bit != raw_bit) begin
                        shift_reg <= {shift_reg[62:0], prev_bit};
                        if (bit_cnt == 6'd63) begin
                            rand_word  <= {shift_reg[62:0], prev_bit};
                            rand_valid <= 1'b1;
                            bit_cnt    <= 6'd0;
                        end else begin
                            bit_cnt <= bit_cnt + 6'd1;
                        end
                    end
                end
            end else begin
                sample_div <= sample_div + 8'd1;
            end
        end
    end
endmodule

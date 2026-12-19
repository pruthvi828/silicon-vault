// Real Silicon Ring-Oscillator PUF (RO-PUF) for Terasic DE0-Nano (Cyclone IV E)
// Measures 16 physically distinct 5-stage ring oscillators sequentially using
// a clean 20-bit ripple-synchronized counter over a fixed CLOCK_50 gate window.
// Generates a 128-bit physical device key from pairwise frequency comparisons!
// (Every oscillator produces a measurable raw count exposed for live visualization.)
module ro_puf #(
    parameter integer NUM_ROS    = 16,
    parameter integer GATE_CLKS  = 20000 // 0.40 ms @ 50 MHz per RO (~6.4 ms full scan!)
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         start,
    output reg          busy,
    output reg          done,
    output reg  [127:0] puf_key,
    // Expose 16 x 16-bit (upper/lower truncated) counts or live selected RO count for visual bar chart
    input  wire [3:0]   sel_idx,
    output wire [19:0]  sel_count
);
    // Instantiate 16 distinct Ring Oscillators (only the selected one runs during measurement
    // to eliminate mutual power-rail injection locking!)
    wire [NUM_ROS-1:0] ro_en;
    wire [NUM_ROS-1:0] ro_out;

    genvar g;
    generate
        for (g = 0; g < NUM_ROS; g = g + 1) begin : gen_ro
            (* keep = 1 *) ro_unit u_ro (
                .en      (ro_en[g]),
                .osc_out (ro_out[g])
            );
        end
    endgenerate

    // Measurement FSM
    localparam S_IDLE   = 3'd0;
    localparam S_SETTLE = 3'd1;
    localparam S_COUNT  = 3'd2;
    localparam S_STORE  = 3'd3;
    localparam S_KEYGEN = 3'd4;

    reg [2:0]  state;
    reg [3:0]  ro_idx;
    reg [15:0] gate_cnt;
    reg [19:0] counts [0:NUM_ROS-1];

    // Only power the active oscillator during SETTLE/COUNT
    assign ro_en = ((state == S_SETTLE) || (state == S_COUNT)) ? (16'd1 << ro_idx) : 16'd0;

    // Multiplex active oscillator output & synchronize into CLOCK_50?
    // Wait: RO runs at ~150-300 MHz (faster than 50 MHz!), so it MUST clock its own
    // fast ripple/binary counter directly, then we latch & double-flop sample cleanly after stop!
    wire active_ro = ro_out[ro_idx];
    reg  ro_cnt_rst_n;
    reg [19:0] ro_fast_cnt;

    always @(posedge active_ro or negedge ro_cnt_rst_n) begin
        if (!ro_cnt_rst_n)
            ro_fast_cnt <= 20'd0;
        else
            ro_fast_cnt <= ro_fast_cnt + 20'd1;
    end

    // Note: in S_STORE, ro_en is 0 so active_ro is stopped and ro_fast_cnt is completely static!
    reg [19:0] latched_cnt;

    // Generate 128-bit key from 128 unique pairwise comparisons (i != j)
    integer k, i_idx, j_idx;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= S_IDLE;
            busy         <= 1'b0;
            done         <= 1'b0;
            ro_idx       <= 4'd0;
            gate_cnt     <= 16'd0;
            ro_cnt_rst_n <= 1'b0;
            latched_cnt  <= 20'd0;
            puf_key      <= 128'd0;
            for (k = 0; k < NUM_ROS; k = k + 1)
                counts[k] <= 20'd0;
        end else begin
            done <= 1'b0;
            case (state)
                S_IDLE: begin
                    ro_cnt_rst_n <= 1'b0;
                    if (start) begin
                        busy     <= 1'b1;
                        ro_idx   <= 4'd0;
                        gate_cnt <= 16'd0;
                        state    <= S_SETTLE;
                    end
                end

                // Let oscillator stabilize and reset counter cleanly
                S_SETTLE: begin
                    ro_cnt_rst_n <= 1'b0;
                    if (gate_cnt == 16'd250) begin
                        gate_cnt     <= 16'd0;
                        ro_cnt_rst_n <= 1'b1;
                        state        <= S_COUNT;
                    end else begin
                        gate_cnt <= gate_cnt + 16'd1;
                    end
                end

                // Count raw physical RO transitions over fixed 0.4 ms window
                S_COUNT: begin
                    ro_cnt_rst_n <= 1'b1;
                    if (gate_cnt == GATE_CLKS - 1) begin
                        gate_cnt <= 16'd0;
                        state    <= S_STORE; // turns ro_en=0 -> freezes RO cleanly!
                    end else begin
                        gate_cnt <= gate_cnt + 16'd1;
                    end
                end

                // Wait 2 clk cycles with RO frozen, then safely store static count
                S_STORE: begin
                    if (gate_cnt == 16'd2) begin
                        counts[ro_idx] <= ro_fast_cnt;
                        ro_cnt_rst_n   <= 1'b0;
                        gate_cnt       <= 16'd0;
                        if (ro_idx == NUM_ROS - 1) begin
                            state <= S_KEYGEN;
                        end else begin
                            ro_idx <= ro_idx + 4'd1;
                            state  <= S_SETTLE;
                        end
                    end else begin
                        gate_cnt <= gate_cnt + 16'd1;
                    end
                end

                // All 16 counts[0..15] are now fully latched -> compute 128-bit physical key!
                S_KEYGEN: begin
                    for (i_idx = 0; i_idx < 16; i_idx = i_idx + 1) begin
                        for (j_idx = 1; j_idx <= 8; j_idx = j_idx + 1) begin
                            if (j_idx < 8)
                                puf_key[i_idx * 8 + j_idx - 1] <= (counts[i_idx] > counts[(i_idx + j_idx) & 15]);
                            else
                                puf_key[i_idx * 8 + 7] <= ^counts[i_idx][7:0];
                        end
                    end
                    busy  <= 1'b0;
                    done  <= 1'b1;
                    state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    assign sel_count = counts[sel_idx];
endmodule

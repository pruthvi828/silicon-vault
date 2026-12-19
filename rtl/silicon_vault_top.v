// SiliconVault Top-Level: Zero-Storage Physical Hardware Security Key (PUF + TRNG + AES-128)
// Target: Terasic DE0-Nano (Intel Cyclone IV E EP4CE22F17C6)
//
// Security Property:
//   - 128-bit key derived live from 16 physically distinct Ring Oscillators (RO-PUF)
//   - ZERO key stored in flash, RAM, or source code
//   - Raw 128-bit RO-PUF key stays STRICTLY INTERNAL (never exposed on JTAG probe[])
//   - Feeds directly into a FIPS-197 AES-128 engine (11 clock cycles/block!)
//   - Independent jitter-based TRNG with Von Neumann debiasing generates true entropy
module silicon_vault_top (
    input  wire       CLOCK_50,
    input  wire [1:0] KEY,
    input  wire [3:0] SW,
    output wire [7:0] LED
);
    // Double-flop reset synchronizer from KEY[0] (active-low)
    reg [1:0] rst_sync = 2'b00;
    always @(posedge CLOCK_50) begin
        rst_sync <= {rst_sync[0], KEY[0]};
    end
    wire rst_n = rst_sync[1];

    // JTAG Control Bridge (CTL0)
    wire [143:0] jtag_src;
    wire [255:0] jtag_probe;
    sv_jtag_ctrl u_jtag (
        .probe  (jtag_probe),
        .source (jtag_src)
    );

    // Sync JTAG controls into CLOCK_50
    reg [143:0] src_s0 = 144'd0, src_s1 = 144'd0;
    always @(posedge CLOCK_50) begin
        src_s0 <= jtag_src;
        src_s1 <= src_s0;
    end

    wire [127:0] host_data       = src_s1[127:0];
    wire [3:0]   ro_sel_idx      = src_s1[131:128];
    wire         puf_start_tog   = src_s1[132];
    wire         aes_start_tog   = src_s1[133];
    wire [1:0]   key_sel         = src_s1[135:134];
    wire         trng_sample_tog = src_s1[136];

    reg [2:0] tog_prev = 3'd0;
    reg [1:0] key1_sync = 2'b11;
    reg       key1_prev = 1'b1;
    reg       boot_puf_fired = 1'b0;

    always @(posedge CLOCK_50 or negedge rst_n) begin
        if (!rst_n) begin
            tog_prev       <= 3'd0;
            key1_sync      <= 2'b11;
            key1_prev      <= 1'b1;
            boot_puf_fired <= 1'b0;
        end else begin
            tog_prev       <= {trng_sample_tog, aes_start_tog, puf_start_tog};
            key1_sync      <= {key1_sync[0], KEY[1]};
            key1_prev      <= key1_sync[1];
            boot_puf_fired <= 1'b1;
        end
    end

    wire key1_pulse  = (key1_prev == 1'b1) && (key1_sync[1] == 1'b0);
    wire puf_start   = (!boot_puf_fired) | (puf_start_tog != tog_prev[0]) | key1_pulse;
    wire aes_start   = (aes_start_tog != tog_prev[1]);
    wire trng_latch  = (trng_sample_tog != tog_prev[2]);

    // -------------------------------------------------------------------------
    // 1. Physical Silicon Ring-Oscillator PUF (16 ROs -> 128-bit internal key)
    // -------------------------------------------------------------------------
    wire         puf_busy, puf_done;
    wire [127:0] puf_key;
    wire [19:0]  sel_ro_count;

    ro_puf #(
        .NUM_ROS   (16),
        .GATE_CLKS (20000) // 0.40 ms @ 50 MHz per RO
    ) u_puf (
        .clk       (CLOCK_50),
        .rst_n     (rst_n),
        .start     (puf_start),
        .busy      (puf_busy),
        .done      (puf_done),
        .puf_key   (puf_key),
        .sel_idx   (ro_sel_idx),
        .sel_count (sel_ro_count)
    );

    reg        puf_ready;
    reg [7:0]  puf_run_cnt;
    always @(posedge CLOCK_50 or negedge rst_n) begin
        if (!rst_n) begin
            puf_ready   <= 1'b0;
            puf_run_cnt <= 8'd0;
        end else if (puf_done) begin
            puf_ready   <= 1'b1;
            puf_run_cnt <= puf_run_cnt + 8'd1;
        end
    end

    // One-way 8-bit folded visual tag (does NOT expose the 128-bit secret key!)
    wire [7:0] key_tag = puf_key[7:0] ^ puf_key[15:8] ^ puf_key[23:16] ^ puf_key[31:24] ^
                         puf_key[39:32] ^ puf_key[47:40] ^ puf_key[55:48] ^ puf_key[63:56] ^
                         puf_key[71:64] ^ puf_key[79:72] ^ puf_key[87:80] ^ puf_key[95:88] ^
                         puf_key[103:96] ^ puf_key[111:104] ^ puf_key[119:112] ^ puf_key[127:120];

    // -------------------------------------------------------------------------
    // 2. Hardware Jitter TRNG (Von Neumann debiased 64-bit random words)
    // -------------------------------------------------------------------------
    wire [63:0] trng_word;
    wire        trng_valid;
    reg  [63:0] trng_latest, trng_latched;
    reg         trng_ready;

    trng_jitter u_trng (
        .clk        (CLOCK_50),
        .rst_n      (rst_n),
        .rand_word  (trng_word),
        .rand_valid (trng_valid)
    );

    always @(posedge CLOCK_50 or negedge rst_n) begin
        if (!rst_n) begin
            trng_latest  <= 64'd0;
            trng_latched <= 64'd0;
            trng_ready   <= 1'b0;
        end else begin
            if (trng_valid) begin
                trng_latest <= trng_word;
                trng_ready  <= 1'b1;
            end
            if (trng_latch) begin
                trng_latched <= trng_latest;
            end
        end
    end

    // -------------------------------------------------------------------------
    // 3. FIPS-197 AES-128 Engine (Internal-Only Key Bus!)
    //    key_sel:
    //      00 = REAL physical RO-PUF key (never leaves FPGA!)
    //      01 = Simulated Cloned Chip key (proves wrong silicon fails to decrypt!)
    //      10 = Official FIPS-197 test key (for public self-verification!)
    // -------------------------------------------------------------------------
    wire [127:0] fips_test_key = 128'h2b7e1516_28aed2a6_abf71588_09cf4f3c;
    wire [127:0] clone_sim_key = puf_key ^ 128'hDEAD_BEEF_CAFE_BABE_1337_C0DE_55AA_00FF;
    wire [127:0] active_key    = (key_sel == 2'b00) ? puf_key :
                                 (key_sel == 2'b01) ? clone_sim_key : fips_test_key;

    wire         aes_busy, aes_done;
    wire [127:0] aes_ct;
    reg  [127:0] aes_ct_reg;
    reg  [7:0]   aes_cyc_cnt, aes_cycles;
    reg          aes_done_latch;

    aes128_enc u_aes (
        .clk        (CLOCK_50),
        .rst_n      (rst_n),
        .start      (aes_start),
        .key        (active_key),
        .plaintext  (host_data),
        .busy       (aes_busy),
        .done       (aes_done),
        .ciphertext (aes_ct)
    );

    always @(posedge CLOCK_50 or negedge rst_n) begin
        if (!rst_n) begin
            aes_ct_reg     <= 128'd0;
            aes_cyc_cnt    <= 8'd0;
            aes_cycles     <= 8'd0;
            aes_done_latch <= 1'b0;
        end else begin
            if (aes_start) begin
                aes_cyc_cnt    <= 8'd1;
                aes_done_latch <= 1'b0;
            end else if (aes_busy) begin
                aes_cyc_cnt <= aes_cyc_cnt + 8'd1;
            end
            if (aes_done) begin
                aes_ct_reg     <= aes_ct;
                aes_cycles     <= aes_cyc_cnt;
                aes_done_latch <= 1'b1;
            end
        end
    end

    // Heartbeat
    reg [24:0] hb_cnt;
    always @(posedge CLOCK_50 or negedge rst_n) begin
        if (!rst_n) hb_cnt <= 25'd0;
        else        hb_cnt <= hb_cnt + 25'd1;
    end

    // Export 256-bit probe (ZERO raw puf_key exposure!)
    assign jtag_probe[127:0]   = aes_ct_reg;
    assign jtag_probe[191:128] = trng_latched;
    assign jtag_probe[211:192] = sel_ro_count;
    assign jtag_probe[215:212] = ro_sel_idx;
    assign jtag_probe[223:216] = aes_cycles;
    assign jtag_probe[224]     = puf_ready;
    assign jtag_probe[225]     = aes_done_latch;
    assign jtag_probe[226]     = puf_busy;
    assign jtag_probe[227]     = trng_ready;
    assign jtag_probe[235:228] = puf_run_cnt;
    assign jtag_probe[243:236] = key_tag;
    assign jtag_probe[255:244] = 12'h51C;

    // Onboard DE0-Nano LEDs
    assign LED = {hb_cnt[24], puf_ready, trng_ready, key_tag[4:0]};
endmodule

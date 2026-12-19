// Single 5-stage Ring Oscillator using explicit Quartus LCELL primitives
// so synthesis CANNOT collapse the combinational inverter loop!
// Output oscillates freely when en=1, holds steady when en=0.
module ro_unit (
    input  wire en,
    output wire osc_out
);
    wire n0, n1, n2, n3, n4 /* synthesis keep */;
    wire c0, c1, c2, c3, c4 /* synthesis keep */;

    // NAND gate closes the odd-inversion loop (en=1 -> free-running oscillation)
    assign n0 = ~(en & c4);
    lcell u_lc0 (.in(n0), .out(c0));

    assign n1 = ~c0;
    lcell u_lc1 (.in(n1), .out(c1));

    assign n2 = ~c1;
    lcell u_lc2 (.in(n2), .out(c2));

    assign n3 = ~c2;
    lcell u_lc3 (.in(n3), .out(c3));

    assign n4 = ~c3;
    lcell u_lc4 (.in(n4), .out(c4));

    assign osc_out = c4;
endmodule

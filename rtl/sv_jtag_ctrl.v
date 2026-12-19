// JTAG In-System Sources & Probes Bridge for SiliconVault (Instance: CTL0)
// SECURITY: The 128-bit physical RO-PUF key is NEVER wired to probe[]!
module sv_jtag_ctrl (
    input  wire [255:0] probe,
    output wire [143:0] source
);
    altsource_probe #(
        .sld_auto_instance_index ("YES"),
        .sld_instance_index      (0),
        .instance_id             ("CTL0"),
        .probe_width             (256),
        .source_width            (144),
        .source_initial_value    ("0"),
        .enable_metastability    ("NO")
    ) u_ctl (
        .probe      (probe),
        .source     (source),
        .source_clk (1'b0),
        .source_ena (1'b1)
    );
endmodule

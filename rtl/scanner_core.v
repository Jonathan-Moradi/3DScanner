module scanner_core (
    input  wire               clk,
    input  wire               rst_n,

    // Start of a scan: empties both frame banks and fills the voxel grid
    input  wire               scan_clear,

    // Camera pixels, one per clock
    input  wire               in_valid,
    input  wire               in_sof,
    input  wire        [7:0]  in_r,
    input  wire        [7:0]  in_g,
    input  wire        [7:0]  in_b,
    input  wire        [7:0]  cfg_threshold,
    input  wire               cfg_invert,

    // Projection coefficients for the frame in rd_bank
    input  wire signed [17:0] cfg_a1,
    input  wire signed [17:0] cfg_a2,
    input  wire signed [17:0] cfg_b1,
    input  wire signed [17:0] cfg_b2,
    input  wire signed [17:0] cfg_b3,
    input  wire signed [24:0] cfg_cu,
    input  wire signed [24:0] cfg_cv,
    output wire               rd_bank,

    // Status
    output wire               buf_free,
    output wire               overflow,
    output wire               busy,
    output wire               view_done,
    output wire               clear_busy,

    // Grid readback (SPI clock domain)
    input  wire               rd_clk,
    input  wire        [14:0] rd_addr,
    output wire        [7:0]  rd_data
);

    wire       px_valid, px_sof, px_mask;
    wire       frame_ready, mb_mask;
    wire [6:0] mb_u, mb_v;
    wire       pd_valid, pd_out_valid, pd_out_inside;
    wire [5:0] pd_i, pd_j, pd_k, pd_out_i, pd_out_j, pd_out_k;
    wire [6:0] pd_out_u, pd_out_v;
    wire       carve_valid;
    wire [5:0] carve_i, carve_j, carve_k;

    wire start_ok = frame_ready & ~clear_busy;

    silhouette_extractor u_silhouette (
        .clk(clk), .rst_n(rst_n),
        .in_valid(in_valid), .in_sof(in_sof),
        .in_r(in_r), .in_g(in_g), .in_b(in_b),
        .cfg_threshold(cfg_threshold), .cfg_invert(cfg_invert),
        .out_valid(px_valid), .out_sof(px_sof), .out_mask(px_mask)
    );

    mask_buffer u_mask (
        .clk(clk), .rst_n(rst_n), .clear(scan_clear),
        .in_valid(px_valid), .in_sof(px_sof), .in_mask(px_mask),
        .rd_u(mb_u), .rd_v(mb_v), .rd_mask(mb_mask), .rd_done(view_done),
        .frame_ready(frame_ready), .rd_bank(rd_bank),
        .buf_free(buf_free), .overflow(overflow)
    );

    projection_datapath u_projection (
        .clk(clk), .rst_n(rst_n), .in_valid(pd_valid),
        .in_i(pd_i), .in_j(pd_j), .in_k(pd_k),
        .cfg_a1(cfg_a1), .cfg_a2(cfg_a2), .cfg_b1(cfg_b1), .cfg_b2(cfg_b2), .cfg_b3(cfg_b3),
        .cfg_cu(cfg_cu), .cfg_cv(cfg_cv),
        .out_valid(pd_out_valid), .out_i(pd_out_i), .out_j(pd_out_j), .out_k(pd_out_k),
        .out_u(pd_out_u), .out_v(pd_out_v), .out_inside(pd_out_inside)
    );

    voxel_sweeper u_sweeper (
        .clk(clk), .rst_n(rst_n), .start_ok(start_ok),
        .busy(busy), .rd_done(view_done),
        .pd_valid(pd_valid), .pd_i(pd_i), .pd_j(pd_j), .pd_k(pd_k),
        .pd_out_valid(pd_out_valid), .pd_out_i(pd_out_i), .pd_out_j(pd_out_j), .pd_out_k(pd_out_k),
        .pd_out_u(pd_out_u), .pd_out_v(pd_out_v), .pd_out_inside(pd_out_inside),
        .mb_u(mb_u), .mb_v(mb_v), .mb_mask(mb_mask),
        .carve_valid(carve_valid), .carve_i(carve_i), .carve_j(carve_j), .carve_k(carve_k)
    );

    voxel_grid u_grid (
        .clk(clk), .rst_n(rst_n),
        .clear_start(scan_clear), .clear_busy(clear_busy),
        .carve_valid(carve_valid), .carve_i(carve_i), .carve_j(carve_j), .carve_k(carve_k),
        .rd_clk(rd_clk), .rd_addr(rd_addr), .rd_data(rd_data)
    );

endmodule

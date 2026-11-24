module silhouette_extractor (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       in_valid,
    input  wire       in_sof,
    input  wire [7:0] in_r,
    input  wire [7:0] in_g,
    input  wire [7:0] in_b,
    input  wire [7:0] cfg_threshold,
    input  wire       cfg_invert,
    output reg        out_valid,
    output reg        out_sof,
    output reg        out_mask
);

    reg [7:0] luma;
    reg       valid_s1;
    reg       sof_s1;

    // Stage 1: Y = R/4 + G/2 + G/8 + B/8
    always @(posedge clk) begin
        luma <= (in_r >> 2) + (in_g >> 1) + (in_g >> 3) + (in_b >> 3);
    end

    // Stage 2: compare with threshold
    always @(posedge clk) begin
        out_mask <= (luma >= cfg_threshold) ^ cfg_invert;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_s1  <= 1'b0;
            sof_s1    <= 1'b0;
            out_valid <= 1'b0;
            out_sof   <= 1'b0;
        end else begin
            valid_s1  <= in_valid;
            sof_s1    <= in_valid & in_sof;
            out_valid <= valid_s1;
            out_sof   <= sof_s1;
        end
    end

endmodule

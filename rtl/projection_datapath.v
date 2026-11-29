module projection_datapath (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               in_valid,
    input  wire        [5:0]  in_i,
    input  wire        [5:0]  in_j,
    input  wire        [5:0]  in_k,
    input  wire signed [17:0] cfg_a1,
    input  wire signed [17:0] cfg_a2,
    input  wire signed [17:0] cfg_b1,
    input  wire signed [17:0] cfg_b2,
    input  wire signed [17:0] cfg_b3,
    input  wire signed [24:0] cfg_cu,
    input  wire signed [24:0] cfg_cv,
    output reg                out_valid,
    output reg         [5:0]  out_i,
    output reg         [5:0]  out_j,
    output reg         [5:0]  out_k,
    output reg         [6:0]  out_u,
    output reg         [6:0]  out_v,
    output reg                out_inside
);

    wire signed [7:0] i2 = {1'b0, in_i, 1'b0};
    wire signed [7:0] j2 = {1'b0, in_j, 1'b0};
    wire signed [7:0] k2 = {1'b0, in_k, 1'b0};

    reg signed [7:0]  x, y, z;
    reg signed [25:0] p1, p2, p3, p4, p5;
    reg signed [27:0] u_sum, v_sum;
    reg        [5:0]  i_s1, j_s1, k_s1;
    reg        [5:0]  i_s2, j_s2, k_s2;
    reg        [5:0]  i_s3, j_s3, k_s3;
    reg               valid_s1, valid_s2, valid_s3;

    // Stage 1: X = 2i - 63 (centered, half-voxel units)
    always @(posedge clk) begin
        x <= i2 - 8'sd63;
        y <= j2 - 8'sd63;
        z <= k2 - 8'sd63;
        i_s1 <= in_i;
        j_s1 <= in_j;
        k_s1 <= in_k;
    end

    // Stage 2: multiply
    always @(posedge clk) begin
        p1 <= cfg_a1 * x;
        p2 <= cfg_a2 * z;
        p3 <= cfg_b1 * x;
        p4 <= cfg_b2 * y;
        p5 <= cfg_b3 * z;
        i_s2 <= i_s1;
        j_s2 <= j_s1;
        k_s2 <= k_s1;
    end

    // Stage 3: add offset and 0.5 (8192) for rounding
    always @(posedge clk) begin
        u_sum <= cfg_cu + p1 + p2 + 28'sd8192;
        v_sum <= cfg_cv + p3 + p4 + p5 + 28'sd8192;
        i_s3 <= i_s2;
        j_s3 <= j_s2;
        k_s3 <= k_s2;
    end

    // Stage 4: integer part = bits [27:14], inside if it is 0..127
    always @(posedge clk) begin
        out_u      <= u_sum[20:14];
        out_v      <= v_sum[20:14];
        out_inside <= (u_sum[27:21] == 7'd0) && (v_sum[27:21] == 7'd0);
        out_i      <= i_s3;
        out_j      <= j_s3;
        out_k      <= k_s3;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_s1  <= 1'b0;
            valid_s2  <= 1'b0;
            valid_s3  <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            valid_s1  <= in_valid;
            valid_s2  <= valid_s1;
            valid_s3  <= valid_s2;
            out_valid <= valid_s3;
        end
    end

endmodule

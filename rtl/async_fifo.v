module async_fifo (
    input  wire       wr_clk,
    input  wire       wr_rst_n,
    input  wire       wr_en,
    input  wire [7:0] wr_data,
    output reg        wr_full,
    input  wire       rd_clk,
    input  wire       rd_rst_n,
    input  wire       rd_en,
    output wire [7:0] rd_data,
    output reg        rd_empty
);

    reg [7:0] mem [0:15];

    reg [4:0] wr_bin, wr_gray;
    reg [4:0] rd_bin, rd_gray;
    reg [4:0] rd_gray_sync1, rd_gray_sync2;
    reg [4:0] wr_gray_sync1, wr_gray_sync2;

    // Write side
    wire       wr_inc       = wr_en & ~wr_full;
    wire [4:0] wr_bin_next  = wr_bin + {4'd0, wr_inc};
    wire [4:0] wr_gray_next = (wr_bin_next >> 1) ^ wr_bin_next;

    always @(posedge wr_clk) begin
        if (wr_inc)
            mem[wr_bin[3:0]] <= wr_data;
    end

    always @(posedge wr_clk or negedge wr_rst_n) begin
        if (!wr_rst_n) begin
            wr_bin        <= 5'd0;
            wr_gray       <= 5'd0;
            wr_full       <= 1'b0;
            rd_gray_sync1 <= 5'd0;
            rd_gray_sync2 <= 5'd0;
        end else begin
            wr_bin        <= wr_bin_next;
            wr_gray       <= wr_gray_next;
            rd_gray_sync1 <= rd_gray;
            rd_gray_sync2 <= rd_gray_sync1;
            wr_full       <= (wr_gray_next == {~rd_gray_sync2[4:3], rd_gray_sync2[2:0]});
        end
    end

    // Read side
    wire       rd_inc       = rd_en & ~rd_empty;
    wire [4:0] rd_bin_next  = rd_bin + {4'd0, rd_inc};
    wire [4:0] rd_gray_next = (rd_bin_next >> 1) ^ rd_bin_next;

    assign rd_data = mem[rd_bin[3:0]];

    always @(posedge rd_clk or negedge rd_rst_n) begin
        if (!rd_rst_n) begin
            rd_bin        <= 5'd0;
            rd_gray       <= 5'd0;
            rd_empty      <= 1'b1;
            wr_gray_sync1 <= 5'd0;
            wr_gray_sync2 <= 5'd0;
        end else begin
            rd_bin        <= rd_bin_next;
            rd_gray       <= rd_gray_next;
            wr_gray_sync1 <= wr_gray;
            wr_gray_sync2 <= wr_gray_sync1;
            rd_empty      <= (rd_gray_next == wr_gray_sync2);
        end
    end

endmodule

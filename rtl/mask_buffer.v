module mask_buffer (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       clear,
    input  wire       in_valid,
    input  wire       in_sof,
    input  wire       in_mask,
    input  wire [6:0] rd_u,
    input  wire [6:0] rd_v,
    output reg        rd_mask,
    input  wire       rd_done,
    output wire       frame_ready,
    output reg        rd_bank,
    output wire       buf_free,
    output reg        overflow
);

    reg        mem [0:32767];
    reg [13:0] wr_addr;
    reg        wr_bank;
    reg [1:0]  full;

    wire [13:0] addr  = in_sof ? 14'd0 : wr_addr;
    wire        wr_en = in_valid & ~full[wr_bank];

    assign frame_ready = full[rd_bank];
    assign buf_free    = ~full[wr_bank];

    // Memory: address = {bank, v, u}
    always @(posedge clk) begin
        if (wr_en)
            mem[{wr_bank, addr}] <= in_mask;
        rd_mask <= mem[{rd_bank, rd_v, rd_u}];
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_addr  <= 14'd0;
            wr_bank  <= 1'b0;
            rd_bank  <= 1'b0;
            full     <= 2'b00;
            overflow <= 1'b0;
        end else if (clear) begin
            wr_addr  <= 14'd0;
            wr_bank  <= 1'b0;
            rd_bank  <= 1'b0;
            full     <= 2'b00;
            overflow <= 1'b0;
        end else begin
            if (wr_en) begin
                if (addr == 14'd16383) begin
                    wr_addr       <= 14'd0;
                    full[wr_bank] <= 1'b1;
                    wr_bank       <= ~wr_bank;
                end else begin
                    wr_addr <= addr + 14'd1;
                end
            end

            if (in_valid && full[wr_bank])
                overflow <= 1'b1;

            if (rd_done && full[rd_bank]) begin
                full[rd_bank] <= 1'b0;
                rd_bank       <= ~rd_bank;
            end
        end
    end

endmodule

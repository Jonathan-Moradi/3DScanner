module voxel_grid (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        clear_start,
    output reg         clear_busy,
    input  wire        carve_valid,
    input  wire [5:0]  carve_i,
    input  wire [5:0]  carve_j,
    input  wire [5:0]  carve_k,
    input  wire        rd_clk,
    input  wire [14:0] rd_addr,
    output wire [7:0]  rd_data
);

    reg [14:0] clear_addr;

    // Bank = i[2:0], address inside the bank = {k, j, i[5:3]}
    wire [14:0] carve_addr = {carve_k, carve_j, carve_i[5:3]};
    wire [14:0] wr_addr    = clear_busy ? clear_addr : carve_addr;
    wire        wr_bit     = clear_busy;   // 1 when clearing, 0 when carving

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            clear_busy <= 1'b0;
            clear_addr <= 15'd0;
        end else if (clear_start && !clear_busy) begin
            clear_busy <= 1'b1;
            clear_addr <= 15'd0;
        end else if (clear_busy) begin
            if (clear_addr == 15'd32767)
                clear_busy <= 1'b0;
            clear_addr <= clear_addr + 15'd1;
        end
    end

    genvar b;
    generate
        for (b = 0; b < 8; b = b + 1) begin : bank
            reg mem [0:32767];
            reg q;

            always @(posedge clk) begin
                if (clear_busy || (carve_valid && carve_i[2:0] == b))
                    mem[wr_addr] <= wr_bit;
            end

            always @(posedge rd_clk) begin
                q <= mem[rd_addr];
            end

            assign rd_data[b] = q;
        end
    endgenerate

endmodule

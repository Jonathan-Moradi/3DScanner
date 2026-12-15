module spi_slave (
    input  wire       rst_n,
    input  wire       sclk,
    input  wire       cs_n,
    input  wire       mosi,
    output wire       miso,
    output wire       miso_oe,
    output wire       rx_valid,
    output wire [7:0] rx_byte,
    output reg [14:0] grid_addr,
    input  wire [7:0] grid_data,
    input  wire       st_buf_free,
    input  wire       st_overflow,
    input  wire       st_busy,
    input  wire       st_clear_busy
);

    localparam CMD_STATUS = 8'h10;
    localparam CMD_GRID   = 8'h11;

    reg  [2:0] bit_cnt;
    reg  [6:0] rx_shift;
    reg        first_byte;
    reg        mode_status;
    reg        mode_grid;
    reg  [7:0] tx_shift;

    // The byte is complete on the 8th rising edge; mosi is sampled directly on that edge
    wire       last_bit = (bit_cnt == 3'd7);
    wire [7:0] cur_byte = {rx_shift, mosi};
    wire       cmd_read = (cur_byte == CMD_STATUS) | (cur_byte == CMD_GRID);
    wire       fwd      = first_byte ? ~cmd_read : ~(mode_status | mode_grid);

    assign rx_valid = ~cs_n & last_bit & fwd;
    assign rx_byte  = cur_byte;

    // Status from the core clock domain, through 2-flop synchronizers
    reg [3:0] st_sync1, st_sync2;

    always @(posedge sclk or negedge rst_n) begin
        if (!rst_n) begin
            st_sync1 <= 4'd0;
            st_sync2 <= 4'd0;
        end else begin
            st_sync1 <= {st_clear_busy, st_busy, st_overflow, st_buf_free};
            st_sync2 <= st_sync1;
        end
    end

    wire [7:0] status_byte = {4'hA, st_sync2};

    // Receive side: rising edge. Chip select high resets everything per transaction.
    always @(posedge sclk or posedge cs_n) begin
        if (cs_n) begin
            bit_cnt     <= 3'd0;
            rx_shift    <= 7'd0;
            first_byte  <= 1'b1;
            mode_status <= 1'b0;
            mode_grid   <= 1'b0;
            grid_addr   <= 15'd0;
        end else begin
            bit_cnt  <= bit_cnt + 3'd1;
            rx_shift <= {rx_shift[5:0], mosi};
            if (last_bit && first_byte) begin
                first_byte  <= 1'b0;
                mode_status <= (cur_byte == CMD_STATUS);
                mode_grid   <= (cur_byte == CMD_GRID);
            end
            // During a grid byte, move to the next address so the BRAM has it ready
            if (mode_grid && bit_cnt == 3'd0)
                grid_addr <= grid_addr + 15'd1;
        end
    end

    // Transmit side: falling edge (mode 0 changes MISO on the falling edge)
    always @(negedge sclk or posedge cs_n) begin
        if (cs_n) begin
            tx_shift <= 8'd0;
        end else if (bit_cnt == 3'd0) begin
            if (mode_grid)
                tx_shift <= grid_data;
            else if (mode_status)
                tx_shift <= status_byte;
            else
                tx_shift <= 8'd0;
        end else begin
            tx_shift <= {tx_shift[6:0], 1'b0};
        end
    end

    assign miso    = tx_shift[7];
    assign miso_oe = ~cs_n;

endmodule

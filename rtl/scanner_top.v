module scanner_top (
    input  wire clk,
    input  wire rst_n,
    // SPI from the Raspberry Pi
    input  wire sclk,
    input  wire cs_n,
    input  wire mosi,
    output wire miso,
    output wire miso_oe,
    // Indicators (core clock domain)
    output reg  ind_running,
    output reg  ind_done,
    output wire ind_error
);

    // ---------------- SPI clock domain ----------------
    wire        rx_valid;
    wire [7:0]  rx_byte;
    wire [14:0] grid_addr;
    wire [7:0]  grid_data;
    wire        fifo_full;

    reg         st_buf_free, st_overflow, st_busy, st_clear_busy;

    spi_slave u_spi (
        .rst_n(rst_n), .sclk(sclk), .cs_n(cs_n), .mosi(mosi),
        .miso(miso), .miso_oe(miso_oe),
        .rx_valid(rx_valid), .rx_byte(rx_byte),
        .grid_addr(grid_addr), .grid_data(grid_data),
        .st_buf_free(st_buf_free), .st_overflow(st_overflow),
        .st_busy(st_busy), .st_clear_busy(st_clear_busy)
    );

    // Grid readback complete: the address wraps from 32767 to 0 when the last byte starts.
    // rb_at_last is cleared by chip select, so an aborted read can never look like a wrap.
    reg rb_at_last;
    reg rb_toggle;

    always @(posedge sclk or posedge cs_n) begin
        if (cs_n)
            rb_at_last <= 1'b0;
        else
            rb_at_last <= (grid_addr == 15'h7FFF);
    end

    always @(posedge sclk or negedge rst_n) begin
        if (!rst_n)
            rb_toggle <= 1'b0;
        else if (rb_at_last && grid_addr == 15'd0)
            rb_toggle <= ~rb_toggle;
    end

    // ---------------- clock crossing ----------------
    wire [7:0]  fifo_data;
    wire        fifo_empty;
    wire        fifo_rd_en;

    async_fifo u_fifo (
        .wr_clk(sclk), .wr_rst_n(rst_n), .wr_en(rx_valid), .wr_data(rx_byte), .wr_full(fifo_full),
        .rd_clk(clk), .rd_rst_n(rst_n), .rd_en(fifo_rd_en), .rd_data(fifo_data), .rd_empty(fifo_empty)
    );

    // ---------------- core clock domain ----------------
    wire               scan_clear, in_valid, in_sof;
    wire        [7:0]  in_r, in_g, in_b, cfg_threshold;
    wire               cfg_invert;
    wire signed [17:0] cfg_a1, cfg_a2, cfg_b1, cfg_b2, cfg_b3;
    wire signed [24:0] cfg_cu, cfg_cv;
    wire               frame_active, parse_err;
    wire               rd_bank, buf_free, overflow, busy, view_done, clear_busy;

    cmd_decoder u_dec (
        .clk(clk), .rst_n(rst_n),
        .fifo_data(fifo_data), .fifo_empty(fifo_empty), .fifo_rd_en(fifo_rd_en),
        .cs_n(cs_n),
        .core_busy(busy), .clear_busy(clear_busy), .rd_bank(rd_bank),
        .scan_clear(scan_clear), .in_valid(in_valid), .in_sof(in_sof),
        .in_r(in_r), .in_g(in_g), .in_b(in_b),
        .cfg_threshold(cfg_threshold), .cfg_invert(cfg_invert),
        .cfg_a1(cfg_a1), .cfg_a2(cfg_a2), .cfg_b1(cfg_b1), .cfg_b2(cfg_b2), .cfg_b3(cfg_b3),
        .cfg_cu(cfg_cu), .cfg_cv(cfg_cv),
        .frame_active(frame_active), .parse_err(parse_err)
    );

    scanner_core u_core (
        .clk(clk), .rst_n(rst_n), .scan_clear(scan_clear),
        .in_valid(in_valid), .in_sof(in_sof), .in_r(in_r), .in_g(in_g), .in_b(in_b),
        .cfg_threshold(cfg_threshold), .cfg_invert(cfg_invert),
        .cfg_a1(cfg_a1), .cfg_a2(cfg_a2), .cfg_b1(cfg_b1), .cfg_b2(cfg_b2), .cfg_b3(cfg_b3),
        .cfg_cu(cfg_cu), .cfg_cv(cfg_cv), .rd_bank(rd_bank),
        .buf_free(buf_free), .overflow(overflow), .busy(busy),
        .view_done(view_done), .clear_busy(clear_busy),
        .rd_clk(sclk), .rd_addr(grid_addr), .rd_data(grid_data)
    );

    // Status bits are registered here so the SPI-side synchronizers see clean flops
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st_buf_free   <= 1'b0;
            st_overflow   <= 1'b0;
            st_busy       <= 1'b0;
            st_clear_busy <= 1'b0;
        end else begin
            st_buf_free   <= buf_free & ~frame_active & fifo_empty;
            st_overflow   <= overflow | parse_err;
            st_busy       <= busy;
            st_clear_busy <= clear_busy;
        end
    end

    // Readback toggle into the core clock: 2-flop synchronizer, then edge detect
    reg rb_sync1, rb_sync2, rb_sync3;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rb_sync1 <= 1'b0;
            rb_sync2 <= 1'b0;
            rb_sync3 <= 1'b0;
        end else begin
            rb_sync1 <= rb_toggle;
            rb_sync2 <= rb_sync1;
            rb_sync3 <= rb_sync2;
        end
    end

    wire rb_done = rb_sync2 ^ rb_sync3;

    // Indicators: running from START_SCAN until the Pi has read the whole grid, then done
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ind_running <= 1'b0;
            ind_done    <= 1'b0;
        end else if (scan_clear) begin
            ind_running <= 1'b1;
            ind_done    <= 1'b0;
        end else if (rb_done) begin
            ind_running <= 1'b0;
            ind_done    <= 1'b1;
        end
    end

    assign ind_error = st_overflow;

endmodule

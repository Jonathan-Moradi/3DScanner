module cmd_decoder (
    input  wire               clk,
    input  wire               rst_n,
    // Bytes from the async FIFO (show-ahead)
    input  wire [7:0]         fifo_data,
    input  wire               fifo_empty,
    output wire               fifo_rd_en,
    // SPI chip select pin, asynchronous to clk
    input  wire               cs_n,
    // From the 3D core
    input  wire               core_busy,
    input  wire               clear_busy,
    input  wire               rd_bank,
    // To the 3D core
    output reg                scan_clear,
    output reg                in_valid,
    output reg                in_sof,
    output reg  [7:0]         in_r,
    output reg  [7:0]         in_g,
    output reg  [7:0]         in_b,
    output reg  [7:0]         cfg_threshold,
    output reg                cfg_invert,
    output wire signed [17:0] cfg_a1,
    output wire signed [17:0] cfg_a2,
    output wire signed [17:0] cfg_b1,
    output wire signed [17:0] cfg_b2,
    output wire signed [17:0] cfg_b3,
    output wire signed [24:0] cfg_cu,
    output wire signed [24:0] cfg_cv,
    // Status
    output wire               frame_active,
    output reg                parse_err
);

    localparam CMD_FRAME  = 8'h01;
    localparam CMD_CONFIG = 8'h02;
    localparam CMD_START  = 8'h03;

    localparam IDLE       = 3'd0;
    localparam CONFIG     = 3'd1;
    localparam HEADER     = 3'd2;
    localparam PIXELS     = 3'd3;
    localparam CLEAR_WAIT = 3'd4;
    localparam WAIT_END   = 3'd5;

    reg [2:0] state;

    // Chip select into the clock domain, then end of packet:
    // chip select high and the FIFO empty for 4 clocks in a row (stays set until either changes)
    reg       cs_sync1, cs_sync2;
    reg [2:0] quiet_cnt;
    wire      quiet = cs_sync2 & fifo_empty;
    wire      eop   = quiet & (quiet_cnt >= 3'd3);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cs_sync1  <= 1'b1;
            cs_sync2  <= 1'b1;
            quiet_cnt <= 3'd0;
        end else begin
            cs_sync1 <= cs_n;
            cs_sync2 <= cs_sync1;
            if (!quiet)
                quiet_cnt <= 3'd0;
            else if (quiet_cnt != 3'd4)
                quiet_cnt <= quiet_cnt + 3'd1;
        end
    end

    // One byte per clock whenever the FIFO has one, except while waiting to clear
    assign fifo_rd_en = ~fifo_empty & (state != CLEAR_WAIT);
    wire   [7:0] byte_in = fifo_data;

    // Two coefficient sets: one is written by the incoming frame, the other is read
    // by the view being carved (selected by the mask buffer's rd_bank)
    reg  [17:0] a1 [0:1];
    reg  [17:0] a2 [0:1];
    reg  [17:0] b1 [0:1];
    reg  [17:0] b2 [0:1];
    reg  [17:0] b3 [0:1];
    reg  [24:0] cu [0:1];
    reg  [24:0] cv [0:1];
    reg         wr_sel;

    assign cfg_a1 = a1[rd_bank];
    assign cfg_a2 = a2[rd_bank];
    assign cfg_b1 = b1[rd_bank];
    assign cfg_b2 = b2[rd_bank];
    assign cfg_b3 = b3[rd_bank];
    assign cfg_cu = cu[rd_bank];
    assign cfg_cv = cv[rd_bank];

    // Header: 23 bytes, most significant byte first
    reg  [175:0] hdr;
    reg  [4:0]   hdr_cnt;
    wire [183:0] hdr_full = {hdr, byte_in};

    reg          cfg_cnt;
    reg  [1:0]   rgb_cnt;
    reg  [13:0]  pix_cnt;
    reg  [7:0]   r_q, g_q;

    // frame_active stays high for 8 clocks after a frame ends, so the last pixels
    // have passed the silhouette extractor and reached the mask buffer
    reg          in_frame;
    reg  [3:0]   hold_cnt;
    assign frame_active = in_frame | (hold_cnt != 4'd0);

    // START_SCAN waits until the core has been idle for 8 clocks in a row
    reg  [3:0]   idle_cnt;
    wire         core_idle = ~core_busy & ~clear_busy & ~frame_active;

    // Data registers: no reset, only meaningful when the state machine or in_valid says so
    always @(posedge clk) begin
        if (state == HEADER && fifo_rd_en)
            hdr <= hdr_full[175:0];
        if (state == PIXELS && fifo_rd_en) begin
            if (rgb_cnt == 2'd0)
                r_q <= byte_in;
            if (rgb_cnt == 2'd1)
                g_q <= byte_in;
            if (rgb_cnt == 2'd2) begin
                in_r <= r_q;
                in_g <= g_q;
                in_b <= byte_in;
            end
        end
    end

    integer s;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= IDLE;
            scan_clear    <= 1'b0;
            in_valid      <= 1'b0;
            in_sof        <= 1'b0;
            cfg_threshold <= 8'd128;
            cfg_invert    <= 1'b0;
            parse_err     <= 1'b0;
            wr_sel        <= 1'b0;
            in_frame      <= 1'b0;
            hold_cnt      <= 4'd0;
            idle_cnt      <= 4'd0;
            hdr_cnt       <= 5'd0;
            cfg_cnt       <= 1'b0;
            rgb_cnt       <= 2'd0;
            pix_cnt       <= 14'd0;
            for (s = 0; s < 2; s = s + 1) begin
                a1[s] <= 18'd0;
                a2[s] <= 18'd0;
                b1[s] <= 18'd0;
                b2[s] <= 18'd0;
                b3[s] <= 18'd0;
                cu[s] <= 25'd0;
                cv[s] <= 25'd0;
            end
        end else begin
            scan_clear <= 1'b0;
            in_valid   <= 1'b0;
            in_sof     <= 1'b0;
            if (hold_cnt != 4'd0)
                hold_cnt <= hold_cnt - 4'd1;

            case (state)
                IDLE: begin
                    if (fifo_rd_en) begin
                        if (byte_in == CMD_FRAME) begin
                            state    <= HEADER;
                            hdr_cnt  <= 5'd0;
                            in_frame <= 1'b1;
                        end else if (byte_in == CMD_CONFIG) begin
                            state   <= CONFIG;
                            cfg_cnt <= 1'b0;
                        end else if (byte_in == CMD_START) begin
                            state    <= CLEAR_WAIT;
                            idle_cnt <= 4'd0;
                        end else begin
                            parse_err <= 1'b1;
                            state     <= WAIT_END;
                        end
                    end
                end

                CONFIG: begin
                    if (eop) begin
                        parse_err <= 1'b1;
                        state     <= IDLE;
                    end else if (fifo_rd_en) begin
                        if (!cfg_cnt) begin
                            cfg_threshold <= byte_in;
                            cfg_cnt       <= 1'b1;
                        end else begin
                            cfg_invert <= byte_in[0];
                            state      <= WAIT_END;
                        end
                    end
                end

                HEADER: begin
                    if (eop) begin
                        parse_err <= 1'b1;
                        in_frame  <= 1'b0;
                        hold_cnt  <= 4'd8;
                        state     <= IDLE;
                    end else if (fifo_rd_en) begin
                        hdr_cnt <= hdr_cnt + 5'd1;
                        if (hdr_cnt == 5'd22) begin
                            a1[wr_sel] <= hdr_full[177:160];
                            a2[wr_sel] <= hdr_full[153:136];
                            b1[wr_sel] <= hdr_full[129:112];
                            b2[wr_sel] <= hdr_full[105:88];
                            b3[wr_sel] <= hdr_full[81:64];
                            cu[wr_sel] <= hdr_full[56:32];
                            cv[wr_sel] <= hdr_full[24:0];
                            rgb_cnt    <= 2'd0;
                            pix_cnt    <= 14'd0;
                            state      <= PIXELS;
                        end
                    end
                end

                PIXELS: begin
                    if (eop) begin
                        parse_err <= 1'b1;
                        in_frame  <= 1'b0;
                        hold_cnt  <= 4'd8;
                        state     <= IDLE;
                    end else if (fifo_rd_en) begin
                        if (rgb_cnt == 2'd0) begin
                            rgb_cnt <= 2'd1;
                        end else if (rgb_cnt == 2'd1) begin
                            rgb_cnt <= 2'd2;
                        end else begin
                            in_valid <= 1'b1;
                            in_sof   <= (pix_cnt == 14'd0);
                            rgb_cnt  <= 2'd0;
                            pix_cnt  <= pix_cnt + 14'd1;
                            if (pix_cnt == 14'd16383) begin
                                wr_sel   <= ~wr_sel;
                                in_frame <= 1'b0;
                                hold_cnt <= 4'd8;
                                state    <= WAIT_END;
                            end
                        end
                    end
                end

                CLEAR_WAIT: begin
                    if (!core_idle)
                        idle_cnt <= 4'd0;
                    else if (idle_cnt == 4'd7) begin
                        scan_clear <= 1'b1;
                        parse_err  <= 1'b0;
                        wr_sel     <= 1'b0;
                        state      <= WAIT_END;
                    end else
                        idle_cnt <= idle_cnt + 4'd1;
                end

                WAIT_END: begin
                    // The command is complete; anything else in this packet is an error
                    if (eop)
                        state <= IDLE;
                    else if (fifo_rd_en)
                        parse_err <= 1'b1;
                end

                default: state <= IDLE;
            endcase
        end
    end

endmodule

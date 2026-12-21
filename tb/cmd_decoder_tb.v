`timescale 1ns / 1ps

module cmd_decoder_tb;

    reg         clk = 0;
    reg         rst_n = 0;
    reg  [7:0]  fifo_data = 0;
    reg         fifo_empty = 1;
    wire        fifo_rd_en;
    reg         cs_n = 1;
    reg         core_busy = 0;
    reg         clear_busy = 0;
    reg         rd_bank = 0;
    wire        scan_clear;
    wire        in_valid, in_sof;
    wire [7:0]  in_r, in_g, in_b;
    wire [7:0]  cfg_threshold;
    wire        cfg_invert;
    wire signed [17:0] cfg_a1, cfg_a2, cfg_b1, cfg_b2, cfg_b3;
    wire signed [24:0] cfg_cu, cfg_cv;
    wire        frame_active;
    wire        parse_err;

    cmd_decoder dut (
        .clk(clk), .rst_n(rst_n),
        .fifo_data(fifo_data), .fifo_empty(fifo_empty), .fifo_rd_en(fifo_rd_en),
        .cs_n(cs_n), .core_busy(core_busy), .clear_busy(clear_busy), .rd_bank(rd_bank),
        .scan_clear(scan_clear), .in_valid(in_valid), .in_sof(in_sof),
        .in_r(in_r), .in_g(in_g), .in_b(in_b),
        .cfg_threshold(cfg_threshold), .cfg_invert(cfg_invert),
        .cfg_a1(cfg_a1), .cfg_a2(cfg_a2), .cfg_b1(cfg_b1), .cfg_b2(cfg_b2), .cfg_b3(cfg_b3),
        .cfg_cu(cfg_cu), .cfg_cv(cfg_cv),
        .frame_active(frame_active), .parse_err(parse_err)
    );

    always #5 clk = ~clk;   // 100 MHz

    integer errors = 0;
    integer cycle  = 0;

    // ---------------- the Pi and the FIFO, in one clocked block ----------------
    // A test task fills pkt[] and sets send_len; this block then pushes the bytes into
    // a show-ahead queue with random gaps (gap_max), keeps chip select low while it does,
    // and raises it a few clocks after the last byte. The decoder reads the queue head.
    reg  [7:0]  pkt [0:65535];
    integer     send_len = 0;
    integer     send_ptr = 0;
    integer     gap_max  = 3;
    integer     gap      = 0;
    integer     tail_wait = 0;
    reg         sending = 0;

    reg  [7:0]  q [0:65535];
    integer     q_head = 0;
    integer     q_tail = 0;

    reg  [31:0] lcg = 32'd11;
    event       tick;

    function [31:0] lcg_next(input [31:0] x);
        lcg_next = x * 32'd1103515245 + 32'd12345;
    endfunction

    always @(posedge clk) begin
        cycle = cycle + 1;

        if (fifo_rd_en) begin
            if (fifo_empty) begin
                errors = errors + 1;
                $display("ERROR at %0t: fifo_rd_en while the FIFO is empty", $time);
            end
            q_head = q_head + 1;
        end

        if (sending) begin
            if (send_ptr < send_len) begin
                if (gap == 0) begin
                    q[q_tail % 65536] = pkt[send_ptr];
                    q_tail   = q_tail + 1;
                    send_ptr = send_ptr + 1;
                    lcg      = lcg_next(lcg);
                    gap      = (gap_max == 0) ? 0 : lcg[18:16] % (gap_max + 1);
                end else
                    gap = gap - 1;
            end else if (tail_wait > 0)
                tail_wait = tail_wait - 1;
            else begin
                sending = 0;
                cs_n   <= 1'b1;
            end
        end

        fifo_empty <= (q_head == q_tail);
        fifo_data  <= q[q_head % 65536];
        -> tick;
    end

    // ---------------- the 3D core model ----------------
    // clear_busy follows scan_clear for 50 clocks; core_busy and rd_bank are set by the test
    reg  core_busy_req = 0;
    reg  rd_bank_req   = 0;
    integer clr_left   = 0;

    always @(posedge clk) begin
        if (scan_clear)
            clr_left = 50;
        else if (clr_left > 0)
            clr_left = clr_left - 1;
        clear_busy <= (clr_left > 0) || scan_clear;
        core_busy  <= core_busy_req;
        rd_bank    <= rd_bank_req;
    end

    // ---------------- output checkers ----------------
    // Pixels: compared with the frame that is being sent
    reg  [7:0]  exp_pix [0:49151];
    reg         check_pix = 1;   // off only while a reset scrambles a frame on purpose
    integer     pix_seen = 0;
    integer     frames_done = 0;

    always @(posedge clk) begin
        if (in_valid && check_pix) begin
            if (pix_seen >= 16384) begin
                errors = errors + 1;
                $display("ERROR at %0t: more than 16384 pixels in one frame", $time);
            end else begin
                if (in_r !== exp_pix[3 * pix_seen] || in_g !== exp_pix[3 * pix_seen + 1] || in_b !== exp_pix[3 * pix_seen + 2]) begin
                    errors = errors + 1;
                    if (errors < 10)
                        $display("ERROR at %0t: pixel %0d = %h %h %h, expected %h %h %h", $time, pix_seen,
                                 in_r, in_g, in_b, exp_pix[3 * pix_seen], exp_pix[3 * pix_seen + 1], exp_pix[3 * pix_seen + 2]);
                end
                if (in_sof !== (pix_seen == 0)) begin
                    errors = errors + 1;
                    $display("ERROR at %0t: in_sof = %b on pixel %0d", $time, in_sof, pix_seen);
                end
            end
            pix_seen = pix_seen + 1;
            if (pix_seen == 16384) begin
                frames_done = frames_done + 1;
                fa_left = 7;
            end
        end else if (in_sof && !in_valid) begin
            errors = errors + 1;
            $display("ERROR at %0t: in_sof without in_valid", $time);
        end
    end

    // scan_clear: only after the core has been idle for at least 8 clocks
    integer idle_run = 0;
    integer clears   = 0;

    always @(posedge clk) begin
        if (scan_clear) begin
            clears = clears + 1;
            if (idle_run < 8) begin
                errors = errors + 1;
                $display("ERROR at %0t: scan_clear after only %0d idle clocks", $time, idle_run);
            end
        end
        if (!core_busy && !clear_busy && !frame_active)
            idle_run = idle_run + 1;
        else
            idle_run = 0;
    end

    // frame_active must cover every pixel and stay high for the next 7 clocks after the last one
    integer fa_left = 0;
    always @(posedge clk) begin
        if (fa_left > 0) begin
            if (!frame_active) begin
                errors = errors + 1;
                $display("ERROR at %0t: frame_active dropped too early after a frame", $time);
            end
            fa_left = fa_left - 1;
        end
        if (in_valid && !frame_active) begin
            errors = errors + 1;
            $display("ERROR at %0t: pixel sent while frame_active = 0", $time);
        end
    end

    // ---------------- helpers ----------------
    // Stimulus changes happen on the falling edge, so no rising-edge block can race with them
    task send_packet(input integer len);
        begin
            @(negedge clk);
            send_len  = len;
            send_ptr  = 0;
            gap       = 0;
            tail_wait = 2;
            sending   = 1;
            cs_n      = 1'b0;
            while (sending) @(tick);
            repeat (100) @(tick);   // chip select high for 1 us between packets
        end
    endtask

    task wait_clocks(input integer n);
        begin
            repeat (n) @(tick);
        end
    endtask

    task check(input cond, input [8*64-1:0] what);
        begin
            if (!cond) begin
                errors = errors + 1;
                $display("ERROR at %0t: %0s", $time, what);
            end
        end
    endtask

    // FRAME packet: command, 23-byte header, 49,152 pixel bytes (or fewer when cut short)
    task make_frame(input integer a1, input integer a2, input integer b1v, input integer b2v,
                    input integer b3v, input integer cu, input integer cv, input integer n_pix_bytes);
        integer i;
        reg [31:0] r;
        begin
            pkt[0]  = 8'h01;
            pkt[1]  = a1[23:16];  pkt[2]  = a1[15:8];  pkt[3]  = a1[7:0];
            pkt[4]  = a2[23:16];  pkt[5]  = a2[15:8];  pkt[6]  = a2[7:0];
            pkt[7]  = b1v[23:16]; pkt[8]  = b1v[15:8]; pkt[9]  = b1v[7:0];
            pkt[10] = b2v[23:16]; pkt[11] = b2v[15:8]; pkt[12] = b2v[7:0];
            pkt[13] = b3v[23:16]; pkt[14] = b3v[15:8]; pkt[15] = b3v[7:0];
            pkt[16] = cu[31:24];  pkt[17] = cu[23:16]; pkt[18] = cu[15:8];  pkt[19] = cu[7:0];
            pkt[20] = cv[31:24];  pkt[21] = cv[23:16]; pkt[22] = cv[15:8];  pkt[23] = cv[7:0];
            r = lcg;
            for (i = 0; i < 49152; i = i + 1) begin
                r = lcg_next(r);
                exp_pix[i]  = r[23:16];
                pkt[24 + i] = r[23:16];
            end
            lcg = r;
            pix_seen = 0;
        end
    endtask

    task check_coefs(input bank, input integer a1, input integer a2, input integer b1v, input integer b2v,
                     input integer b3v, input integer cu, input integer cv);
        begin
            @(negedge clk);
            rd_bank_req = bank;
            wait_clocks(3);
            if (cfg_a1 !== a1 || cfg_a2 !== a2 || cfg_b1 !== b1v || cfg_b2 !== b2v || cfg_b3 !== b3v ||
                cfg_cu !== cu || cfg_cv !== cv) begin
                errors = errors + 1;
                $display("ERROR at %0t: coefficient set %0d = %0d %0d %0d %0d %0d %0d %0d", $time, bank,
                         cfg_a1, cfg_a2, cfg_b1, cfg_b2, cfg_b3, cfg_cu, cfg_cv);
            end
        end
    endtask

    integer t0, fr0;

    initial begin
        #100;
        rst_n = 1;
        wait_clocks(5);

        // 1. CONFIG
        pkt[0] = 8'h02; pkt[1] = 8'h64; pkt[2] = 8'h01;
        send_packet(3);
        check(cfg_threshold == 8'h64 && cfg_invert == 1'b1, "CONFIG not applied");
        check(parse_err == 1'b0, "parse_err after a valid CONFIG");
        $display("  CONFIG: threshold %0d, invert %0d", cfg_threshold, cfg_invert);

        // 2. START_SCAN with the core idle
        pkt[0] = 8'h03;
        send_packet(1);
        check(clears == 1, "START_SCAN did not clear");
        $display("  START_SCAN with the core idle: %0d clear", clears);

        // 3. Two frames: coefficients go into set 0, then set 1
        make_frame(14746, 0, 0, -15367, 3816, 1040384, 1040384, 49152);
        send_packet(24 + 49152);
        check(frames_done == 1, "frame 1: wrong pixel count");
        make_frame(-5000, -131072, 131071, -1, 7, -16777216, 16777215, 49152);
        send_packet(24 + 49152);
        check(frames_done == 2, "frame 2: wrong pixel count");
        check_coefs(0, 14746, 0, 0, -15367, 3816, 1040384, 1040384);
        check_coefs(1, -5000, -131072, 131071, -1, 7, -16777216, 16777215);
        check(parse_err == 1'b0, "parse_err after valid frames");
        $display("  two frames: 2 x 16384 pixels, coefficient sets 0 and 1 (including min and max values)");

        // 4. A third frame overwrites set 0; set 1 is untouched
        make_frame(1, 2, 3, 4, 5, 6, 7, 49152);
        send_packet(24 + 49152);
        check_coefs(0, 1, 2, 3, 4, 5, 6, 7);
        check_coefs(1, -5000, -131072, 131071, -1, 7, -16777216, 16777215);
        $display("  third frame goes back to set 0");

        // 5. frame_active: still high 8 clocks after the last pixel, low afterwards (checked above
        //    for every pixel); here only that it is low between packets
        check(frame_active == 1'b0, "frame_active high between packets");

        // 6. START_SCAN while the core is busy: the clear waits
        @(negedge clk);
        core_busy_req = 1;
        pkt[0] = 8'h03; pkt[1] = 8'hAA;
        fork
            send_packet(2);
            begin
                wait_clocks(300);
                check(clears == 1, "START_SCAN cleared while the core was busy");
                @(negedge clk);
                core_busy_req = 0;
            end
        join
        wait_clocks(30);
        check(clears == 2, "START_SCAN did not clear after the core went idle");
        check(parse_err == 1'b1, "extra byte after START_SCAN not flagged");
        $display("  START_SCAN while busy: waited, then cleared; extra byte flagged afterwards");

        // 7. After a clear the next frame goes to set 0 again
        make_frame(9, 9, 9, 9, 9, 9, 9, 49152);
        send_packet(24 + 49152);
        check_coefs(0, 9, 9, 9, 9, 9, 9, 9);
        $display("  after a clear, the next frame uses set 0");

        // 8. Frame cut short: error, then a normal packet works
        pkt[0] = 8'h03;
        send_packet(1);
        check(parse_err == 1'b0, "parse_err not cleared before the short frame");
        fr0 = frames_done;
        make_frame(8, 8, 8, 8, 8, 8, 8, 1000);
        send_packet(24 + 1000);
        check(parse_err == 1'b1, "short frame did not set parse_err");
        check(frames_done == fr0, "short frame counted as complete");
        pkt[0] = 8'h02; pkt[1] = 8'h20; pkt[2] = 8'h00;
        send_packet(3);
        check(cfg_threshold == 8'h20 && cfg_invert == 1'b0, "CONFIG after a short frame not applied");
        $display("  frame cut short: error flag, next packet in step");

        // 9. START_SCAN clears the error flag
        pkt[0] = 8'h03;
        send_packet(1);
        check(parse_err == 1'b0, "START_SCAN did not clear parse_err");

        // 10. Packet too long: extra bytes ignored, error flag
        pkt[0] = 8'h02; pkt[1] = 8'h30; pkt[2] = 8'h01; pkt[3] = 8'h01; pkt[4] = 8'h03;
        send_packet(5);
        check(cfg_threshold == 8'h30, "CONFIG in a long packet not applied");
        check(parse_err == 1'b1, "long packet did not set parse_err");
        check(clears == 4, "byte inside a long packet acted as a command");
        $display("  packet too long: extra bytes ignored, error flag");

        // 11. Unknown command: the rest is ignored, even bytes that look like commands
        pkt[0] = 8'h03;
        send_packet(1);
        pkt[0] = 8'h55; pkt[1] = 8'h02; pkt[2] = 8'h99; pkt[3] = 8'h00;
        send_packet(4);
        check(parse_err == 1'b1, "unknown command did not set parse_err");
        check(cfg_threshold == 8'h30, "bytes after an unknown command acted as CONFIG");
        pkt[0] = 8'h55; pkt[1] = 8'h03;
        send_packet(2);
        check(clears == 5, "byte after an unknown command acted as START_SCAN");
        $display("  unknown command: packet ignored, error flag");

        // 12. Empty packet: no error
        pkt[0] = 8'h03;
        send_packet(1);
        send_packet(0);
        check(parse_err == 1'b0, "empty packet set parse_err");
        $display("  empty packet: no error");

        // 13. Frame with no gaps between bytes (one byte per clock)
        gap_max = 0;
        make_frame(5, 5, 5, 5, 5, 5, 5, 49152);
        send_packet(24 + 49152);
        check(parse_err == 1'b0, "back-to-back frame set parse_err");
        gap_max = 3;
        $display("  frame at one byte per clock");

        // 14. Reset in the middle of a frame, then normal traffic
        make_frame(4, 4, 4, 4, 4, 4, 4, 49152);
        fork
            send_packet(24 + 49152);
            begin
                wait_clocks(20000);
                @(negedge clk);
                check_pix = 0;
                rst_n = 0;
                @(negedge clk);
                rst_n = 1;
            end
        join
        pkt[0] = 8'h03;
        send_packet(1);
        pkt[0] = 8'h02; pkt[1] = 8'h77; pkt[2] = 8'h00;
        send_packet(3);
        check_pix = 1;
        check(cfg_threshold == 8'h77 && parse_err == 1'b0, "decoder did not recover after reset");
        $display("  reset in the middle of a frame, then normal traffic");

        $display("Frames received: %0d, clears: %0d", frames_done, clears);
        if (errors == 0)
            $display("TEST PASSED: 0 errors");
        else
            $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

    initial begin
        #50000000;
        $display("ERROR: timeout");
        $display("TEST FAILED");
        $finish;
    end

endmodule

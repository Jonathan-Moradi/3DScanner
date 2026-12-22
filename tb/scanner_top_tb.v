`timescale 1ns / 1ps

// Milestone B: the full design, driven over SPI by a model of the Raspberry Pi.
// OBJECT: 0 = mug, 1 = upright ring, 2 = off-center sphere.
// SPI runs at 10 MHz for commands and status, 25 MHz for frames and grid reads.
// Every SPI edge sits 2.5 ns away from the core clock edges, so no simulator ever
// has to choose an order between the two clocks.
module scanner_top_tb;

    parameter OBJECT = 0;
    parameter VIEWS  = 18;   // fewer views only for quick debug runs

    reg  clk = 0;
    reg  rst_n = 0;
    reg  sclk = 0;
    reg  cs_n = 1;
    reg  mosi = 0;
    wire miso, miso_oe;
    wire ind_running, ind_done, ind_error;

    always #5 clk = ~clk;   // 100 MHz

    scanner_top dut (
        .clk(clk), .rst_n(rst_n),
        .sclk(sclk), .cs_n(cs_n), .mosi(mosi), .miso(miso), .miso_oe(miso_oe),
        .ind_running(ind_running), .ind_done(ind_done), .ind_error(ind_error)
    );

    localparam integer CU = 1040384;   // 63.5 * 16384
    localparam integer CV = 1040384;

    integer errors = 0;

    // ---------------- the test objects (same as Milestone A) ----------------
    reg     truth [0:262143];
    integer slist [0:524287];
    integer scount, tcount;

    function in_object(input integer obj, input real x, input real y, input real z);
        real bx, hx, hy, d, r;
        begin
            case (obj)
            0: begin
                bx = x + 0.14;
                hx = bx - 0.63;
                hy = y + 0.02;
                d  = hx * hx + hy * hy;
                in_object = ((bx * bx + z * z <= 0.2116) && y >= -0.78 && y <= 0.66) ||
                            (d >= 0.0225 && d <= 0.0841 && z <= 0.09 && z >= -0.09 && bx > 0.36);
            end
            1: begin
                r = x * x + y * y;
                in_object = (r >= 0.2025 && r <= 0.5625 && z >= -0.15 && z <= 0.15);
            end
            default: begin
                d = (x - 0.3) * (x - 0.3) + (y - 0.6) * (y - 0.6) + (z + 0.25) * (z + 0.25);
                in_object = (d <= 0.2025);
            end
            endcase
        end
    endfunction

    task build_object(input integer obj);
        integer i, j, k;
        begin
            scount = 0;
            tcount = 0;
            for (k = -32; k < 96; k = k + 1)
                for (j = -32; j < 96; j = j + 1)
                    for (i = -32; i < 96; i = i + 1)
                        if (in_object(obj, (i + 0.5) / 32.0 - 1.0, (j + 0.5) / 32.0 - 1.0, (k + 0.5) / 32.0 - 1.0)) begin
                            slist[scount] = ((k + 32) * 128 + (j + 32)) * 128 + (i + 32);
                            scount = scount + 1;
                        end
            for (i = 0; i < 262144; i = i + 1) truth[i] = 0;
            for (i = 0; i < scount; i = i + 1)
                if (slist[i] % 128 >= 32 && slist[i] % 128 < 96 &&
                    (slist[i] / 128) % 128 >= 32 && (slist[i] / 128) % 128 < 96 &&
                    slist[i] / 16384 >= 32 && slist[i] / 16384 < 96) begin
                    truth[(slist[i] / 16384 - 32) * 4096 + ((slist[i] / 128) % 128 - 32) * 64 + slist[i] % 128 - 32] = 1;
                    tcount = tcount + 1;
                end
        end
    endtask

    // ---------------- coefficients for view k of 18 ----------------
    integer c_a1, c_a2, c_b1, c_b2, c_b3;
    task get_view(input integer k);
        begin
            case (k)
            0:  begin c_a1 = 14746; c_a2 = 0; c_b1 = 0; c_b2 = -14243; c_b3 = 3816; end
            1:  begin c_a1 = 13856; c_a2 = -5043; c_b1 = 1305; c_b2 = -14243; c_b3 = 3586; end
            2:  begin c_a1 = 11296; c_a2 = -9478; c_b1 = 2453; c_b2 = -14243; c_b3 = 2924; end
            3:  begin c_a1 = 7373; c_a2 = -12770; c_b1 = 3305; c_b2 = -14243; c_b3 = 1908; end
            4:  begin c_a1 = 2561; c_a2 = -14522; c_b1 = 3758; c_b2 = -14243; c_b3 = 663; end
            5:  begin c_a1 = -2561; c_a2 = -14522; c_b1 = 3758; c_b2 = -14243; c_b3 = -663; end
            6:  begin c_a1 = -7373; c_a2 = -12770; c_b1 = 3305; c_b2 = -14243; c_b3 = -1908; end
            7:  begin c_a1 = -11296; c_a2 = -9478; c_b1 = 2453; c_b2 = -14243; c_b3 = -2924; end
            8:  begin c_a1 = -13856; c_a2 = -5043; c_b1 = 1305; c_b2 = -14243; c_b3 = -3586; end
            9:  begin c_a1 = -14746; c_a2 = 0; c_b1 = 0; c_b2 = -14243; c_b3 = -3816; end
            10: begin c_a1 = -13856; c_a2 = 5043; c_b1 = -1305; c_b2 = -14243; c_b3 = -3586; end
            11: begin c_a1 = -11296; c_a2 = 9478; c_b1 = -2453; c_b2 = -14243; c_b3 = -2924; end
            12: begin c_a1 = -7373; c_a2 = 12770; c_b1 = -3305; c_b2 = -14243; c_b3 = -1908; end
            13: begin c_a1 = -2561; c_a2 = 14522; c_b1 = -3758; c_b2 = -14243; c_b3 = -663; end
            14: begin c_a1 = 2561; c_a2 = 14522; c_b1 = -3758; c_b2 = -14243; c_b3 = 663; end
            15: begin c_a1 = 7373; c_a2 = 12770; c_b1 = -3305; c_b2 = -14243; c_b3 = 1908; end
            16: begin c_a1 = 11296; c_a2 = 9478; c_b1 = -2453; c_b2 = -14243; c_b3 = 2924; end
            default: begin c_a1 = 13856; c_a2 = 5043; c_b1 = -1305; c_b2 = -14243; c_b3 = 3586; end
            endcase
        end
    endtask

    // ---------------- one camera frame and the reference model ----------------
    reg mask_img [0:16383];
    task make_frame;
        integer t, n, i, j, k, us, vs, eu, ev, du, dv;
        begin
            for (t = 0; t < 16384; t = t + 1) mask_img[t] = 0;
            for (t = 0; t < scount; t = t + 1) begin
                n = slist[t];
                i = n % 128 - 32; j = (n / 128) % 128 - 32; k = n / 16384 - 32;
                us = CU + c_a1 * (2 * i - 63) + c_a2 * (2 * k - 63) + 8192;
                vs = CV + c_b1 * (2 * i - 63) + c_b2 * (2 * j - 63) + c_b3 * (2 * k - 63) + 8192;
                eu = us >>> 14;
                ev = vs >>> 14;
                for (du = -1; du <= 1; du = du + 1)
                    for (dv = -1; dv <= 1; dv = dv + 1)
                        if (eu + du >= 0 && eu + du <= 127 && ev + dv >= 0 && ev + dv <= 127)
                            mask_img[(ev + dv) * 128 + eu + du] = 1;
            end
        end
    endtask

    reg ref_grid [0:262143];
    task ref_carve;
        integer n, i, j, k, us, vs;
        begin
            for (n = 0; n < 262144; n = n + 1)
                if (ref_grid[n]) begin
                    i = n % 64; j = (n / 64) % 64; k = n / 4096;
                    us = CU + c_a1 * (2 * i - 63) + c_a2 * (2 * k - 63) + 8192;
                    vs = CV + c_b1 * (2 * i - 63) + c_b2 * (2 * j - 63) + c_b3 * (2 * k - 63) + 8192;
                    if (us < 0 || us >= 2097152 || vs < 0 || vs >= 2097152)
                        ref_grid[n] = 0;
                    else if (!mask_img[(vs >>> 14) * 128 + (us >>> 14)])
                        ref_grid[n] = 0;
                end
        end
    endtask

    // ---------------- the Raspberry Pi: SPI master, mode 0, MSB first ----------------
    localparam real HALF_CMD  = 50.0;   // 10 MHz
    localparam real HALF_DATA = 20.0;   // 25 MHz
    localparam integer CS_GAP = 1000;   // chip select high between packets, ns
    real half = HALF_CMD;

    task cs_low;
        begin
            cs_n = 0;
            #(half);
        end
    endtask

    task cs_high;
        begin
            #(half);
            cs_n = 1;
            #(CS_GAP);
        end
    endtask

    task xfer(input [7:0] tx, output [7:0] rx);
        integer b;
        begin
            for (b = 7; b >= 0; b = b - 1) begin
                mosi = tx[b];
                #(half);
                sclk = 1;
                rx[b] = miso;
                #(half);
                sclk = 0;
            end
        end
    endtask

    reg [7:0] rx;
    reg [7:0] status;

    task read_status;
        begin
            half = HALF_CMD;
            cs_low;
            xfer(8'h10, rx);
            xfer(8'h00, status);
            cs_high;
            if (status[7:4] !== 4'hA) begin
                errors = errors + 1;
                $display("ERROR at %0.1f ns: status byte %h does not start with A", $realtime, status);
            end
        end
    endtask

    task send_short(input integer n, input [7:0] b0, input [7:0] b1, input [7:0] b2);
        begin
            half = HALF_CMD;
            cs_low;
            xfer(b0, rx);
            if (n > 1) xfer(b1, rx);
            if (n > 2) xfer(b2, rx);
            cs_high;
        end
    endtask

    task put24(input integer v);
        reg [31:0] w;
        begin
            w = v;
            xfer(w[23:16], rx); xfer(w[15:8], rx); xfer(w[7:0], rx);
        end
    endtask

    task put32(input integer v);
        reg [31:0] w;
        begin
            w = v;
            xfer(w[31:24], rx); xfer(w[23:16], rx); xfer(w[15:8], rx); xfer(w[7:0], rx);
        end
    endtask

    // FRAME: command, 23-byte header (a1 a2 b1 b2 b3 in 3 bytes, cu cv in 4), 16384 RGB pixels
    task send_frame;
        integer p;
        begin
            half = HALF_DATA;
            cs_low;
            xfer(8'h01, rx);
            put24(c_a1); put24(c_a2);
            put24(c_b1); put24(c_b2); put24(c_b3);
            put32(CU); put32(CV);
            for (p = 0; p < 16384; p = p + 1) begin
                if (mask_img[p]) begin xfer(8'd220, rx); xfer(8'd120, rx); xfer(8'd60, rx); end   // orange object
                else             begin xfer(8'd20,  rx); xfer(8'd24,  rx); xfer(8'd30, rx); end   // dark background
            end
            cs_high;
        end
    endtask

    // Grid read: n_bytes data bytes after the command. Chip select goes high after them,
    // so n_bytes < 32768 is an aborted read.
    reg got [0:262143];
    task read_grid(input integer n_bytes);
        integer d, b;
        begin
            half = HALF_DATA;
            cs_low;
            xfer(8'h11, rx);
            for (d = 0; d < n_bytes; d = d + 1) begin
                xfer(8'h00, rx);
                for (b = 0; b < 8; b = b + 1)
                    got[(d / 512) * 4096 + ((d / 8) % 64) * 64 + 8 * (d % 8) + b] = rx[b];
            end
            cs_high;
        end
    endtask

    // ---------------- checks ----------------
    task expect_status(input [7:0] exp, input [8*40-1:0] what);
        begin
            read_status;
            if (status !== exp) begin
                errors = errors + 1;
                $display("ERROR at %0.1f ns: %0s: status %h, expected %h", $realtime, what, status, exp);
            end
        end
    endtask

    task expect_ind(input r, input d, input e, input [8*40-1:0] what);
        begin
            if (ind_running !== r || ind_done !== d || ind_error !== e) begin
                errors = errors + 1;
                $display("ERROR at %0.1f ns: %0s: running/done/error = %b%b%b, expected %b%b%b",
                         $realtime, what, ind_running, ind_done, ind_error, r, d, e);
            end
        end
    endtask

    // Core clock monitors: views carved, timeout, the status registers, the indicators
    integer cycle = 0;
    integer views_done = 0;
    reg     exp_bf = 0, exp_ov = 0, exp_b = 0, exp_cb = 0;

    always @(posedge clk) begin
        cycle = cycle + 1;
        if (rst_n) begin
            if (dut.view_done) views_done = views_done + 1;
            if (dut.st_buf_free !== exp_bf || dut.st_overflow !== exp_ov ||
                dut.st_busy !== exp_b || dut.st_clear_busy !== exp_cb) begin
                errors = errors + 1;
                $display("ERROR at %0.1f ns: status registers %b%b%b%b, expected %b%b%b%b", $realtime,
                         dut.st_clear_busy, dut.st_busy, dut.st_overflow, dut.st_buf_free, exp_cb, exp_b, exp_ov, exp_bf);
            end
            if (ind_running && ind_done) begin
                errors = errors + 1;
                $display("ERROR at %0.1f ns: running and done are both on", $realtime);
            end
        end
        exp_bf <= rst_n & dut.buf_free & ~dut.frame_active & dut.fifo_empty;
        exp_ov <= rst_n & (dut.overflow | dut.parse_err);
        exp_b  <= rst_n & dut.busy;
        exp_cb <= rst_n & dut.clear_busy;
        if (cycle > 40000000) begin
            $display("ERROR: timeout");
            $display("TEST FAILED");
            $finish;
        end
    end

    // Decision 3: with the Pi following the rules, the FIFO never fills
    integer fifo_full_seen = 0;
    always @(posedge sclk) begin
        if (dut.fifo_full) begin
            if (fifo_full_seen == 0) begin
                errors = errors + 1;
                $display("ERROR at %0.1f ns: the FIFO filled up", $realtime);
            end
            fifo_full_seen = fifo_full_seen + 1;
        end
    end

    // ---------------- 3D export ----------------
    function filled(input integer i, input integer j, input integer k);
        begin
            if (i < 0 || i > 63 || j < 0 || j > 63 || k < 0 || k > 63) filled = 0;
            else filled = got[k * 4096 + j * 64 + i];
        end
    endfunction

    task vtx(input integer f, input integer x, input integer y, input integer z);
        begin
            $fwrite(f, "%0d %0d %0d 96 126 152\n", x, y, z);
        end
    endtask

    task write_ply(input integer obj);
        integer f, n, i, j, k, faces, v;
        reg [8*32-1:0] fname;
        begin
            faces = 0;
            for (n = 0; n < 262144; n = n + 1) if (got[n]) begin
                i = n % 64; j = (n / 64) % 64; k = n / 4096;
                faces = faces + !filled(i + 1, j, k) + !filled(i - 1, j, k) + !filled(i, j + 1, k)
                              + !filled(i, j - 1, k) + !filled(i, j, k + 1) + !filled(i, j, k - 1);
            end
            case (obj)
            0:       fname = "mug_over_spi.ply";
            1:       fname = "ring_over_spi.ply";
            default: fname = "sphere_over_spi.ply";
            endcase
            f = $fopen(fname, "w");
            $fwrite(f, "ply\nformat ascii 1.0\ncomment 3DScanner: voxel grid read back over SPI\n");
            $fwrite(f, "element vertex %0d\nproperty float x\nproperty float y\nproperty float z\n", faces * 4);
            $fwrite(f, "property uchar red\nproperty uchar green\nproperty uchar blue\n");
            $fwrite(f, "element face %0d\nproperty list uchar int vertex_indices\nend_header\n", faces);
            for (n = 0; n < 262144; n = n + 1) if (got[n]) begin
                i = n % 64; j = (n / 64) % 64; k = n / 4096;
                if (!filled(i + 1, j, k)) begin vtx(f, i+1, j, k); vtx(f, i+1, j+1, k); vtx(f, i+1, j+1, k+1); vtx(f, i+1, j, k+1); end
                if (!filled(i - 1, j, k)) begin vtx(f, i, j, k); vtx(f, i, j, k+1); vtx(f, i, j+1, k+1); vtx(f, i, j+1, k); end
                if (!filled(i, j + 1, k)) begin vtx(f, i, j+1, k); vtx(f, i, j+1, k+1); vtx(f, i+1, j+1, k+1); vtx(f, i+1, j+1, k); end
                if (!filled(i, j - 1, k)) begin vtx(f, i, j, k); vtx(f, i+1, j, k); vtx(f, i+1, j, k+1); vtx(f, i, j, k+1); end
                if (!filled(i, j, k + 1)) begin vtx(f, i, j, k+1); vtx(f, i+1, j, k+1); vtx(f, i+1, j+1, k+1); vtx(f, i, j+1, k+1); end
                if (!filled(i, j, k - 1)) begin vtx(f, i, j, k); vtx(f, i, j+1, k); vtx(f, i+1, j+1, k); vtx(f, i+1, j, k); end
            end
            for (v = 0; v < faces; v = v + 1)
                $fwrite(f, "4 %0d %0d %0d %0d\n", 4 * v, 4 * v + 1, 4 * v + 2, 4 * v + 3);
            $fclose(f);
            $display("  wrote %0s (%0d faces)", fname, faces);
        end
    endtask

    // ---------------- the scan ----------------
    integer k, n, saw_clear, saw_busy;
    integer r_left, r_lost, r_extra, r_diff;

    task start_scan;
        begin
            send_short(1, 8'h03, 8'h00, 8'h00);
            saw_clear = 0;
            read_status;
            while (status[3]) begin
                saw_clear = 1;
                read_status;
            end
            if (!saw_clear) begin
                errors = errors + 1;
                $display("ERROR at %0.1f ns: clear_busy was never seen after START_SCAN", $realtime);
            end
        end
    endtask

    initial begin
        // Reset; from here every SPI edge is 2.5 ns after a core clock edge
        repeat (5) @(posedge clk);
        #2.5;
        rst_n = 1;
        #(CS_GAP);

        build_object(OBJECT);
        if (OBJECT == 0)      $display("Milestone B: mug, %0d views over SPI", VIEWS);
        else if (OBJECT == 1) $display("Milestone B: upright ring, %0d views over SPI", VIEWS);
        else                  $display("Milestone B: off-center sphere, %0d views over SPI", VIEWS);

        // 1. After reset: buffer free, nothing else
        expect_status(8'hA1, "after reset");
        expect_ind(0, 0, 0, "after reset");

        // 2. An unknown command sets the error bit
        send_short(1, 8'h55, 8'h00, 8'h00);
        expect_status(8'hA3, "after a bad command");
        expect_ind(0, 0, 1, "after a bad command");

        // 3. START_SCAN clears the error and starts the scan
        start_scan;
        expect_status(8'hA1, "after START_SCAN");
        expect_ind(1, 0, 0, "after START_SCAN");

        // 4. CONFIG: threshold 100, no invert (same as Milestone A)
        send_short(3, 8'h02, 8'd100, 8'h00);

        // 5. 18 frames, each sent when the status says a buffer is free
        for (n = 0; n < 262144; n = n + 1) ref_grid[n] = 1;
        saw_busy = 0;
        for (k = 0; k < VIEWS; k = k + 1) begin
            get_view(k);
            make_frame;
            ref_carve;
            read_status;
            if (status[2]) saw_busy = 1;
            while (!status[0]) begin
                read_status;
                if (status[2]) saw_busy = 1;
            end
            send_frame;
            $display("  frame %0d sent at %0d us", k + 1, $time / 1000);
        end

        // 6. Wait for the last view to be carved
        read_status;
        while (status[2]) begin
            saw_busy = 1;
            read_status;
        end
        if (!saw_busy) begin
            errors = errors + 1;
            $display("ERROR: the busy bit was never seen during the scan");
        end
        expect_status(8'hA1, "after the last view");
        if (views_done != VIEWS) begin
            errors = errors + 1;
            $display("ERROR: %0d views carved, expected %0d", views_done, VIEWS);
        end
        expect_ind(1, 0, 0, "scan carved, not read yet");

        // 7. A read cut off right at the last address must not count as finished
        read_grid(32767);
        read_status;
        expect_ind(1, 0, 0, "after a cut-off grid read");

        // 8. The full read: the scan is finished
        read_grid(32768);
        expect_ind(0, 1, 0, "after the full grid read");

        r_left = 0; r_lost = 0; r_extra = 0; r_diff = 0;
        for (n = 0; n < 262144; n = n + 1) begin
            r_left = r_left + got[n];
            if (got[n] !== ref_grid[n]) r_diff = r_diff + 1;
            if (truth[n] && !got[n]) r_lost = r_lost + 1;
            if (!truth[n] && got[n]) r_extra = r_extra + 1;
        end
        if (r_diff != 0) begin
            errors = errors + 1;
            $display("ERROR: %0d voxels differ from the reference model", r_diff);
        end
        if (r_lost != 0) begin
            errors = errors + 1;
            $display("ERROR: %0d voxels of the real object were carved away", r_lost);
        end
        $display("  views carved: %0d, object voxels: %0d, voxels left: %0d, real voxels lost: %0d, extra: %0d (%0d%%), differ from reference: %0d",
                 views_done, tcount, r_left, r_lost, r_extra, (100 * r_extra) / tcount, r_diff);
        write_ply(OBJECT);

        // 9. A mask buffer overflow can't happen over SPI (a view carves in 2.6 ms, a frame
        //    takes 16 ms to arrive), so force it for a moment to check it reaches the status
        force dut.overflow = 1'b1;
        #(CS_GAP);
        expect_status(8'hA3, "with overflow forced");
        expect_ind(0, 1, 1, "with overflow forced");
        release dut.overflow;
        #(CS_GAP);
        expect_status(8'hA1, "after overflow released");
        expect_ind(0, 1, 0, "after overflow released");

        // 10. The next START_SCAN goes back to running
        start_scan;
        expect_ind(1, 0, 0, "after the second START_SCAN");

        $display("Simulated time: %0d us", $time / 1000);
        if (errors == 0)
            $display("TEST PASSED: 0 errors");
        else
            $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

endmodule

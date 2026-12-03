`timescale 1ns / 1ps

// Milestone A: full scans through modules 1-5.
// OBJECT: 0 = mug, 1 = upright ring, 2 = off-center sphere through the top of the grid, 3 = all three.
// VIEWS = 12, 18 or 36 runs one scan per object. VIEWS = 0 runs all three counts.
module scanner_core_tb;

    parameter OBJECT = 3;
    parameter VIEWS  = 18;

    reg clk = 0;
    reg rd_clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;
    always #5 rd_clk = ~rd_clk;

    reg         scan_clear = 0;
    reg         in_valid = 0, in_sof = 0;
    reg  [7:0]  in_r = 0, in_g = 0, in_b = 0;
    reg  [14:0] rd_addr = 0;
    wire        rd_bank, buf_free, overflow, busy, view_done, clear_busy;
    wire [7:0]  rd_data;

    // The two coefficient sets, one per frame bank (module 8 will hold these)
    integer set_a1 [0:1], set_a2 [0:1], set_b1 [0:1], set_b2 [0:1], set_b3 [0:1];
    wire signed [17:0] a1 = set_a1[rd_bank];
    wire signed [17:0] a2 = set_a2[rd_bank];
    wire signed [17:0] b1 = set_b1[rd_bank];
    wire signed [17:0] b2 = set_b2[rd_bank];
    wire signed [17:0] b3 = set_b3[rd_bank];
    localparam integer CU = 1040384;   // 63.5 * 16384
    localparam integer CV = 1040384;

    scanner_core dut (
        .clk(clk), .rst_n(rst_n), .scan_clear(scan_clear),
        .in_valid(in_valid), .in_sof(in_sof), .in_r(in_r), .in_g(in_g), .in_b(in_b),
        .cfg_threshold(8'd100), .cfg_invert(1'b0),
        .cfg_a1(a1), .cfg_a2(a2), .cfg_b1(b1), .cfg_b2(b2), .cfg_b3(b3),
        .cfg_cu(CU[24:0]), .cfg_cv(CV[24:0]),
        .rd_bank(rd_bank), .buf_free(buf_free), .overflow(overflow),
        .busy(busy), .view_done(view_done), .clear_busy(clear_busy),
        .rd_clk(rd_clk), .rd_addr(rd_addr), .rd_data(rd_data)
    );

    // ---------------- the test objects ----------------
    // truth: the object inside the grid. slist: every object voxel the camera sees,
    // including parts outside the grid (indices -32..95 in each axis).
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

    // ---------------- coefficients for view k of n ----------------
    integer c_a1, c_a2, c_b1, c_b2, c_b3;
    task get_view(input integer n_views, input integer k);
        begin
            case (n_views * 100 + k)
            1200: begin c_a1 = 14746; c_a2 = 0; c_b1 = 0; c_b2 = -14243; c_b3 = 3816; end
            1201: begin c_a1 = 12770; c_a2 = -7373; c_b1 = 1908; c_b2 = -14243; c_b3 = 3305; end
            1202: begin c_a1 = 7373; c_a2 = -12770; c_b1 = 3305; c_b2 = -14243; c_b3 = 1908; end
            1203: begin c_a1 = 0; c_a2 = -14746; c_b1 = 3816; c_b2 = -14243; c_b3 = 0; end
            1204: begin c_a1 = -7373; c_a2 = -12770; c_b1 = 3305; c_b2 = -14243; c_b3 = -1908; end
            1205: begin c_a1 = -12770; c_a2 = -7373; c_b1 = 1908; c_b2 = -14243; c_b3 = -3305; end
            1206: begin c_a1 = -14746; c_a2 = 0; c_b1 = 0; c_b2 = -14243; c_b3 = -3816; end
            1207: begin c_a1 = -12770; c_a2 = 7373; c_b1 = -1908; c_b2 = -14243; c_b3 = -3305; end
            1208: begin c_a1 = -7373; c_a2 = 12770; c_b1 = -3305; c_b2 = -14243; c_b3 = -1908; end
            1209: begin c_a1 = 0; c_a2 = 14746; c_b1 = -3816; c_b2 = -14243; c_b3 = 0; end
            1210: begin c_a1 = 7373; c_a2 = 12770; c_b1 = -3305; c_b2 = -14243; c_b3 = 1908; end
            1211: begin c_a1 = 12770; c_a2 = 7373; c_b1 = -1908; c_b2 = -14243; c_b3 = 3305; end
            1800: begin c_a1 = 14746; c_a2 = 0; c_b1 = 0; c_b2 = -14243; c_b3 = 3816; end
            1801: begin c_a1 = 13856; c_a2 = -5043; c_b1 = 1305; c_b2 = -14243; c_b3 = 3586; end
            1802: begin c_a1 = 11296; c_a2 = -9478; c_b1 = 2453; c_b2 = -14243; c_b3 = 2924; end
            1803: begin c_a1 = 7373; c_a2 = -12770; c_b1 = 3305; c_b2 = -14243; c_b3 = 1908; end
            1804: begin c_a1 = 2561; c_a2 = -14522; c_b1 = 3758; c_b2 = -14243; c_b3 = 663; end
            1805: begin c_a1 = -2561; c_a2 = -14522; c_b1 = 3758; c_b2 = -14243; c_b3 = -663; end
            1806: begin c_a1 = -7373; c_a2 = -12770; c_b1 = 3305; c_b2 = -14243; c_b3 = -1908; end
            1807: begin c_a1 = -11296; c_a2 = -9478; c_b1 = 2453; c_b2 = -14243; c_b3 = -2924; end
            1808: begin c_a1 = -13856; c_a2 = -5043; c_b1 = 1305; c_b2 = -14243; c_b3 = -3586; end
            1809: begin c_a1 = -14746; c_a2 = 0; c_b1 = 0; c_b2 = -14243; c_b3 = -3816; end
            1810: begin c_a1 = -13856; c_a2 = 5043; c_b1 = -1305; c_b2 = -14243; c_b3 = -3586; end
            1811: begin c_a1 = -11296; c_a2 = 9478; c_b1 = -2453; c_b2 = -14243; c_b3 = -2924; end
            1812: begin c_a1 = -7373; c_a2 = 12770; c_b1 = -3305; c_b2 = -14243; c_b3 = -1908; end
            1813: begin c_a1 = -2561; c_a2 = 14522; c_b1 = -3758; c_b2 = -14243; c_b3 = -663; end
            1814: begin c_a1 = 2561; c_a2 = 14522; c_b1 = -3758; c_b2 = -14243; c_b3 = 663; end
            1815: begin c_a1 = 7373; c_a2 = 12770; c_b1 = -3305; c_b2 = -14243; c_b3 = 1908; end
            1816: begin c_a1 = 11296; c_a2 = 9478; c_b1 = -2453; c_b2 = -14243; c_b3 = 2924; end
            1817: begin c_a1 = 13856; c_a2 = 5043; c_b1 = -1305; c_b2 = -14243; c_b3 = 3586; end
            3600: begin c_a1 = 14746; c_a2 = 0; c_b1 = 0; c_b2 = -14243; c_b3 = 3816; end
            3601: begin c_a1 = 14522; c_a2 = -2561; c_b1 = 663; c_b2 = -14243; c_b3 = 3758; end
            3602: begin c_a1 = 13856; c_a2 = -5043; c_b1 = 1305; c_b2 = -14243; c_b3 = 3586; end
            3603: begin c_a1 = 12770; c_a2 = -7373; c_b1 = 1908; c_b2 = -14243; c_b3 = 3305; end
            3604: begin c_a1 = 11296; c_a2 = -9478; c_b1 = 2453; c_b2 = -14243; c_b3 = 2924; end
            3605: begin c_a1 = 9478; c_a2 = -11296; c_b1 = 2924; c_b2 = -14243; c_b3 = 2453; end
            3606: begin c_a1 = 7373; c_a2 = -12770; c_b1 = 3305; c_b2 = -14243; c_b3 = 1908; end
            3607: begin c_a1 = 5043; c_a2 = -13856; c_b1 = 3586; c_b2 = -14243; c_b3 = 1305; end
            3608: begin c_a1 = 2561; c_a2 = -14522; c_b1 = 3758; c_b2 = -14243; c_b3 = 663; end
            3609: begin c_a1 = 0; c_a2 = -14746; c_b1 = 3816; c_b2 = -14243; c_b3 = 0; end
            3610: begin c_a1 = -2561; c_a2 = -14522; c_b1 = 3758; c_b2 = -14243; c_b3 = -663; end
            3611: begin c_a1 = -5043; c_a2 = -13856; c_b1 = 3586; c_b2 = -14243; c_b3 = -1305; end
            3612: begin c_a1 = -7373; c_a2 = -12770; c_b1 = 3305; c_b2 = -14243; c_b3 = -1908; end
            3613: begin c_a1 = -9478; c_a2 = -11296; c_b1 = 2924; c_b2 = -14243; c_b3 = -2453; end
            3614: begin c_a1 = -11296; c_a2 = -9478; c_b1 = 2453; c_b2 = -14243; c_b3 = -2924; end
            3615: begin c_a1 = -12770; c_a2 = -7373; c_b1 = 1908; c_b2 = -14243; c_b3 = -3305; end
            3616: begin c_a1 = -13856; c_a2 = -5043; c_b1 = 1305; c_b2 = -14243; c_b3 = -3586; end
            3617: begin c_a1 = -14522; c_a2 = -2561; c_b1 = 663; c_b2 = -14243; c_b3 = -3758; end
            3618: begin c_a1 = -14746; c_a2 = 0; c_b1 = 0; c_b2 = -14243; c_b3 = -3816; end
            3619: begin c_a1 = -14522; c_a2 = 2561; c_b1 = -663; c_b2 = -14243; c_b3 = -3758; end
            3620: begin c_a1 = -13856; c_a2 = 5043; c_b1 = -1305; c_b2 = -14243; c_b3 = -3586; end
            3621: begin c_a1 = -12770; c_a2 = 7373; c_b1 = -1908; c_b2 = -14243; c_b3 = -3305; end
            3622: begin c_a1 = -11296; c_a2 = 9478; c_b1 = -2453; c_b2 = -14243; c_b3 = -2924; end
            3623: begin c_a1 = -9478; c_a2 = 11296; c_b1 = -2924; c_b2 = -14243; c_b3 = -2453; end
            3624: begin c_a1 = -7373; c_a2 = 12770; c_b1 = -3305; c_b2 = -14243; c_b3 = -1908; end
            3625: begin c_a1 = -5043; c_a2 = 13856; c_b1 = -3586; c_b2 = -14243; c_b3 = -1305; end
            3626: begin c_a1 = -2561; c_a2 = 14522; c_b1 = -3758; c_b2 = -14243; c_b3 = -663; end
            3627: begin c_a1 = 0; c_a2 = 14746; c_b1 = -3816; c_b2 = -14243; c_b3 = 0; end
            3628: begin c_a1 = 2561; c_a2 = 14522; c_b1 = -3758; c_b2 = -14243; c_b3 = 663; end
            3629: begin c_a1 = 5043; c_a2 = 13856; c_b1 = -3586; c_b2 = -14243; c_b3 = 1305; end
            3630: begin c_a1 = 7373; c_a2 = 12770; c_b1 = -3305; c_b2 = -14243; c_b3 = 1908; end
            3631: begin c_a1 = 9478; c_a2 = 11296; c_b1 = -2924; c_b2 = -14243; c_b3 = 2453; end
            3632: begin c_a1 = 11296; c_a2 = 9478; c_b1 = -2453; c_b2 = -14243; c_b3 = 2924; end
            3633: begin c_a1 = 12770; c_a2 = 7373; c_b1 = -1908; c_b2 = -14243; c_b3 = 3305; end
            3634: begin c_a1 = 13856; c_a2 = 5043; c_b1 = -1305; c_b2 = -14243; c_b3 = 3586; end
            3635: begin c_a1 = 14522; c_a2 = 2561; c_b1 = -663; c_b2 = -14243; c_b3 = 3758; end
            endcase
        end
    endtask

    // ---------------- one camera frame ----------------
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

    task send_frame;
        integer p;
        begin
            for (p = 0; p < 16384; p = p + 1) begin
                @(negedge clk);
                in_valid = 1;
                in_sof   = (p == 0);
                if (mask_img[p]) begin in_r = 220; in_g = 120; in_b = 60; end   // orange mug
                else             begin in_r = 20;  in_g = 24;  in_b = 30; end   // dark background
            end
            @(negedge clk);
            in_valid = 0;
            in_sof   = 0;
            repeat (4) @(negedge clk);
        end
    endtask

    // ---------------- reference model: the grid the core should end with ----------------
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

    // ---------------- monitors ----------------
    integer done_count = 0;
    integer cycle = 0;
    always @(posedge clk) begin
        cycle = cycle + 1;
        if (view_done) done_count = done_count + 1;
        if (cycle > 100000000) begin
            $display("ERROR: timeout");
            $display("TEST FAILED");
            $finish;
        end
    end

    // ---------------- readback, checks and 3D export ----------------
    reg     got [0:262143];
    integer errors = 0;
    integer r_left, r_lost, r_extra, r_cycles, r_diff;

    task read_grid;
        integer a, b;
        begin
            for (a = 0; a <= 32768; a = a + 1) begin
                @(negedge rd_clk);
                if (a > 0)
                    for (b = 0; b < 8; b = b + 1)
                        got[((a - 1) / 512) * 4096 + (((a - 1) / 8) % 64) * 64 + 8 * ((a - 1) % 8) + b] = rd_data[b];
                if (a < 32768) rd_addr = a;
            end
        end
    endtask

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

    // Writes the surface of the carved block as cubes (only faces that touch empty space)
    task write_ply(input integer obj, input integer n_views);
        integer f, n, i, j, k, faces, v;
        reg [8*32-1:0] fname;
        begin
            faces = 0;
            for (n = 0; n < 262144; n = n + 1) if (got[n]) begin
                i = n % 64; j = (n / 64) % 64; k = n / 4096;
                faces = faces + !filled(i + 1, j, k) + !filled(i - 1, j, k) + !filled(i, j + 1, k)
                              + !filled(i, j - 1, k) + !filled(i, j, k + 1) + !filled(i, j, k - 1);
            end
            case (obj * 100 + n_views)
            12:      fname = "mug_12_views.ply";
            18:      fname = "mug_18_views.ply";
            36:      fname = "mug_36_views.ply";
            112:     fname = "ring_12_views.ply";
            118:     fname = "ring_18_views.ply";
            136:     fname = "ring_36_views.ply";
            212:     fname = "sphere_12_views.ply";
            218:     fname = "sphere_18_views.ply";
            default: fname = "sphere_36_views.ply";
            endcase
            f = $fopen(fname, "w");
            $fwrite(f, "ply\nformat ascii 1.0\ncomment 3DScanner: voxel grid after %0d views\n", n_views);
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

    // ---------------- one full scan ----------------
    task run_scan(input integer obj, input integer n_views);
        integer k, wr_bank, start_cycle, n;
        begin
            if (obj == 0)      $display("Mug, %0d views", n_views);
            else if (obj == 1) $display("Upright ring, %0d views", n_views);
            else               $display("Off-center sphere, %0d views", n_views);
            for (n = 0; n < 262144; n = n + 1) ref_grid[n] = 1;
            @(negedge clk); scan_clear = 1;
            @(negedge clk); scan_clear = 0;
            done_count = 0;
            wr_bank = 0;
            start_cycle = cycle;
            for (k = 0; k < n_views; k = k + 1) begin
                get_view(n_views, k);
                make_frame;
                ref_carve;
                while (!buf_free) @(negedge clk);
                set_a1[wr_bank] = c_a1; set_a2[wr_bank] = c_a2;
                set_b1[wr_bank] = c_b1; set_b2[wr_bank] = c_b2; set_b3[wr_bank] = c_b3;
                send_frame;
                wr_bank = 1 - wr_bank;
            end
            while (done_count < n_views || busy) @(negedge clk);
            r_cycles = cycle - start_cycle;
            if (overflow !== 0) begin
                errors = errors + 1;
                $display("ERROR: a frame was dropped (overflow)");
            end
            if (done_count != n_views) begin
                errors = errors + 1;
                $display("ERROR: %0d views carved, expected %0d", done_count, n_views);
            end
            read_grid;
            r_left = 0; r_lost = 0; r_extra = 0; r_diff = 0;
            for (n = 0; n < 262144; n = n + 1) begin
                r_left  = r_left + got[n];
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
                     done_count, tcount, r_left, r_lost, r_extra, (100 * r_extra) / tcount, r_diff);
            $display("  scan time in the core: %0d clocks = %0d us at 100 MHz", r_cycles, r_cycles / 100);
            write_ply(obj, n_views);
        end
    endtask

    integer obj, first, last;

    initial begin
        repeat (3) @(negedge clk);
        rst_n = 1;
        first = (OBJECT == 3) ? 0 : OBJECT;
        last  = (OBJECT == 3) ? 2 : OBJECT;
        for (obj = first; obj <= last; obj = obj + 1) begin
            build_object(obj);
            if (VIEWS == 0) begin
                run_scan(obj, 12);
                run_scan(obj, 18);
                run_scan(obj, 36);
            end else begin
                run_scan(obj, VIEWS);
            end
        end
        if (errors == 0)
            $display("TEST PASSED: 0 errors");
        else
            $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

endmodule

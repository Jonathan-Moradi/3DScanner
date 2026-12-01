`timescale 1ns / 1ps

module voxel_sweeper_tb;

    reg clk = 0;
    reg rd_clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;
    always #5 rd_clk = ~rd_clk;

    // Frame input to the mask buffer (what module 1 will drive)
    reg        in_valid = 0, in_sof = 0, in_mask = 0;
    reg        grid_clear = 0;
    reg [14:0] rd_addr = 0;

    wire        frame_ready, rd_bank, buf_free, overflow, mb_mask;
    wire [6:0]  mb_u, mb_v;
    wire        sw_busy, rd_done, pd_valid;
    wire [5:0]  pd_i, pd_j, pd_k;
    wire        pd_out_valid, pd_out_inside;
    wire [5:0]  pd_out_i, pd_out_j, pd_out_k;
    wire [6:0]  pd_out_u, pd_out_v;
    wire        carve_valid;
    wire [5:0]  carve_i, carve_j, carve_k;
    wire        clear_busy;
    wire [7:0]  rd_data;

    // Coefficient set chosen by the bank being carved (module 8 will do this)
    reg signed [17:0] a1_0, a2_0, b1_0, b2_0, b3_0, a1_1, a2_1, b1_1, b2_1, b3_1;
    wire signed [17:0] a1 = rd_bank ? a1_1 : a1_0;
    wire signed [17:0] a2 = rd_bank ? a2_1 : a2_0;
    wire signed [17:0] b1 = rd_bank ? b1_1 : b1_0;
    wire signed [17:0] b2 = rd_bank ? b2_1 : b2_0;
    wire signed [17:0] b3 = rd_bank ? b3_1 : b3_0;
    wire signed [24:0] cu = 25'sd1040384;
    wire signed [24:0] cv = 25'sd1040384;

    wire start_ok = frame_ready & ~clear_busy;

    mask_buffer mb (
        .clk(clk), .rst_n(rst_n), .clear(1'b0),
        .in_valid(in_valid), .in_sof(in_sof), .in_mask(in_mask),
        .rd_u(mb_u), .rd_v(mb_v), .rd_mask(mb_mask), .rd_done(rd_done),
        .frame_ready(frame_ready), .rd_bank(rd_bank), .buf_free(buf_free), .overflow(overflow)
    );

    projection_datapath pd (
        .clk(clk), .rst_n(rst_n), .in_valid(pd_valid),
        .in_i(pd_i), .in_j(pd_j), .in_k(pd_k),
        .cfg_a1(a1), .cfg_a2(a2), .cfg_b1(b1), .cfg_b2(b2), .cfg_b3(b3),
        .cfg_cu(cu), .cfg_cv(cv),
        .out_valid(pd_out_valid), .out_i(pd_out_i), .out_j(pd_out_j), .out_k(pd_out_k),
        .out_u(pd_out_u), .out_v(pd_out_v), .out_inside(pd_out_inside)
    );

    voxel_sweeper dut (
        .clk(clk), .rst_n(rst_n), .start_ok(start_ok),
        .busy(sw_busy), .rd_done(rd_done),
        .pd_valid(pd_valid), .pd_i(pd_i), .pd_j(pd_j), .pd_k(pd_k),
        .pd_out_valid(pd_out_valid), .pd_out_i(pd_out_i), .pd_out_j(pd_out_j), .pd_out_k(pd_out_k),
        .pd_out_u(pd_out_u), .pd_out_v(pd_out_v), .pd_out_inside(pd_out_inside),
        .mb_u(mb_u), .mb_v(mb_v), .mb_mask(mb_mask),
        .carve_valid(carve_valid), .carve_i(carve_i), .carve_j(carve_j), .carve_k(carve_k)
    );

    voxel_grid grid (
        .clk(clk), .rst_n(rst_n),
        .clear_start(grid_clear), .clear_busy(clear_busy),
        .carve_valid(carve_valid), .carve_i(carve_i), .carve_j(carve_j), .carve_k(carve_k),
        .rd_clk(rd_clk), .rd_addr(rd_addr), .rd_data(rd_data)
    );

    // ---------------- reference ----------------
    reg     img [0:1][0:16383];         // the mask frame stored in each bank
    reg     model [0:262143];           // expected grid
    integer errors = 0;

    function pattern(input integer shape, input integer u, input integer v);
        integer du, dv;
        begin
            if (shape == 0) begin       // ellipse, off center, plus a thin border along the image edges
                du = u - 60; dv = v - 66;
                pattern = ((du * du * 1600 + dv * dv * 900) <= 1440000) || u < 3 || u > 124 || v < 3 || v > 124;
            end else begin              // rectangle with a notch
                pattern = (u >= 34 && u <= 96 && v >= 28 && v <= 110) && !(u > 80 && v < 50);
            end
        end
    endfunction

    // Expected carve decision for voxel (i,j,k) with the coefficient set of a bank
    function carve_of(input integer bank, input integer i, input integer j, input integer k);
        integer X, Y, Z, us, vs, eu, ev;
        reg ins;
        begin
            X = 2 * i - 63; Y = 2 * j - 63; Z = 2 * k - 63;
            if (bank == 0) begin
                us = 1040384 + a1_0 * X + a2_0 * Z + 8192;
                vs = 1040384 + b1_0 * X + b2_0 * Y + b3_0 * Z + 8192;
            end else begin
                us = 1040384 + a1_1 * X + a2_1 * Z + 8192;
                vs = 1040384 + b1_1 * X + b2_1 * Y + b3_1 * Z + 8192;
            end
            eu = us >>> 14; ev = vs >>> 14;
            ins = (eu >= 0) && (eu <= 127) && (ev >= 0) && (ev <= 127);
            carve_of = !ins || !img[bank][ev * 128 + eu];
        end
    endfunction

    integer expected_carves;
    task apply_view(input integer bank);
        integer n;
        begin
            expected_carves = 0;
            for (n = 0; n < 262144; n = n + 1)
                if (carve_of(bank, n % 64, (n / 64) % 64, n / 4096)) begin
                    model[n] = 0;
                    expected_carves = expected_carves + 1;
                end
        end
    endtask

    // ---------------- stimulus helpers ----------------
    task write_frame(input integer bank, input integer shape);
        integer p;
        begin
            for (p = 0; p < 16384; p = p + 1) begin
                @(negedge clk);
                in_valid = 1;
                in_sof   = (p == 0);
                in_mask  = pattern(shape, p % 128, p / 128);
                img[bank][p] = in_mask;
            end
            @(negedge clk);
            in_valid = 0;
            in_sof   = 0;
        end
    endtask

    task clear_grid;
        integer n;
        begin
            @(negedge clk); grid_clear = 1;
            @(negedge clk); grid_clear = 0;
            while (clear_busy) @(negedge clk);
            for (n = 0; n < 262144; n = n + 1) model[n] = 1;
        end
    endtask

    task read_grid(input [8*24-1:0] name);
        integer a, b, bad;
        reg [7:0] exp;
        begin
            bad = 0;
            for (a = 0; a <= 32768; a = a + 1) begin
                @(negedge rd_clk);
                if (a > 0) begin
                    for (b = 0; b < 8; b = b + 1)
                        exp[b] = model[((a - 1) / 512) * 4096 + (((a - 1) / 8) % 64) * 64 + 8 * ((a - 1) % 8) + b];
                    if (rd_data !== exp) begin
                        bad = bad + 1;
                        if (bad <= 5) $display("ERROR %0s: byte %0d exp %b got %b", name, a - 1, exp, rd_data);
                    end
                end
                if (a < 32768) rd_addr = a;
            end
            errors = errors + bad;
            $display("  %0s: %0d bad bytes", name, bad);
        end
    endtask

    // ---------------- monitors ----------------
    integer carves = 0, rd_done_count = 0, busy_cycles = 0, last_busy = 0;
    reg     busy_d = 0;
    always @(posedge clk) begin
        if (carve_valid) carves = carves + 1;
        if (rd_done) begin
            rd_done_count = rd_done_count + 1;
            if (sw_busy) begin
                errors = errors + 1;
                $display("ERROR: rd_done while busy");
            end
        end
        if (sw_busy) busy_cycles = busy_cycles + 1;
        if (busy_d && !sw_busy) last_busy = busy_cycles;
        busy_d <= sw_busy;
    end

    task check(input [8*40-1:0] name, input integer actual, input integer expected);
        begin
            if (actual !== expected) begin
                errors = errors + 1;
                $display("ERROR: %0s = %0d, expected %0d", name, actual, expected);
            end
        end
    endtask

    task wait_idle;
        begin
            @(negedge clk);
            while (sw_busy) @(negedge clk);
            repeat (3) @(negedge clk);
        end
    endtask

    integer t_rise, t_done, n, c1;

    initial begin
        // view 2 (40 degrees) for bank 0, view 7 (140 degrees) for bank 1; tilt 15, scale 0.9
        a1_0 = 11296;  a2_0 = -9478;  b1_0 = 2453; b2_0 = -14243; b3_0 = 2924;
        a1_1 = -11296; a2_1 = -9478;  b1_1 = 2453; b2_1 = -14243; b3_1 = -2924;
        repeat (3) @(negedge clk);
        rst_n = 1;

        $display("Test 1: one view, every voxel checked");
        clear_grid;
        carves = 0; busy_cycles = 0; rd_done_count = 0;
        write_frame(0, 0);
        apply_view(0);
        wait_idle;
        check("carve writes", carves, expected_carves);
        check("rd_done pulses", rd_done_count, 1);
        $display("  carve writes: %0d (expected %0d)", carves, expected_carves);
        read_grid("one view");

        $display("Test 2: busy lasts the sweep plus the drain");
        check("busy cycles", last_busy, 262144 + 7);
        $display("  busy cycles: %0d", last_busy);

        $display("Test 3: two views back to back");
        clear_grid;
        carves = 0; busy_cycles = 0; rd_done_count = 0;
        fork
            write_frame(1, 1);
            begin
                @(posedge sw_busy);
                write_frame(0, 0);
            end
        join
        apply_view(1);
        c1 = expected_carves;
        apply_view(0);
        @(posedge rd_done);
        t_done = $time;
        @(posedge sw_busy);
        t_rise = $time;
        if (t_rise - t_done > 30) begin
            errors = errors + 1;
            $display("ERROR: second sweep started %0d ns after rd_done", t_rise - t_done);
        end
        $display("  gap from rd_done to the next sweep: %0d ns", t_rise - t_done);
        wait_idle;
        check("carve writes, two views", carves, c1 + expected_carves);
        check("rd_done pulses, two views", rd_done_count, 2);
        check("frame_ready after both", frame_ready, 0);
        read_grid("two views");

        $display("Test 4: a frame ready during a grid clear waits for the clear");
        @(negedge clk); grid_clear = 1;
        @(negedge clk); grid_clear = 0;
        write_frame(1, 0);
        if (sw_busy !== 0) begin
            errors = errors + 1;
            $display("ERROR: sweep started during the clear");
        end
        while (clear_busy) @(negedge clk);
        for (n = 0; n < 262144; n = n + 1) model[n] = 1;
        apply_view(1);
        repeat (3) @(negedge clk);
        if (sw_busy !== 1) begin
            errors = errors + 1;
            $display("ERROR: sweep did not start after the clear");
        end
        wait_idle;
        read_grid("after clear");

        $display("Test 5: reset in the middle of a sweep");
        rd_done_count = 0;
        write_frame(0, 1);
        repeat (1000) @(negedge clk);
        rst_n = 0;
        @(negedge clk);
        if (sw_busy !== 0 || carve_valid !== 0 || pd_valid !== 0) begin
            errors = errors + 1;
            $display("ERROR: outputs not cleared by reset");
        end
        rst_n = 1;
        repeat (20) @(negedge clk);
        check("rd_done after reset", rd_done_count, 0);
        check("busy after reset", sw_busy, 0);

        if (errors == 0)
            $display("TEST PASSED: 0 errors");
        else
            $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

endmodule

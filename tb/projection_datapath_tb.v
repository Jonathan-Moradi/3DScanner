`timescale 1ns / 1ps

module projection_datapath_tb;

    reg               clk = 0;
    reg               rst_n = 0;
    reg               in_valid = 0;
    reg        [5:0]  in_i = 0, in_j = 0, in_k = 0;
    reg signed [17:0] a1 = 0, a2 = 0, b1 = 0, b2 = 0, b3 = 0;
    reg signed [24:0] cu = 0, cv = 0;
    wire              out_valid, out_inside;
    wire       [5:0]  out_i, out_j, out_k;
    wire       [6:0]  out_u, out_v;

    projection_datapath dut (
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid),
        .in_i(in_i), .in_j(in_j), .in_k(in_k),
        .cfg_a1(a1), .cfg_a2(a2), .cfg_b1(b1), .cfg_b2(b2), .cfg_b3(b3),
        .cfg_cu(cu), .cfg_cv(cv),
        .out_valid(out_valid), .out_i(out_i), .out_j(out_j), .out_k(out_k),
        .out_u(out_u), .out_v(out_v), .out_inside(out_inside)
    );

    always #5 clk = ~clk;

    // Reference model: same integer math, then delayed 4 clocks like the DUT
    integer X, Y, Z, us, vs, eu, ev;
    reg     e_inside;

    always @(*) begin
        X  = 2 * in_i - 63;
        Y  = 2 * in_j - 63;
        Z  = 2 * in_k - 63;
        us = cu + a1 * X + a2 * Z + 8192;
        vs = cv + b1 * X + b2 * Y + b3 * Z + 8192;
        eu = us >>> 14;
        ev = vs >>> 14;
        e_inside = (eu >= 0) && (eu <= 127) && (ev >= 0) && (ev <= 127);
    end

    reg [6:0] d_u [1:4];
    reg [6:0] d_v [1:4];
    reg [5:0] d_i [1:4];
    reg [5:0] d_j [1:4];
    reg [5:0] d_k [1:4];
    reg       d_in [1:4];
    reg       d_valid [1:4];
    integer   s, t;

    always @(posedge clk) begin
        d_u[1] <= eu[6:0];  d_v[1] <= ev[6:0];  d_in[1] <= e_inside;
        d_i[1] <= in_i;     d_j[1] <= in_j;     d_k[1] <= in_k;
        for (s = 2; s <= 4; s = s + 1) begin
            d_u[s] <= d_u[s-1];  d_v[s] <= d_v[s-1];  d_in[s] <= d_in[s-1];
            d_i[s] <= d_i[s-1];  d_j[s] <= d_j[s-1];  d_k[s] <= d_k[s-1];
        end
    end

    // The expected valid chain is reset together with the DUT
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (t = 1; t <= 4; t = t + 1)
                d_valid[t] <= 1'b0;
        end else begin
            d_valid[1] <= in_valid;
            for (t = 2; t <= 4; t = t + 1)
                d_valid[t] <= d_valid[t-1];
        end
    end

    integer errors = 0;
    integer checked = 0;

    always @(posedge clk) begin
        if (rst_n && out_valid !== d_valid[4]) begin
            errors = errors + 1;
            if (errors <= 10)
                $display("ERROR at %0t: valid exp %b got %b", $time, d_valid[4], out_valid);
        end
        if (rst_n && out_valid) begin
            checked = checked + 1;
            if (out_inside !== d_in[4] || out_i !== d_i[4] || out_j !== d_j[4] || out_k !== d_k[4] ||
                (d_in[4] && (out_u !== d_u[4] || out_v !== d_v[4]))) begin
                errors = errors + 1;
                if (errors <= 10)
                    $display("ERROR voxel (%0d,%0d,%0d): exp u=%0d v=%0d in=%b, got (%0d,%0d,%0d) u=%0d v=%0d in=%b",
                             d_i[4], d_j[4], d_k[4], d_u[4], d_v[4], d_in[4],
                             out_i, out_j, out_k, out_u, out_v, out_inside);
            end
        end
    end

    task send(input [5:0] i, input [5:0] j, input [5:0] k);
        begin
            @(negedge clk);
            in_valid = 1;
            in_i = i;
            in_j = j;
            in_k = k;
        end
    endtask

    task idle(input integer cycles);
        integer c;
        begin
            for (c = 0; c < cycles; c = c + 1) begin
                @(negedge clk);
                in_valid = 0;
            end
        end
    endtask

    task show(input [5:0] i, input [5:0] j, input [5:0] k);
        begin
            send(i, j, k);
            idle(5);
            $display("  voxel (%0d,%0d,%0d) -> u=%0d v=%0d inside=%b", i, j, k, out_u, out_v, out_inside);
        end
    endtask

    task all_voxels;
        integer n;
        begin
            for (n = 0; n < 262144; n = n + 1)
                send(n % 64, (n / 64) % 64, n / 4096);
            idle(5);
        end
    endtask

    task random_voxels(input integer count, input with_gaps);
        integer n;
        begin
            for (n = 0; n < count; n = n + 1) begin
                if (with_gaps && ($random % 4 == 0))
                    idle(1);
                send($random, $random, $random);
            end
            idle(5);
        end
    endtask

    // 18 views: theta = 0, 20, ..., 340 degrees, tilt 15 degrees, scale 0.9
    task set_view(input integer n);
        begin
            case (n)
             0: begin a1 =  14746; a2 =      0; b1 =      0; b2 = -14243; b3 =  3816; end
             1: begin a1 =  13856; a2 =  -5043; b1 =   1305; b2 = -14243; b3 =  3586; end
             2: begin a1 =  11296; a2 =  -9478; b1 =   2453; b2 = -14243; b3 =  2924; end
             3: begin a1 =   7373; a2 = -12770; b1 =   3305; b2 = -14243; b3 =  1908; end
             4: begin a1 =   2561; a2 = -14522; b1 =   3758; b2 = -14243; b3 =   663; end
             5: begin a1 =  -2561; a2 = -14522; b1 =   3758; b2 = -14243; b3 =  -663; end
             6: begin a1 =  -7373; a2 = -12770; b1 =   3305; b2 = -14243; b3 = -1908; end
             7: begin a1 = -11296; a2 =  -9478; b1 =   2453; b2 = -14243; b3 = -2924; end
             8: begin a1 = -13856; a2 =  -5043; b1 =   1305; b2 = -14243; b3 = -3586; end
             9: begin a1 = -14746; a2 =      0; b1 =      0; b2 = -14243; b3 = -3816; end
            10: begin a1 = -13856; a2 =   5043; b1 =  -1305; b2 = -14243; b3 = -3586; end
            11: begin a1 = -11296; a2 =   9478; b1 =  -2453; b2 = -14243; b3 = -2924; end
            12: begin a1 =  -7373; a2 =  12770; b1 =  -3305; b2 = -14243; b3 = -1908; end
            13: begin a1 =  -2561; a2 =  14522; b1 =  -3758; b2 = -14243; b3 =  -663; end
            14: begin a1 =   2561; a2 =  14522; b1 =  -3758; b2 = -14243; b3 =   663; end
            15: begin a1 =   7373; a2 =  12770; b1 =  -3305; b2 = -14243; b3 =  1908; end
            16: begin a1 =  11296; a2 =   9478; b1 =  -2453; b2 = -14243; b3 =  2924; end
            17: begin a1 =  13856; a2 =   5043; b1 =  -1305; b2 = -14243; b3 =  3586; end
            endcase
            cu = 1040384;   // 63.5 * 16384
            cv = 1040384;
        end
    endtask

    integer n;

    initial begin
        idle(3);
        rst_n = 1;

        $display("Test 1: theta 0, no tilt, scale 1 (check these by hand)");
        a1 = 16384; a2 = 0; b1 = 0; b2 = -16384; b3 = 0;
        cu = 1040384; cv = 1040384;
        show(0, 0, 0);       // u = 63.5 - 63 + 0.5 = 1,   v = 63.5 + 63 + 0.5 = 127
        show(63, 63, 63);    // u = 63.5 + 63 + 0.5 = 127, v = 63.5 - 63 + 0.5 = 1
        show(31, 31, 31);    // u = 63.5 - 1 + 0.5 = 63,   v = 63.5 + 1 + 0.5 = 65
        show(40, 10, 0);     // u = 63.5 + 17 + 0.5 = 81,  v = 63.5 + 43 + 0.5 = 107

        $display("Test 2: view 2 (40 degrees), all 262,144 voxels");
        set_view(2);
        all_voxels;

        $display("Test 3: all 18 views, 2,000 random voxels each");
        for (n = 0; n < 18; n = n + 1) begin
            set_view(n);
            random_voxels(2000, 0);
        end

        $display("Test 4: rounding and image edges");
        a1 = 0; a2 = 0; b1 = 0; b2 = 0; b3 = 0; cv = 64 * 16384;
        cu = 10 * 16384 + 8192;      show(0, 0, 0);   // 10.5     -> 11
        cu = 10 * 16384 + 8191;      show(0, 0, 0);   // 10.49..  -> 10
        cu = -8192;                  show(0, 0, 0);   // -0.5     -> 0, inside
        cu = -8193;                  show(0, 0, 0);   // -0.50..  -> -1, outside
        cu = 127 * 16384 + 8191;     show(0, 0, 0);   // 127.49.. -> 127, inside
        cu = 127 * 16384 + 8192;     show(0, 0, 0);   // 127.5    -> 128, outside

        $display("Test 5: extreme coefficients and offsets, corner voxels");
        a1 = 131071; a2 = 131071; b1 = 131071; b2 = 131071; b3 = 131071;
        cu = 16777215; cv = -16777216;
        random_voxels(500, 0);
        send(0, 0, 0); send(63, 63, 63); send(0, 63, 0); send(63, 0, 63); idle(5);
        a1 = -131072; a2 = -131072; b1 = -131072; b2 = -131072; b3 = -131072;
        cu = -16777216; cv = 16777215;
        random_voxels(500, 0);
        send(0, 0, 0); send(63, 63, 63); send(0, 63, 0); send(63, 0, 63); idle(5);

        $display("Test 6: gaps in in_valid, then reset in the middle of a stream");
        set_view(5);
        random_voxels(2000, 1);
        for (n = 0; n < 20; n = n + 1)
            send($random, $random, $random);
        rst_n = 0;
        idle(3);
        if (out_valid !== 0) begin
            errors = errors + 1;
            $display("ERROR: out_valid not cleared by reset");
        end
        rst_n = 1;
        random_voxels(500, 1);

        if (errors == 0)
            $display("TEST PASSED: %0d voxels checked, 0 errors", checked);
        else
            $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

endmodule

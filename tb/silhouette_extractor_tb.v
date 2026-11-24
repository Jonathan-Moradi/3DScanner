`timescale 1ns / 1ps

module silhouette_extractor_tb;

    reg        clk = 0;
    reg        rst_n = 0;
    reg        in_valid = 0;
    reg        in_sof = 0;
    reg  [7:0] in_r = 0;
    reg  [7:0] in_g = 0;
    reg  [7:0] in_b = 0;
    reg  [7:0] cfg_threshold = 128;
    reg        cfg_invert = 0;
    wire       out_valid;
    wire       out_sof;
    wire       out_mask;

    silhouette_extractor dut (
        .clk(clk), .rst_n(rst_n),
        .in_valid(in_valid), .in_sof(in_sof),
        .in_r(in_r), .in_g(in_g), .in_b(in_b),
        .cfg_threshold(cfg_threshold), .cfg_invert(cfg_invert),
        .out_valid(out_valid), .out_sof(out_sof), .out_mask(out_mask)
    );

    always #5 clk = ~clk;

    // Expected result, delayed 2 clocks like the DUT
    reg [7:0] exp_luma;
    reg       exp_mask, exp_mask_d1, exp_mask_d2;
    reg       exp_sof_d1, exp_sof_d2;
    reg       exp_valid_d1, exp_valid_d2;

    always @(*) begin
        exp_luma = in_r / 4 + in_g / 2 + in_g / 8 + in_b / 8;
        exp_mask = (exp_luma >= cfg_threshold) ^ cfg_invert;
    end

    always @(posedge clk) begin
        exp_mask_d1 <= exp_mask;
        exp_mask_d2 <= exp_mask_d1;
        exp_sof_d1  <= in_valid & in_sof;
        exp_sof_d2  <= exp_sof_d1;
        exp_valid_d1 <= in_valid;
        exp_valid_d2 <= exp_valid_d1;
    end

    integer errors = 0;
    integer checked = 0;
    integer sof_count = 0;

    always @(posedge clk) begin
        if (rst_n && out_valid !== exp_valid_d2) begin
            errors = errors + 1;
            if (errors <= 10)
                $display("ERROR at %0t: valid exp %b got %b", $time, exp_valid_d2, out_valid);
        end
        if (rst_n && out_valid) begin
            checked = checked + 1;
            if (out_sof) sof_count = sof_count + 1;
            if (out_mask !== exp_mask_d2 || out_sof !== exp_sof_d2) begin
                errors = errors + 1;
                if (errors <= 10)
                    $display("ERROR at %0t: mask exp %b got %b, sof exp %b got %b",
                             $time, exp_mask_d2, out_mask, exp_sof_d2, out_sof);
            end
        end
    end

    task send_pixel(input [7:0] r, input [7:0] g, input [7:0] b, input sof);
        begin
            @(negedge clk);
            in_valid = 1;
            in_sof   = sof;
            in_r     = r;
            in_g     = g;
            in_b     = b;
        end
    endtask

    task idle(input integer cycles);
        integer k;
        begin
            for (k = 0; k < cycles; k = k + 1) begin
                @(negedge clk);
                in_valid = 0;
                in_sof   = 0;
            end
        end
    endtask

    task send_random(input integer n, input with_gaps);
        integer k;
        begin
            for (k = 0; k < n; k = k + 1) begin
                if (with_gaps && ($random % 4 == 0))
                    idle(1);
                send_pixel($random, $random, $random, k == 0);
            end
            idle(3);
        end
    endtask

    integer k;

    initial begin
        idle(3);
        rst_n = 1;

        $display("Test 1: random pixels, 5 thresholds");
        cfg_threshold = 40;  send_random(2000, 0);
        cfg_threshold = 100; send_random(2000, 0);
        cfg_threshold = 128; send_random(2000, 0);
        cfg_threshold = 180; send_random(2000, 0);
        cfg_threshold = 230; send_random(2000, 0);

        $display("Test 2: invert");
        cfg_threshold = 128;
        cfg_invert = 1; send_random(2000, 0);
        cfg_invert = 0;

        $display("Test 3: gaps in in_valid");
        cfg_threshold = 90;
        send_random(500, 1);
        send_random(500, 1);

        $display("Test 4: edge cases");
        cfg_threshold = 0;   send_pixel(0,   0,   0,   0); idle(3);
        cfg_threshold = 252; send_pixel(255, 255, 255, 0); idle(3);
        cfg_threshold = 253; send_pixel(255, 255, 255, 0); idle(3);
        cfg_threshold = 137; send_pixel(220, 120, 60,  0); idle(3);
        cfg_threshold = 138; send_pixel(220, 120, 60,  0); idle(3);

        $display("Test 5: reset in the middle of a stream");
        cfg_threshold = 128;
        for (k = 0; k < 50; k = k + 1)
            send_pixel($random, $random, $random, 0);
        rst_n = 0;
        idle(3);
        if (out_valid !== 0 || out_sof !== 0) begin
            errors = errors + 1;
            $display("ERROR: outputs not cleared by reset");
        end
        rst_n = 1;
        send_random(200, 1);

        if (sof_count != 9) begin
            errors = errors + 1;
            $display("ERROR: expected 9 sof pulses, got %0d", sof_count);
        end

        if (errors == 0)
            $display("TEST PASSED: %0d pixels checked, 0 errors", checked);
        else
            $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

endmodule

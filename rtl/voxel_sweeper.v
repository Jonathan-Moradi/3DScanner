module voxel_sweeper (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       start_ok,
    output reg        busy,
    output reg        rd_done,
    output reg        pd_valid,
    output reg  [5:0] pd_i,
    output reg  [5:0] pd_j,
    output reg  [5:0] pd_k,
    input  wire       pd_out_valid,
    input  wire [5:0] pd_out_i,
    input  wire [5:0] pd_out_j,
    input  wire [5:0] pd_out_k,
    input  wire [6:0] pd_out_u,
    input  wire [6:0] pd_out_v,
    input  wire       pd_out_inside,
    output wire [6:0] mb_u,
    output wire [6:0] mb_v,
    input  wire       mb_mask,
    output reg        carve_valid,
    output reg  [5:0] carve_i,
    output reg  [5:0] carve_j,
    output reg  [5:0] carve_k
);

    localparam IDLE  = 2'd0;
    localparam SWEEP = 2'd1;
    localparam DRAIN = 2'd2;

    reg [1:0]  state;
    reg [17:0] count;
    reg [2:0]  drain_cnt;

    // Voxel waiting for its mask bit (the mask buffer answers 1 clock later)
    reg        m_valid;
    reg        m_inside;
    reg [5:0]  m_i, m_j, m_k;

    // Pixel address goes straight to the mask buffer
    assign mb_u = pd_out_u;
    assign mb_v = pd_out_v;

    // Counter and state machine
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= IDLE;
            busy      <= 1'b0;
            rd_done   <= 1'b0;
            pd_valid  <= 1'b0;
            count     <= 18'd0;
            drain_cnt <= 3'd0;
        end else begin
            rd_done  <= 1'b0;
            pd_valid <= 1'b0;
            case (state)
                IDLE: begin
                    // !rd_done: the finished frame is released at the end of this clock
                    if (start_ok && !rd_done) begin
                        state <= SWEEP;
                        busy  <= 1'b1;
                        count <= 18'd0;
                    end
                end
                SWEEP: begin
                    pd_valid <= 1'b1;
                    count    <= count + 18'd1;
                    if (count == 18'd262143) begin
                        state     <= DRAIN;
                        drain_cnt <= 3'd0;
                    end
                end
                DRAIN: begin
                    drain_cnt <= drain_cnt + 3'd1;
                    if (drain_cnt == 3'd6) begin
                        state   <= IDLE;
                        busy    <= 1'b0;
                        rd_done <= 1'b1;
                    end
                end
                default: state <= IDLE;
            endcase
        end
    end

    always @(posedge clk) begin
        {pd_k, pd_j, pd_i} <= count;
    end

    // Align the voxel with its mask bit
    always @(posedge clk) begin
        m_inside <= pd_out_inside;
        m_i      <= pd_out_i;
        m_j      <= pd_out_j;
        m_k      <= pd_out_k;
        carve_i  <= m_i;
        carve_j  <= m_j;
        carve_k  <= m_k;
    end

    // Carve if outside the image or the mask says background
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            m_valid     <= 1'b0;
            carve_valid <= 1'b0;
        end else begin
            m_valid     <= pd_out_valid;
            carve_valid <= m_valid && (!m_inside || !mb_mask);
        end
    end

endmodule

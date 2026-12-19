`timescale 1ns / 1ps

`include "defines.vh"

module ALU (
    input  wire         rst,
    input  wire         clk,
    input  wire [ 4:0]  op,
    input  wire [31:0]  a,
    input  wire [31:0]  b,
    
    output reg  [31:0]  c,
    output reg          br,
    output wire         busy
);

    wire        mul_flag, mulu_flag;
    wire [63:0] mul_res;
    wire [65:0] mulu_res;
    wire        mul_busy, mulu_busy;
    wire        div_flag, divu_flag;
    wire [32:0] div_quo , divu_quo ;    // quotient
    wire [32:0] div_rem , divu_rem ;    // remainder
    wire        div_busy, divu_busy;
    reg  [ 4:0] op_r;
    reg  [31:0] a_r;
    reg  [31:0] b_r;
    wire [ 4:0] op_now;
    wire [31:0] a_now;
    wire [31:0] b_now;

    wire [31:0] abs_a;
    wire [31:0] abs_b;
    wire        div_by_zero;
    wire        div_overflow;
    wire [31:0] div_quo_s;
    wire [31:0] div_rem_s;

    assign op_now       = (op_r != 5'h0) ? op_r : op;
    assign a_now        = (op_r != 5'h0) ? a_r : a;
    assign b_now        = (op_r != 5'h0) ? b_r : b;
    assign abs_a        = a[31] ? (~a + 32'h1) : a;
    assign abs_b        = b[31] ? (~b + 32'h1) : b;
    assign div_by_zero  = (b_now == 32'h0);
    assign div_overflow = (a_now == 32'h8000_0000) && (b_now == 32'hffff_ffff);
    assign div_quo_s    = (a_now[31] ^ b_now[31]) ? (~div_quo[31:0] + 32'h1) : div_quo[31:0];
    assign div_rem_s    = a_now[31] ? (~div_rem[31:0] + 32'h1) : div_rem[31:0];

    always @(*) begin
        case (op_now)
            `ALU_ADD  : c = a + b;
            `ALU_AND  : c = a & b;
            `ALU_SLT  : c = ($signed(a) < $signed(b)) ? 32'h1 : 32'h0;
            `ALU_OR   : c = a | b;
            `ALU_SLTU : c = (a < b) ? 32'h1 : 32'h0;
            `ALU_SLL  : c = a << b[4:0];
            `ALU_SUB  : c = a - b;
            `ALU_XOR  : c = a ^ b;
            `ALU_SRL  : c = a >> b[4:0];
            `ALU_SRA  : c = $signed(a) >>> b[4:0];
            `ALU_MUL  : c = mul_res[31:0];
            `ALU_MULH : c = mul_res[63:32];
            `ALU_MULHU: c = mulu_res[63:32];
            `ALU_DIV  : c = div_by_zero  ? 32'hffff_ffff :
                          div_overflow ? 32'h8000_0000 : div_quo_s;
            `ALU_DIVU : c = div_by_zero ? 32'hffff_ffff : divu_quo[31:0];
            `ALU_REM  : c = div_by_zero  ? a_now :
                          div_overflow ? 32'h0 : div_rem_s;
            `ALU_REMU : c = div_by_zero ? a_now : divu_rem[31:0];
            default   : c = 32'h0;
        endcase
    end

    always @(*) begin
        case (op)
            `ALU_EQ : br = a == b;
            `ALU_NE : br = a != b;
            `ALU_LT : br = $signed(a) < $signed(b);
            `ALU_GE : br = $signed(a) >= $signed(b);
            `ALU_LTU: br = a < b;
            `ALU_GEU: br = a >= b;
            default : br = 1'b0;
        endcase
    end

    assign mul_flag  = (op == `ALU_MUL) | (op == `ALU_MULH);
    assign mulu_flag = (op == `ALU_MULHU);
    assign div_flag  = (op == `ALU_DIV) | (op == `ALU_REM);
    assign divu_flag = (op == `ALU_DIVU) | (op == `ALU_REMU);
    assign busy      = mul_busy | mulu_busy | div_busy | divu_busy;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            op_r <= 5'h0;
            a_r  <= 32'h0;
            b_r  <= 32'h0;
        end else if (mul_flag | mulu_flag | div_flag | divu_flag) begin
            op_r <= op;
            a_r  <= a;
            b_r  <= b;
        end else if (!busy)
            op_r <= 5'h0;
    end

    multiplier #(32) U_mul (
        .clk    (clk),
        .rst    (rst),
        .x      (a),
        .y      (b),
        .start  (mul_flag),
        .z      (mul_res),
        .busy   (mul_busy)
    );

    multiplier #(33) U_mulu (
        .clk    (clk),
        .rst    (rst),
        .x      ({1'b0, a}),
        .y      ({1'b0, b}),
        .start  (mulu_flag),
        .z      (mulu_res),
        .busy   (mulu_busy)
    );

    divider #(33) U_div (
        .clk    (clk),
        .rst    (rst),
        .x      ({1'b0, abs_a}),
        .y      ({1'b0, abs_b}),
        .start  (div_flag),
        .z      (div_quo),
        .r      (div_rem),
        .busy   (div_busy)
    );

    divider #(33) U_divu (
        .clk    (clk),
        .rst    (rst),
        .x      ({1'b0, a}),
        .y      ({1'b0, b}),
        .start  (divu_flag),
        .z      (divu_quo),
        .r      (divu_rem),
        .busy   (divu_busy)
    );

endmodule

`timescale 1ns / 1ps

module divider #(
    parameter WIDTH = 32
)(
    input  wire       clk,
    input  wire       rst,
    input  wire [WIDTH-1:0] x,
    input  wire [WIDTH-1:0] y,
    input  wire       start,
    output reg  [WIDTH-1:0] z,
    output reg  [WIDTH-1:0] r,
    output wire       busy     
);

    reg                  busy_r;
    reg  [WIDTH-1:0]    divisor;
    reg  [WIDTH-1:0]    dividend;
    reg  [WIDTH-1:0]    quotient;
    reg  [WIDTH:0]      rem;
    reg  [7:0]          count;

    wire [WIDTH:0]      divisor_ext;
    wire [WIDTH:0]      rem_shift;
    wire                rem_ge_divisor;
    wire [WIDTH:0]      rem_sub;
    wire [WIDTH:0]      rem_next;
    wire [WIDTH-1:0]    quotient_next;
    wire [WIDTH-1:0]    dividend_next;

    assign busy             = busy_r;
    assign divisor_ext      = {1'b0, divisor};
    assign rem_shift        = {rem[WIDTH-1:0], dividend[WIDTH-1]};
    assign rem_ge_divisor   = rem_shift >= divisor_ext;
    assign rem_sub          = rem_shift - divisor_ext;
    assign rem_next         = rem_ge_divisor ? rem_sub : rem_shift;
    assign quotient_next    = {quotient[WIDTH-2:0], rem_ge_divisor};
    assign dividend_next    = {dividend[WIDTH-2:0], 1'b0};

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            z        <= {WIDTH{1'b0}};
            r        <= {WIDTH{1'b0}};
            busy_r   <= 1'b0;
            divisor  <= {WIDTH{1'b0}};
            dividend <= {WIDTH{1'b0}};
            quotient <= {WIDTH{1'b0}};
            rem      <= {(WIDTH+1){1'b0}};
            count    <= 8'h0;
        end else if (start && !busy_r) begin
            if (y == {WIDTH{1'b0}}) begin
                z      <= {WIDTH{1'b1}};
                r      <= x;
                busy_r <= 1'b0;
            end else begin
                busy_r   <= 1'b1;
                divisor  <= y;
                dividend <= x;
                quotient <= {WIDTH{1'b0}};
                rem      <= {(WIDTH+1){1'b0}};
                count    <= WIDTH;
            end
        end else if (busy_r) begin
            if (count == 8'h1) begin
                z      <= quotient_next;
                r      <= rem_next[WIDTH-1:0];
                busy_r <= 1'b0;
            end else begin
                rem      <= rem_next;
                quotient <= quotient_next;
                dividend <= dividend_next;
                count    <= count - 8'h1;
            end
        end
    end
    
endmodule
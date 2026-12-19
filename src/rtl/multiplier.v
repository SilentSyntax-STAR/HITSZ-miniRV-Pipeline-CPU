`timescale 1ns / 1ps

module multiplier #(
    parameter WIDTH = 32
)(
    input  wire        clk,
    input  wire        rst,
    input  wire [WIDTH-1:0] x,
    input  wire [WIDTH-1:0] y,
    input  wire        start,
    output reg  [O_WIDTH-1:0] z,
    output wire        busy
);

    localparam O_WIDTH = 2*WIDTH;

    reg                  busy_r;
    reg  [WIDTH-1:0]    multiplier;
    reg  [O_WIDTH-1:0]  multiplicand;
    reg  [O_WIDTH-1:0]  product;
    reg  [7:0]          count;
    reg                  sign_r;

    wire [WIDTH-1:0]    one_w;
    wire [O_WIDTH-1:0]  one_ow;
    wire [WIDTH-1:0]    x_abs;
    wire [WIDTH-1:0]    y_abs;
    wire [O_WIDTH-1:0]  product_add;
    wire [O_WIDTH-1:0]  product_final;

    assign one_w        = {{(WIDTH-1){1'b0}}, 1'b1};
    assign one_ow       = {{(O_WIDTH-1){1'b0}}, 1'b1};
    assign x_abs        = x[WIDTH-1] ? (~x + one_w) : x;
    assign y_abs        = y[WIDTH-1] ? (~y + one_w) : y;
    assign product_add  = product + (multiplier[0] ? multiplicand : {O_WIDTH{1'b0}});
    assign product_final= sign_r ? (~product_add + one_ow) : product_add;
    assign busy         = busy_r;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            z            <= {O_WIDTH{1'b0}};
            busy_r       <= 1'b0;
            multiplier   <= {WIDTH{1'b0}};
            multiplicand <= {O_WIDTH{1'b0}};
            product      <= {O_WIDTH{1'b0}};
            count        <= 8'h0;
            sign_r       <= 1'b0;
        end else if (start && !busy_r) begin
            busy_r       <= 1'b1;
            multiplier   <= y_abs;
            multiplicand <= {{WIDTH{1'b0}}, x_abs};
            product      <= {O_WIDTH{1'b0}};
            count        <= 8'h0;
            sign_r       <= x[WIDTH-1] ^ y[WIDTH-1];
        end else if (busy_r) begin
            if (count == WIDTH - 1) begin
                z        <= product_final;
                busy_r   <= 1'b0;
            end else begin
                product      <= product_add;
                multiplicand <= multiplicand << 1;
                multiplier   <= multiplier >> 1;
                count        <= count + 8'h1;
            end
        end
    end
    
endmodule
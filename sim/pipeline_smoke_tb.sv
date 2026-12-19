`timescale 1ns / 1ps

// CPU 核级测试。取指接口下一拍应答，数据端口故意推迟应答。
module pipeline_smoke_tb;
    reg clk = 0;
    reg rst = 1;
    always #5 clk = !clk;

    wire fetch_req;
    wire [31:0] fetch_addr;
    reg fetch_valid = 0;
    reg [31:0] inst;
    wire [3:0] read_en, write_en;
    wire [31:0] data_addr, write_data;
    reg [2:0] read_delay = 0;
    reg [1:0] write_delay = 0;
    wire read_valid = read_delay[2];
    wire [31:0] read_data = read_valid ? 32'd39 : 32'hxxxxxxxx;
    integer reads = 0;
    integer writes = 0;

    cpu_core dut (
        .cpu_clk(clk), .cpu_rst(rst),
        .ifetch_req(fetch_req), .ifetch_addr(fetch_addr),
        .ifetch_valid(fetch_valid), .ifetch_inst(inst),
        .daccess_ren(read_en), .daccess_rvalid(read_valid), .daccess_rdata(read_data),
        .daccess_wen(write_en), .daccess_wdata(write_data),
        .daccess_addr(data_addr), .daccess_wresp(write_delay[1])
    );

    always @(posedge clk) begin
        fetch_valid <= !rst && fetch_req;
        if (fetch_req) begin
            case (fetch_addr)
                32'h00: inst <= 32'h02000093; // addi x1, x0, 32
                32'h04: inst <= 32'h00808113; // addi x2, x1, 8   → x2 = 40
                32'h08: inst <= 32'h00012183; // lw   x3, 0(x2)   → x3 = 39
                32'h0c: inst <= 32'h00318213; // addi x4, x3, 3   → x4 = 42
                32'h10: inst <= 32'h00021463; // bne  x4, x0, +8
                32'h14: inst <= 32'h00012023; // sw   x0, 0(x2)   错误路径
                32'h18: inst <= 32'h00412223; // sw   x4, 4(x2)   结果写回
                32'h1c: inst <= 32'h0000006f; // jal  x0, 0       原地循环
                default: inst <= 32'h00000013; // nop
            endcase
        end

        read_delay  <= {read_delay[1:0], |read_en};
        write_delay <= {write_delay[0], |write_en};
        if (!rst && |read_en) begin
            if (reads != 0 || data_addr !== 32'd40 || read_en !== 4'b1111)
                $fatal(1, "Unexpected load: addr=%h mask=%b prior_reads=%0d", data_addr, read_en, reads);
            reads <= reads + 1;
        end
        if (!rst && |write_en) begin
            if (reads != 1 || writes != 0 || data_addr !== 32'd44 ||
                write_en !== 4'b1111 || write_data !== 32'd42)
                $fatal(1, "Unexpected store: addr=%h mask=%b data=%h prior_writes=%0d",
                       data_addr, write_en, write_data, writes);
            writes <= writes + 1;
        end
    end

    initial begin
        if ($test$plusargs("wave")) begin
            $dumpfile("pipeline_smoke.vcd");
            $dumpvars(0, pipeline_smoke_tb);
        end
        repeat (3) @(negedge clk);
        rst = 0;
        repeat (80) @(negedge clk);
        if (reads != 1 || writes != 1)
            $fatal(1, "Timed out: reads=%0d writes=%0d", reads, writes);
        $display("PASS: load [0x28] = 39; store [0x2c] = 42; wrong-path store suppressed.");
        $finish;
    end
endmodule

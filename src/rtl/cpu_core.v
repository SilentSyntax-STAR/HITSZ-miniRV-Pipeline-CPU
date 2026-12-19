`timescale 1ns / 1ps

`include "defines.vh"

module cpu_core(
    input  wire         cpu_rst,
    input  wire         cpu_clk,

    // Instruction Fetch Interface
    output wire         ifetch_req   /* verilator public */ ,
    output wire [31:0]  ifetch_addr  /* verilator public */ ,
    input  wire         ifetch_valid /* verilator public */ ,
    input  wire [31:0]  ifetch_inst,
    
    // Data Access Interface
    output reg  [ 3:0]  daccess_ren,
    output reg  [31:0]  daccess_addr,
    input  wire         daccess_rvalid,
    input  wire [31:0]  daccess_rdata,
    output reg  [ 3:0]  daccess_wen,
    output reg  [31:0]  daccess_wdata,
    input  wire         daccess_wresp
);

    localparam [31:0] NOP_INST = 32'h0000_0013; //addi x0, x0, 0当作空指令

    // PC and NPC
    wire [31:0] pc;
    wire [31:0] npc;
    wire [31:0] pc4;
    wire [31:0] inst;
    wire [31:0] npc_offset;

    // Controller
    wire [ 1:0] npc_op;
    wire [ 1:0] rf_wsel;
    wire [ 2:0] sext_op;
    wire [ 4:0] alu_op;
    wire        alua_sel;
    wire        alub_sel;
    wire [ 2:0] ram_rop;
    reg  [ 2:0] ram_rop_r;
    wire [ 3:0] ram_wop;
    wire        is_mul;
    wire        is_div;
    wire        is_mul_div;
    reg         mul_div_flag;       // 乘除法运算的标志位信号

    // Register File
    wire [31:0] rf_rd1;
    wire [31:0] rf_rd2;
    wire [31:0] rf_rd3;
    wire        rf_we;
    wire        rf_we1;
    reg  [ 4:0] rf_wR_r;
    wire [ 4:0] rf_wR;
    wire  [31:0] rf_wD;

    // Signed Extension
    wire [31:0] ext;

    // ALU
    wire [31:0] alu_a;
    wire [31:0] alu_b;
    wire [31:0] alu_c;
    reg  [31:0] alu_c_r;
    wire        br;
    wire        mul_div_busy;
    
    // Memory Access
    wire [ 3:0] da_ren;
    wire [31:0] da_addr;
    wire [ 3:0] da_wen;
    wire [31:0] da_wdata;
    wire [31:0] ram_ext;
    wire        is_ld_st;
    reg         ld_st_flag;
    wire        ld_st_done;         // 访存完成的标志位信号

    wire        inst_finished;      // 指令执行完成的标志位信号
    reg         inst_finished_r;
    
    // ID阶段是否发生RAW数据冒险
    wire id_data_hazard;
    
    // 前递后的ID阶段源操作数
    wire [31:0] id_rs1_value;
    wire [31:0] id_rs2_value;

    // 各阶段是否有可前递的数据
    wire        ex_forward_valid;
    wire        mem_forward_valid;
    wire        wb_forward_valid;

    // EX阶段可以提供的写回数据
    wire [31:0] ex_forward_data;

    // EX中的结果是否暂时还不能使用
    wire        ex_result_not_ready;
    
    // EX阶段确认跳转
    wire        ex_redirect;
    wire [31:0] ex_target;
    
    // MEM阶段的访存状态
    wire mem_is_load;
    wire mem_is_store;
    wire mem_is_ld_st;
    wire mem_stall;
    
    // 当前周期是否真正发出一次访存请求
    wire mem_req_issue;
    
    // EX阶段乘除法暂停状态
wire        ex_is_mul_div_inst;
wire        mul_div_start;
wire        mul_div_done;
wire        mul_div_stall;

// 访存暂停或乘除法暂停的总暂停信号
wire        pipeline_stall;

// 实际送进ALU的操作码
wire [4:0]  alu_op_exec;

// 记录当前EX中的乘除法是否已经启动
reg         mul_div_started;

   // 记录本条访存指令的请求是否已经发出
    reg  mem_req_sent;

    /***************************** IF *****************************/
    reg [31:0] if_req_pc_r;
    
    // 暂停期间临时保存已经从IROM返回的下一条指令
    reg         if_buf_valid;
    reg  [31:0] if_buf_pc;
    reg  [31:0] if_buf_inst;
    
    // 正常时遇到数据冒险就停止取指；
    // 但EX确认跳转时，跳转优先级最高，必须立即请求正确地址
    assign ifetch_req =
    !cpu_rst &&
    !pipeline_stall &&
    (ex_redirect || !id_data_hazard);

    // 正常取当前pc；跳转时直接请求目标地址
    assign ifetch_addr =ex_redirect ? ex_target : pc;

    assign npc_offset = (npc_op == `NPC_JALR) ? alu_c : ext;

    NPC U_NPC (
        .op         (`NPC_PC4),
        .pc         (pc),
        .offset     (32'h0),
        .br         (1'b0),
        .npc        (npc),
        .pc4        (pc4)
    );

    PC U_PC (
        .clk        (cpu_clk),
        .rst        (cpu_rst),
        .npc        (ex_redirect ? (ex_target + 32'h4) : npc),
        .fetch      (ifetch_req),// 每发出一次取指请求，PC就准备好下一条指令的地址。
        .pc         (pc)
    );

    always @(posedge cpu_clk or posedge cpu_rst) begin
        if (cpu_rst)
            if_req_pc_r <= 32'h0;
        else if (ifetch_req)
            if_req_pc_r <= ifetch_addr;
    end
    
    // 数据冒险刚发生时，把已经返回的下一条指令保存起来
always @(posedge cpu_clk or posedge cpu_rst) begin
    if (cpu_rst) begin
        if_buf_valid <= 1'b0;
        if_buf_pc    <= 32'h0;
        if_buf_inst  <= NOP_INST;
    end else if (pipeline_stall) begin //如果访存没有完成，流水线需要等待
    // 访存暂停刚开始时，可能已有一条取指结果返回，先缓存
    if (ifetch_valid && !if_buf_valid) begin
        if_buf_valid <= 1'b1;
        if_buf_pc    <= if_req_pc_r;
        if_buf_inst  <= ifetch_inst;
    end
    end else if (ex_redirect) begin
        // 发生跳转，缓存里是错误路径的指令，必须丢弃
        if_buf_valid <= 1'b0;
        if_buf_pc    <= 32'h0;
        if_buf_inst  <= NOP_INST;
    end else if (id_data_hazard) begin
        if (ifetch_valid && !if_buf_valid) begin
            if_buf_valid <= 1'b1;
            if_buf_pc    <= if_req_pc_r;
            if_buf_inst  <= ifetch_inst;
        end
    end else if (if_buf_valid) begin
        // 暂停解除后，缓存指令将被送入IF/ID
        if_buf_valid <= 1'b0;
    end
end
    
    /*********************** IF/ID流水寄存器 ***********************/
    reg         id_valid;
    reg  [31:0] id_pc;
    reg  [31:0] id_inst;
    
    always @(posedge cpu_clk or posedge cpu_rst) begin
    if (cpu_rst) begin
        id_valid <= 1'b0;
        id_pc    <= 32'h0;
        id_inst  <= NOP_INST;
    end else if (pipeline_stall) begin
    // 访存未完成：IF/ID保持原值
    id_valid <= id_valid;
    id_pc    <= id_pc;
    id_inst  <= id_inst;
    end else if (ex_redirect) begin
    // 要跳转，ID里是沿PC+4错误取来的指令，清空
        id_valid <= 1'b0;
        id_pc    <= 32'h0;
        id_inst  <= NOP_INST;
    end else if (id_data_hazard) begin
        // ID发生数据冒险：保持当前ID指令不动
        id_valid <= id_valid;
        id_pc    <= id_pc;
        id_inst  <= id_inst;
    end else if (if_buf_valid) begin
        // 暂停解除：先执行缓存起来的指令
        id_valid <= 1'b1;
        id_pc    <= if_buf_pc;
        id_inst  <= if_buf_inst;
    end else if (ifetch_valid) begin
        // 正常接收IROM返回的指令
        id_valid <= 1'b1;
        id_pc    <= if_req_pc_r;
        id_inst  <= ifetch_inst;
    end else begin
        id_valid <= 1'b0;
        id_pc    <= 32'h0;
        id_inst  <= NOP_INST;
    end
end
    
    /***************************** ID *****************************/
    assign inst = id_valid ? id_inst : NOP_INST;
    
    // 当前ID阶段指令的寄存器编号和opcode
wire [6:0] id_opcode;
wire [4:0] id_rs1;
wire [4:0] id_rs2;

assign id_opcode = inst[6:0];
assign id_rs1    = inst[19:15];
assign id_rs2    = inst[24:20];

// 当前指令是否真的会读取rs1、rs2
wire id_use_rs1;
wire id_use_rs2;

assign id_use_rs1 =
    id_valid &&
    ((id_opcode == 7'b0110011) ||  // R型：ADD、SUB、MUL等
     (id_opcode == 7'b0010011) ||  // I型运算：ADDI、XORI等
     (id_opcode == 7'b0000011) ||  // Load
     (id_opcode == 7'b0100011) ||  // Store
     (id_opcode == 7'b1100011) ||  // Branch
     (id_opcode == 7'b1100111));   // JALR

assign id_use_rs2 =
    id_valid &&
    ((id_opcode == 7'b0110011) ||  // R型
     (id_opcode == 7'b0100011) ||  // Store
     (id_opcode == 7'b1100011));   // Branch

    Controller U_CU (
        // input
        .opcode         (inst[6:0]),
        .funct3         (inst[14:12]),
        .funct7         (inst[31:25]),
        // output
        .npc_op         (npc_op),
        .sext_op        (sext_op),
        .alu_op         (alu_op),
        .alua_sel       (alua_sel),
        .alub_sel       (alub_sel),
        .is_mul         (is_mul),
        .is_div         (is_div),
        .ram_r_op       (ram_rop),
        .ram_w_op       (ram_wop),
        .rf_we          (rf_we),
        .rf_wsel        (rf_wsel)
    );

    RF U_RF (
        .clk        (cpu_clk),
        .rR1        (inst[19:15]),
        .rR2        (inst[24:20]),
        .rD1        (rf_rd1),
        .rD2        (rf_rd2),
        .we         (rf_we1),
        .wR         (rf_wR),
        .wD         (rf_wD)
    );

    SEXT U_SEXT (
        .op         (sext_op),
        .imm        (inst[31:7]),
        .ext        (ext)
    );
    
    /*********************** ID/EX流水寄存器 ***********************/

    // 这条指令是否有效
   reg         ex_valid;

   // 当前指令自己的PC、PC+4
   reg  [31:0] ex_pc;
   reg  [31:0] ex_pc4;

   // ID阶段从寄存器堆中读出的两个操作数
   reg  [31:0] ex_rs1_data;
   reg  [31:0] ex_rs2_data;

   // ID阶段扩展完成的立即数
   reg  [31:0] ex_ext;

      // rs1、rs2、rd的寄存器编号
   reg  [ 4:0] ex_rs1;
   reg  [ 4:0] ex_rs2;
   reg  [ 4:0] ex_rd;

   // 当前指令自己的控制信号
   reg  [ 1:0] ex_npc_op;
   reg  [ 1:0] ex_rf_wsel;
   reg  [ 4:0] ex_alu_op;
   reg         ex_alua_sel;
   reg         ex_alub_sel;
   reg  [ 2:0] ex_ram_rop;
   reg  [ 3:0] ex_ram_wop;
   reg         ex_is_mul;
   reg         ex_is_div;
   reg         ex_rf_we;
    
    
   // 时钟更新逻辑
   always @(posedge cpu_clk or posedge cpu_rst) begin
    if (cpu_rst) begin
        ex_valid    <= 1'b0;
        ex_pc       <= 32'h0;
        ex_pc4      <= 32'h0;
        ex_rs1_data <= 32'h0;
        ex_rs2_data <= 32'h0;
        ex_ext      <= 32'h0;
        ex_rs1      <= 5'h0;
        ex_rs2      <= 5'h0;
        ex_rd       <= 5'h0;

        // 控制信号设成安全的默认值
        ex_npc_op   <= `NPC_PC4;
        ex_rf_wsel  <= `WB_ALU;
        ex_alu_op   <= `ALU_ADD;
        ex_alua_sel <= 1'b0;
        ex_alub_sel <= 1'b0;
        ex_ram_rop  <= `RAM_EXT_N;
        ex_ram_wop  <= `RAM_WE_N;
        ex_is_mul   <= 1'b0;
        ex_is_div   <= 1'b0;
        ex_rf_we    <= 1'b0;
    end else if (pipeline_stall) begin
    // 什么都不更新，ID/EX所有寄存器保持原值
    end else if (ex_redirect) begin
    // 要跳转，ID中的错误路径指令不能进入EX
        ex_valid   <= 1'b0;
        ex_rf_we   <= 1'b0;
        ex_ram_rop <= `RAM_EXT_N;
        ex_ram_wop <= `RAM_WE_N;
        ex_is_mul  <= 1'b0;
        ex_is_div  <= 1'b0;
    end else if (id_data_hazard) begin  //在ID/EX冒险时插入气泡
        ex_valid   <= 1'b0;
        ex_rf_we   <= 1'b0;
        ex_ram_rop <= `RAM_EXT_N;
        ex_ram_wop <= `RAM_WE_N;
        ex_is_mul  <= 1'b0;
        ex_is_div  <= 1'b0;
    end else begin
        // 把当前ID阶段的内容送进EX阶段
        ex_valid    <= id_valid;

        ex_pc       <= id_pc;
        ex_pc4      <= id_pc + 32'h4;  //要保存PC+4因为JAL和JALR会把PC+4写回rd
        
        // 保存经过前递选择后的真正操作数
        ex_rs1_data <= id_rs1_value;
        ex_rs2_data <= id_rs2_value;
        ex_ext      <= ext;
        
        //保存寄存器编号，方便判断是否发生冒险
        ex_rs1      <= inst[19:15];
        ex_rs2      <= inst[24:20];
        ex_rd       <= inst[11:7];

        ex_npc_op   <= npc_op;
        ex_rf_wsel  <= rf_wsel;
        ex_alu_op   <= alu_op;
        ex_alua_sel <= alua_sel;
        ex_alub_sel <= alub_sel;

        // 没有真实指令时，不允许产生访存、乘除法或写回操作
        ex_ram_rop  <= id_valid ? ram_rop : `RAM_EXT_N;
        ex_ram_wop  <= id_valid ? ram_wop : `RAM_WE_N;
        ex_is_mul   <= id_valid & is_mul;
        ex_is_div   <= id_valid & is_div;
        ex_rf_we    <= id_valid & rf_we;
    end
end
   
    
    // 遇到访存指令时, 拉高ld_st_flag标志位，表示正在执行访存指令
    assign is_ld_st = (ram_rop != `RAM_EXT_N) | (ram_wop != `RAM_WE_N);
    always @(posedge cpu_clk or posedge cpu_rst) begin
        if      (cpu_rst)    ld_st_flag <= 1'b0;
        else if (is_ld_st)   ld_st_flag <= 1'b1;
        else if (ld_st_done) ld_st_flag <= 1'b0;
    end

    // 遇到乘除法指令时，拉高mul_div_flag标志位，表示正在执行乘除法指令
    assign is_mul_div = is_mul | is_div;
    always @(posedge cpu_clk or posedge cpu_rst) begin
        if      (cpu_rst)       mul_div_flag <= 1'b0;
        else if (is_mul_div)    mul_div_flag <= 1'b1;
        else if (!mul_div_busy) mul_div_flag <= 1'b0;
    end

    // 访存、乘除法指令无法在1个时钟内执行完，故先把指令的目标寄存器缓存起来
    always @(posedge cpu_clk) begin
        if (is_ld_st | is_mul_div) rf_wR_r <= inst[11:7];
    end

    /***************************** EX *****************************/
    assign alu_a = ex_alua_sel ? ex_pc       : ex_rs1_data;
    assign alu_b = ex_alub_sel ? ex_ext      : ex_rs2_data;
    
    // 当前EX阶段是否是一条有效乘除法指令
assign ex_is_mul_div_inst =
    ex_valid && (ex_is_mul || ex_is_div);

// 只在乘除法第一次进入EX、且没有更老的访存暂停时启动一次
assign mul_div_start =
    ex_is_mul_div_inst &&
    !mul_div_started &&
    !mem_stall;

// 已经启动，并且busy已经下降到0，说明结果准备完成
assign mul_div_done =
    ex_is_mul_div_inst &&
    mul_div_started &&
    !mul_div_busy;

// 乘除法从进入EX开始，一直暂停到运算完成
assign mul_div_stall =
    ex_is_mul_div_inst &&
    !mul_div_done;

// 访存暂停和乘除法暂停合并
    assign pipeline_stall = mem_stall | mul_div_stall;
    
// ALU内部通过op产生乘除法器start。
// 因此MUL/DIV操作码只能送一拍，避免busy下降后重复启动。
assign alu_op_exec =
    mul_div_start      ? ex_alu_op :
    ex_is_mul_div_inst ? `ALU_ADD  :
    ex_valid           ? ex_alu_op :
                         `ALU_ADD;
   
   always @(posedge cpu_clk or posedge cpu_rst) begin
    if (cpu_rst) begin
        mul_div_started <= 1'b0;
    end else if (!ex_is_mul_div_inst) begin
        // EX里已经不是乘除法，为下一条乘除法做准备
        mul_div_started <= 1'b0;
    end else if (mul_div_start) begin
        // 这一拍已经发出了启动信号
        mul_div_started <= 1'b1;
    end else if (mul_div_done) begin
        // 运算完成
        mul_div_started <= 1'b0;
    end
end
                               
    ALU U_ALU (
        .rst        (cpu_rst),
        .clk        (cpu_clk),
        .op         (alu_op_exec),
        .a          (alu_a),
        .b          (alu_b),
        .br         (br),
        .c          (alu_c),
        .busy       (mul_div_busy)
    );
    
    
    /*********************** EX阶段跳转判断 ***********************/

// JAL一定跳；JALR一定跳；分支指令只有br=1时跳
assign ex_redirect =
    ex_valid &&
    ((ex_npc_op == `NPC_JMP)  ||
     (ex_npc_op == `NPC_JALR) ||
     ((ex_npc_op == `NPC_BRA) && br));

// JALR目标是rs1+立即数，并把最低位清零
// JAL和分支目标都是"当前指令PC + 立即数"
assign ex_target =
    (ex_npc_op == `NPC_JALR)
    ? {alu_c[31:1], 1'b0}
    : ex_pc + ex_ext;
    
    /*********************** EX/MEM流水寄存器 **********************/

   reg         mem_valid;
   // 当前指令自己的PC和PC+4
   reg  [31:0] mem_pc;
   reg  [31:0] mem_pc4;

   // EX阶段产生的运算结果和其他数据
   reg  [31:0] mem_alu_c;
   reg  [31:0] mem_ext;
   reg  [31:0] mem_store_data;

   // 目标寄存器编号
   reg  [ 4:0] mem_rd;

   // 继续传向MEM、WB阶段的控制信号
   reg  [ 1:0] mem_rf_wsel;
   reg  [ 2:0] mem_ram_rop;
   reg  [ 3:0] mem_ram_wop;
   reg         mem_rf_we;
   
   always @(posedge cpu_clk or posedge cpu_rst) begin
    if (cpu_rst) begin
        // 复位后MEM阶段为空
        mem_valid      <= 1'b0;

        // 数据清零
        mem_pc         <= 32'h0;
        mem_pc4        <= 32'h0;
        mem_alu_c      <= 32'h0;
        mem_ext        <= 32'h0;
        mem_store_data <= 32'h0;
        mem_rd         <= 5'h0;

        // 控制信号设为安全值
        mem_rf_wsel    <= `WB_ALU;
        mem_ram_rop    <= `RAM_EXT_N;
        mem_ram_wop    <= `RAM_WE_N;
        mem_rf_we      <= 1'b0;
        
    end else if (pipeline_stall) begin
    // MEM中的访存指令必须保持在原位置等待响应
    
    end else begin
        // 把当前EX指令送入MEM
        mem_valid      <= ex_valid;

        mem_pc         <= ex_pc;
        mem_pc4        <= ex_pc4;
        mem_alu_c      <= alu_c;
        mem_ext        <= ex_ext;
        mem_store_data <= ex_rs2_data;
        mem_rd         <= ex_rd;

        mem_rf_wsel    <= ex_rf_wsel;

        // EX是气泡时，必须关闭读写访存
        mem_ram_rop    <= ex_valid ? ex_ram_rop : `RAM_EXT_N;
        mem_ram_wop    <= ex_valid ? ex_ram_wop : `RAM_WE_N;

        // 只有有效指令才允许以后写回
        mem_rf_we      <= ex_valid & ex_rf_we;
    end
end

    /***************************** MEM *****************************/
    
    // MEM阶段当前是一条Load指令
assign mem_is_load =
    mem_valid &&
    (mem_ram_rop != `RAM_EXT_N);

    // MEM阶段当前是一条Store指令
assign mem_is_store =
    mem_valid &&
    (mem_ram_wop != `RAM_WE_N);

    // MEM阶段当前是任意访存指令
assign mem_is_ld_st =
    mem_is_load | mem_is_store;
    
    // Load可以正常发出。
// Store如果和前一条指令的WB写回处于同一周期，就等待一拍，
// 先让更老的WB指令完成提交，再执行Store。
assign mem_req_issue =
    mem_is_ld_st &&
    !mem_req_sent &&
    !(mem_is_store && rf_we1);
    
    MREQ U_MEM_REQ (
        .ram_addr   (mem_alu_c),

        .ram_rop    (mem_ram_rop),
        .da_ren     (da_ren),
        .da_addr    (da_addr),

        .ram_wop    (mem_ram_wop),
        .ram_wdata  (mem_store_data),
        .da_wen     (da_wen),
        .da_wdata   (da_wdata)
    );

    MEXT U_MEM_EXT (
        .op             (mem_ram_rop),
        .din            (daccess_rdata),
        .byte_offs      (mem_alu_c[1:0]),
        .ext            (ram_ext)
    );

    always @(posedge cpu_clk) if (is_ld_st) alu_c_r   <= alu_c;
    always @(posedge cpu_clk) if (is_ld_st) ram_rop_r <= ram_rop;

    // Interface to Bus
    always @(*) begin
        daccess_ren   = 4'h0;
        daccess_addr  = 32'h0;
        daccess_wen   = 4'h0;
        daccess_wdata = 32'h0;
        // 每条Load/Store只在第一次进入MEM时发一拍请求,避免同一条 Store 被重复写入
        if (mem_req_issue) begin
        daccess_ren   = da_ren;
        daccess_addr  = da_addr;
        daccess_wen   = da_wen;
        daccess_wdata = da_wdata;
    end
end

    // Load等待读数据有效；Store等待写响应
assign ld_st_done =
    (mem_is_load  && daccess_rvalid) |
    (mem_is_store && daccess_wresp);

// 访存指令尚未完成时，暂停整个流水线
assign mem_stall =
    mem_is_ld_st && !ld_st_done;
    
    always @(posedge cpu_clk or posedge cpu_rst) begin
    if (cpu_rst) begin
        mem_req_sent <= 1'b0;

    end else if (!mem_is_ld_st) begin
        // MEM里已经不是访存指令
        mem_req_sent <= 1'b0;

    end else if (ld_st_done) begin
        // 当前访存已经完成
        mem_req_sent <= 1'b0;

    end else if (mem_req_issue) begin
        // 只有真正向总线发出请求后，才记录为已发送
        mem_req_sent <= 1'b1;
    end
end
    
    /*********************** MEM写回数据选择 ***********************/

    reg [31:0] mem_wb_data;

always @(*) begin
    mem_wb_data = 32'h0;

    case (mem_rf_wsel)
        `WB_ALU: mem_wb_data = mem_alu_c;
        `WB_RAM: mem_wb_data = ram_ext;
        `WB_PC4: mem_wb_data = mem_pc4;
        `WB_EXT: mem_wb_data = mem_ext;
        default: mem_wb_data = 32'h0;
    endcase
end

    /*********************** MEM/WB流水寄存器 **********************/

    reg         wb_valid;
    reg  [31:0] wb_pc;
    reg  [ 4:0] wb_rd;
    reg  [31:0] wb_data;
    reg         wb_rf_we;
    // 当前WB流水项是否已经写回过，防止暂停期间重复提交
    reg wb_committed;
    
    /*********************** 数据前递逻辑 **************************/

// EX阶段准备写回的数据。
// 普通ALU指令前递alu_c；JAL/JALR前递PC+4；LUI前递立即数。
assign ex_forward_data =
    (ex_rf_wsel == `WB_PC4) ? ex_pc4 :
    (ex_rf_wsel == `WB_EXT) ? ex_ext :
                              alu_c;

// EX结果可以前递的条件：
// 1. 是有效写寄存器指令；
// 2. 目标不是x0；
// 3. 不是仍未得到数据的Load；
// 4. 如果是乘除法，必须已经完成。
assign ex_forward_valid =
    ex_valid &&
    ex_rf_we &&
    (ex_rd != 5'h0) &&
    (ex_rf_wsel != `WB_RAM) &&
    (!ex_is_mul_div_inst || mul_div_done);

// MEM结果可以前递。
// Load只有在daccess_rvalid有效时，ram_ext才是真正的数据。
assign mem_forward_valid =
    mem_valid &&
    mem_rf_we &&
    (mem_rd != 5'h0) &&
    ((mem_rf_wsel != `WB_RAM) || daccess_rvalid);

// WB阶段的数据已经准备完成，可以直接前递。
assign wb_forward_valid =
    wb_valid &&
    wb_rf_we &&
    (wb_rd != 5'h0);

// rs1前递选择，越靠前的流水级优先级越高。
assign id_rs1_value =
    (id_use_rs1 && ex_forward_valid  && (ex_rd  == id_rs1)) ? ex_forward_data :
    (id_use_rs1 && mem_forward_valid && (mem_rd == id_rs1)) ? mem_wb_data     :
    (id_use_rs1 && wb_forward_valid  && (wb_rd  == id_rs1)) ? wb_data         :
                                                               rf_rd1;

// rs2前递选择。
assign id_rs2_value =
    (id_use_rs2 && ex_forward_valid  && (ex_rd  == id_rs2)) ? ex_forward_data :
    (id_use_rs2 && mem_forward_valid && (mem_rd == id_rs2)) ? mem_wb_data     :
    (id_use_rs2 && wb_forward_valid  && (wb_rd  == id_rs2)) ? wb_data         :
                                                               rf_rd2;
    
    /*********************** RAW数据冒险检测 ***********************/

// ID读取的rs1与EX准备写回的rd冲突
// 当前ID阶段是否是有效的乘除法指令
wire id_is_mul_div_inst;

// 当前EX阶段是否是Load或Store
wire ex_is_ld_st_inst;

// ID中的乘除法是否需要等待前面的访存指令
wire id_muldiv_wait_mem;

assign id_is_mul_div_inst =
    id_valid &&
    (is_mul || is_div);

assign ex_is_ld_st_inst =
    ex_valid &&
    ((ex_ram_rop != `RAM_EXT_N) ||
     (ex_ram_wop != `RAM_WE_N));

assign id_muldiv_wait_mem =
    id_is_mul_div_inst &&
    (ex_is_ld_st_inst || mem_is_ld_st);

// EX中哪些结果当前还不能前递：
// Load的数据尚未从内存返回；
// 乘除法的数据尚未计算完成。
assign ex_result_not_ready =
    ex_valid &&
    ex_rf_we &&
    (ex_rd != 5'h0) &&
    ((ex_rf_wsel == `WB_RAM) ||
     (ex_is_mul_div_inst && !mul_div_done));

// ID的rs1依赖EX中尚未准备好的结果。
wire rs1_id_ex_hazard =
    id_use_rs1 &&
    ex_result_not_ready &&
    (ex_rd == id_rs1);

// ID的rs2依赖EX中尚未准备好的结果。
wire rs2_id_ex_hazard =
    id_use_rs2 &&
    ex_result_not_ready &&
    (ex_rd == id_rs2);

// 现在只有"无法前递"的情况才暂停。
// MEM、WB相关已经可以通过前递解决，不再暂停。
assign id_data_hazard =
    rs1_id_ex_hazard |
    rs2_id_ex_hazard |
    id_muldiv_wait_mem;
    
    always @(posedge cpu_clk or posedge cpu_rst) begin
    if (cpu_rst) begin
        wb_valid <= 1'b0;
        wb_pc    <= 32'h0;
        wb_rd    <= 5'h0;
        wb_data  <= 32'h0;
        wb_rf_we <= 1'b0;
        wb_committed <= 1'b0;
    end else if (pipeline_stall) begin
        // 流水线暂停时，MEM/WB内容保持不变。
        // 但WB中更老的指令仍允许提交一次。
        if (rf_we1)
            wb_committed <= 1'b1;
    end else begin
        // 流水线继续，装入新的MEM阶段指令
        wb_valid <= mem_valid;
        wb_pc    <= mem_pc;
        wb_rd    <= mem_rd;
        wb_data  <= mem_wb_data;
        wb_rf_we <= mem_valid & mem_rf_we;

        // 新的WB流水项还没有提交
        wb_committed <= 1'b0;
    end
end


    /***************************** WB *****************************/
    // WB阶段有真实指令、需要写寄存器，并且目标不是x0时才写回
    assign rf_we1 = wb_valid & wb_rf_we & (wb_rd != 5'h0) & !wb_committed;

    // 写回目标寄存器
    assign rf_wR = wb_rd;

    // 写回数据
    assign rf_wD = wb_data;


    /********************* Your CPU ends here *********************/

`ifdef RUN_TRACE
    wire [31:0] debug_wb_pc    /* verilator public */ ;     // WB阶段的PC
    wire        debug_wb_rf_we /* verilator public */ ;     // WB阶段的寄存器写使能
    wire [ 4:0] debug_wb_rf_wR /* verilator public */ ;     // WB阶段的目标寄存器   (若wb_rf_we为0，此项可为任意值)
    wire [31:0] debug_wb_rf_wD /* verilator public */ ;     // WB阶段写入寄存器的值 (若wb_rf_we为0，此项可为任意值)

    wire [31:0] debug_mem_pc    /* verilator public */ ;    // MEM阶段的PC
    wire [ 3:0] debug_mem_we    /* verilator public */ ;    // MEM阶段写访存时的写使能
    wire [31:0] debug_mem_waddr /* verilator public */ ;    // MEM阶段写访存时的写地址 (若mem_we为0，此项可为任意值)
    wire [31:0] debug_mem_wdata /* verilator public */ ;    // MEM阶段写访存时的写数据 (若mem_we为0，此项可为任意值)

    assign debug_wb_pc    = wb_pc;
    assign debug_wb_rf_we = rf_we1;
    assign debug_wb_rf_wR = rf_wR;
    assign debug_wb_rf_wD = rf_wD;

    assign debug_mem_pc    = mem_pc;
    assign debug_mem_we    = daccess_wen;
    assign debug_mem_waddr = daccess_addr;
    assign debug_mem_wdata = daccess_wdata;
`endif

endmodule

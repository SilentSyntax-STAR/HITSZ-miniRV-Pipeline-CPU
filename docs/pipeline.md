# 跟着一条 `lw` 读五级流水线

读下面三条指令时，可以先只追两个值：基址寄存器 `x1` 何时变成 `0x2004`？随后读出的数据何时能交给 `x6`？这两个值把译码、前递、访存等待和写回串在了同一段程序里。

## 五级各看什么

| 流水级 | 读代码时要回答的问题 | 关键符号 |
| --- | --- | --- |
| IF · 取指 | 请求哪个地址？暂停时，已经返回的一条指令存到哪里？ | `ifetch_req`、`ifetch_addr`、`if_req_pc_r`、`if_buf_valid` |
| ID · 译码 | 指令实际需要哪些源寄存器？最近一次写入的数据就绪了吗？ | `id_use_rs1`、`id_use_rs2`、`id_rs1_value`、`id_rs2_value` |
| EX · 执行 | ALU 算出运算结果、访存地址或跳转目标后，后续该做什么？ | `ex_valid`、`alu_c`、`ex_redirect`、`ex_target` |
| MEM · 访存 | 读写请求发过了吗？存储器是否已经响应？ | `mem_req_issue`、`mem_req_sent`、`daccess_rvalid`、`daccess_wresp` |
| WB · 写回 | 本拍是否真的写寄存器？暂停期间怎样避免重复提交？ | `wb_pc`、`rf_we1`、`wb_rd`、`wb_data`、`wb_committed` |

五级之间的寄存器和控制逻辑都在 [cpu_core.v](../src/rtl/cpu_core.v)。可以先找到两个源操作数的前递选择，再往前看这两个值如何在时钟上升沿进入 ID/EX 寄存器。

## 三条指令，两处数据依赖

以下采用课程报告里的初值与指令地址。第一条执行前令 `x1 = 0x2000`，内存 `0x2008` 处的字为 `0x0ff00ff0`。

```asm
# PC       指令                  计算结果
# 0x130
addi x1,  x1,  4              # x1 = 0x2004
# 0x134
lw   x14, 4(x1)               # x14 = Mem32[0x2008]
# 0x138
addi x6,  x14, 0              # x6 和 x14 最终相等
```

**第一处依赖是基址。** 当第一条 `addi` 处于 EX、`lw` 处于 ID 时，整数加法的结果已经可用。此时 `ex_forward_valid` 有效，`ex_rd` 与 `lw` 的 `id_rs1` 都是 1。译码端选择 `ex_forward_data`，把 `0x2004` 存入 ID/EX。随后 `lw` 在 EX 把基址加 4，得到读地址 `0x2008`。如果多条在途指令写同一个寄存器，选择顺序是 EX、MEM、WB，优先采用离当前指令最近的写入。

**第二处依赖是读回的数据。** 当 `lw` 处于 EX 时，ALU 算出的仍是地址。这一拍，后面的 `addi x6, x14, 0` 还读不到 `x14`。对于相邻进入流水线的三条指令，可以按以下事件查看波形。具体等待拍数取决于存储器的响应。

| 事件 | 观察信号 | 流水线动作 |
| --- | --- | --- |
| ID 中的 `addi` 要读 EX 中 `lw` 的目的寄存器 | `ex_result_not_ready = 1`、`rs1_id_ex_hazard = 1` | 在没有全局暂停时，IF/ID 保留 `addi`，ID/EX 插入气泡，`lw` 进入 MEM。 |
| MEM 向地址 `0x2008` 发出整字读请求 | `mem_req_issue = 1`、`daccess_ren = 4'hf` | 若当拍没有响应，`mem_req_sent` 记下已发出的请求。`mem_stall` 保持有效，流水寄存器等待。 |
| 读数据返回 | `daccess_rvalid = 1`、`daccess_rdata = 0x0ff00ff0` | `mem_forward_valid` 有效，ID 通过 `mem_wb_data` 取得读回的字。流水线恢复后，该值随 `addi` 进入 EX。 |
| 两条结果依次写回 | `rf_we1`、`wb_rd`、`wb_data` | 先看到 `x14` 写入，再看到 `x6` 写入相同的值。 |

读请求的地址和字节使能由 [MREQ.v](../src/rtl/MREQ.v) 生成。读回数据按操作宽度和地址低位经过 [MEXT.v](../src/rtl/MEXT.v) 扩展，再进入前递与写回路径。

## 区分两种暂停

- **`id_data_hazard`** 表示译码端目前不能发射这条指令。对于上面的 Load-Use 依赖，较早的 `lw` 必须继续向 MEM 前进，否则它永远拿不到返回数据。
- **`pipeline_stall`** 来自 `mem_stall | mul_div_stall`，表示访存或多周期乘除仍在进行。此时 IF/ID、ID/EX、EX/MEM 保持；已经位于 WB 的有效指令仍可写回一次，`wb_committed` 记录这次提交。

定义 `RUN_TRACE` 时，核心会导出 `debug_wb_pc`、`debug_wb_rf_we`、`debug_wb_rf_wR` 和 `debug_wb_rf_wD` 等内部调试信号。要检查最终结果，优先看写使能有效的那个周期。

本页沿用课程报告的指令序列与数据，信号名和前递路径按所收录的 `pipeline.zip` 核对。报告的另一版 SoC 波形使用 `forward_a_sel`、`pipeline_hold` 等信号，两版的前递选择位置和波形时刻有差异。[原课程报告](https://github.com/SilentSyntax-STAR/HITSZ-CS-study-materials/blob/2aa11b1de934652d91dff693feb6b6b4fd829897/计算机设计与实践/课程报告/1计算机设计与实践-报告模板-20260723.docx)

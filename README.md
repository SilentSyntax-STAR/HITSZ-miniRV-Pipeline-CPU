# miniRV 五级流水线 CPU

**2026 年夏季小学期 · HITSZ《计算机设计与实践》**

《计算机设计与实践》是哈尔滨工业大学（深圳）计算机科学与技术专业在**大二下学期的夏季小学期**开设的实验课。本仓库收录了课程小组完成的 miniRV 流水线 CPU 设计。

> [《计算机设计与实践》实验指导书](https://cpu-design.p.cs-lab.top/) · 若校外无法打开，可尝试通过 aTrust 接入校园网，或在校内连接校园网后访问。

小组用 Verilog 实现了 32 位 miniRV 处理器，将取指、译码、执行、访存和写回拆成五级。这份工程保留了连接本地指令 ROM 和数据 RAM 的流水线版本，可以单独仿真 CPU 核，也可以在 Vivado 中查看完整设计。

![五级流水线。EX、MEM、WB 的结果均可前递到 ID。](docs/datapath.svg)

## 从一次访存看流水线

假设一条 `lw` 刚读出数据，下一条 `addi` 就要用它。译码级什么时候可以拿到正确的值？如果存储器晚几拍才应答，CPU 会不会把同一个请求发两次？这两个问题可以沿着 [cpu_core.v](src/rtl/cpu_core.v) 中的三组信号读下去。

| 要观察的行为 | RTL 中的线索 |
| --- | --- |
| **前递** · 前面的加法刚算出地址，后面的指令就能使用 | `id_rs1_value`、`id_rs2_value` 在 EX、MEM、WB 和寄存器堆之间选择源操作数。 |
| **等待** · 遇到 Load-Use 依赖时保留后续指令，直到读数据就绪 | `id_data_hazard` 控制译码端停顿和气泡。进入访存后，`mem_req_sent` 记录已经发出的请求，`mem_stall` 等待应答。 |
| **重定向** · 分支成立时丢弃错误路径上的指令 | `ex_redirect` 与 `ex_target` 控制取指方向及年轻指令的清空。可以用一条本应被跳过的 `sw` 检查内存是否被误写。 |

想对照源码逐拍阅读，可以从 **[跟着一条 lw 读五级流水线](docs/pipeline.md)** 开始。文中使用课程报告的三条相邻指令，从基址 `0x2004` 追到读地址 `0x2008`，再追到目的寄存器的写回。

## 在本机跑一次自检

在仓库根目录运行以下命令。此路径只用到 **Icarus Verilog** 和源码中的 CPU 核，已用 Icarus Verilog 11.0 验证。

```sh
iverilog -g2012 -s pipeline_smoke_tb -o smoke.vvp -f sim/core.f
vvp smoke.vvp
```

测试先让两条相邻的加法指令算出地址 `0x28`，再让存储器延迟应答，返回十进制数 39。紧接着的指令加 3 得到 42，分支跳过一次错误路径上的写操作。最后，测试检查 CPU 是否恰好读取一次、且只把 42 写到 `0x2c` 一次。[自检指令与断言](sim/pipeline_smoke_tb.sv)

```text
PASS: load [0x28] = 39; store [0x2c] = 42; wrong-path store suppressed.
```

![自检实测波形，展示从数据冒险、延迟读回到分支重定向和正确写入的过程。](docs/smoke-wave.svg)

图中 85 ns 发起读请求，115 ns 数据才返回。175 ns 发出的写请求携带了正确的结果。运行 `vvp smoke.vvp +wave` 可以生成同一组信号的 `pipeline_smoke.vcd`，在 GTKWave 里从头查看。本次核级自检也已在 Vivado XSim 2025.2 中通过。

## 在 Vivado 中打开工程

原工程使用 Vivado 2025.1。安装 **Artix-7** 器件支持后，在已加载 Vivado 环境的终端中进入仓库根目录，运行以下命令。

```sh
vivado -mode batch -source scripts/create_project.tcl
```

打开生成的 `build/vivado/miniRV.xpr`。目标器件为 `xc7a35tcsg324-1`，顶层是 `miniRV_SoC`。工程脚本从 XCI 配置生成时钟和块存储器 IP，保留课程工程的存储器初值。默认指令镜像为 `ideal_pipeline.coe`，数据镜像为 `lw.coe`。[工程脚本](scripts/create_project.tcl) · [存储器初值](src/coe)

整理时使用的 Vivado 2025.2 环境缺少该器件包，建项在器件检查处停止。此次验证覆盖 CPU 核行为仿真，完整工程的综合、时序收敛和上板运行尚未在此环境复测。

| 从哪里看 | 能看到什么 |
| --- | --- |
| [cpu_core.v](src/rtl/cpu_core.v) | 五级之间的寄存器、前递优先级、暂停和分支重定向 |
| [Controller.v](src/rtl/Controller.v) · [ALU.v](src/rtl/ALU.v) | 指令译码、整数运算和多周期乘除单元的调用 |
| [cpu_top.v](src/rtl/cpu_top.v) | CPU 核的取指、读写接口怎样接到本地 IROM、DRAM |
| [soc_simple_tb.v](src/sim/soc_simple_tb.v) | 课程原有的 SoC 波形观察入口。默认指令镜像以 NOP 结尾，查看时请设定仿真时长。上面的核级自检会自动断言并结束。 |

## 项目来源与分工

本仓库从学习资料库的 `pipeline.zip` 整理而来。课程小组的完整设计还涉及 Cache、AXI 和外设，报告分别记录了流水线控制与 SoC 集成等分工。本仓库聚焦本地存储器版本的 CPU，保留原 RTL、IP 配置和板级约束。工程重建脚本、核级自检、示意图及源码导读是独立整理时补充的内容。[原始工程归档](https://github.com/SilentSyntax-STAR/HITSZ-CS-study-materials/blob/2aa11b1de934652d91dff693feb6b6b4fd829897/计算机设计与实践/代码/pipeline.zip) · [小组课程报告](https://github.com/SilentSyntax-STAR/HITSZ-CS-study-materials/tree/2aa11b1de934652d91dff693feb6b6b4fd829897/计算机设计与实践/课程报告)

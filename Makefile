# ============================================================
# EH2 Cosim 验证平台 — 顶层 Makefile（cosim-only 精简版 / 草稿）
# ============================================================
# 来源：eh2-veri v1.1 顶层 Makefile（1574 行）裁剪重整为 cosim 协同验证专用。
#
# 相对旧版的改动：
#   - 删 lint / formal / synth / demo / signoff_replay 五个 target
#   - 删旧的 `make run GOAL=...` 入口（wrapper.mk 调度，主流程不用）
#   - 删 Xcelium(compile_xlm) 路径（老服务器无 Xcelium）
#   - 删全部 deprecated alias；wave_nc → watch_wave（三形式/两模式）
#   - 删 700 行内嵌 HELP_TEXT，换成精简 help
#   - 保留：asm / cosim / compile / smoke / regress / compliance / watch_wave / signoff / clean
#   - 保留 VCS(主) + NC/irun(备选) 双路；产物按 build/<target>_<sim>/ 隔离；保留覆盖率
#
# 铁律：tracked 文件零绝对路径、零符号链接。机器相关路径全部走 env.mk（见 env.mk.example）。
# ============================================================

SHELL := /bin/bash

# 机器相关变量集中放 env.mk（SPIKE_CXX / NC_INSTALL / VCS_HOME 等），软引用、缺失不报错
-include env.mk

# ============================================================
# 目录与文件（全相对路径）
# ============================================================
RTL_DIR      := rtl/design
DUAL_THREAD_CONFIGS := dual_thread default_mt
IS_DUAL_THREAD_CONFIG := $(filter $(CONFIG),$(DUAL_THREAD_CONFIGS))
SNAPSHOTS    := $(if $(IS_DUAL_THREAD_CONFIG),rtl/snapshots/default_mt,rtl/snapshots/default)
RVVI_NHART := $(if $(IS_DUAL_THREAD_CONFIG),2,1)
TB_DIR       := dv/uvm/core_eh2
SHARED_DIR   := shared/rtl
COSIM_DIR    := dv/cosim
SCRIPTS_DIR  := $(TB_DIR)/scripts
DV_EXT_DIR   := $(TB_DIR)/riscv_dv_extension
RISCV_DV_DIR := vendor/google_riscv-dv
ASM_DIR      := tests/asm
BUILD_DIR    := build

# 每个仿真类 target 覆盖此变量 → 产物落各自岛屿 build/<target>_<sim>/
BUILD_SUBDIR ?= $(BUILD_DIR)/compile_$(SIMULATOR)
COMPLIANCE_BUILD_SUBDIR ?= $(BUILD_DIR)/compile_$(SIMULATOR)
COMPLIANCE_SIMV ?= $(CURDIR)/$(COMPLIANCE_BUILD_SUBDIR)/simv

DEFINES      := $(SNAPSHOTS)/common_defines.vh
RTL_F        := $(TB_DIR)/eh2_rtl.f
SHARED_F     := $(TB_DIR)/eh2_shared.f
TB_F         := $(TB_DIR)/eh2_tb.f

# clean 默认保留清单（删了要重跑数小时 / 签发证据）
CLEAN_PRESERVE_BUILD := r3b_final r4a_final nightly libcosim.so spike_objs compliance_tb_compile.log
CLEAN_PRESERVE_FIND  := $(foreach n,$(CLEAN_PRESERVE_BUILD),! -name '$(n)') ! -name 'archive_signoffs_*'

# ============================================================
# 用户可覆盖变量（详见 make help）
# ============================================================
CONFIG          ?= default
SEED            ?= 1
TEST            ?=
TESTLIST        ?= riscvdv
SIMULATOR       ?= vcs
VERBOSITY       ?= UVM_MEDIUM
TIMEOUT_NS      ?= 10000000
WAVES           ?= 0
COV             ?= 1
ITERATIONS      ?=
PARALLEL        ?= 4
OUT             ?=
SIM_OPTS        ?=

# sign-off
PROFILE         ?= full
GATE_ONLY       ?= 0
CLEANUP         ?= 0
SIGNOFF_OUT     ?= $(BUILD_DIR)/signoff_$(SIMULATOR)
SIGNOFF_OPTS    ?= --no-fail-on-skip-in-signoff
SIGNOFF_ITERATIONS ?=
SIGNOFF_MIN_LINE_COV       ?= 55
SIGNOFF_MIN_FUNCTIONAL_COV ?= 40
SIGNOFF_ALLOW_WARNINGS     ?= 1

# 各 target 自己的模式开关（互不复用，避免歧义）：
#   clean      : MODE=delete|archive
#   watch_wave : MODE=batch|live
#   compliance : SUITE=run|all|compile
MODE            ?=
SUITE           ?=

# clean
SCOPE           ?= full
DRY_RUN         ?= 0
FORCE           ?= 0

# 仿真器命令
VCS  := vcs
IRUN := irun

# NC UVM-1.2 源（由 NC_INSTALL 派生；NC_INSTALL 在 env.mk 设）
NC_UVM_HOME ?= $(NC_INSTALL)/tools/methodology/UVM/CDNS-1.2
export NC_INSTALL
export NC_UVM_HOME
export VCS_HOME

# ============================================================
# 覆盖率配置（对齐 lowRISC Ibex：line+tgl+assert+fsm+branch；dut-only scope）
# ============================================================
VCS_COV_METRICS := line+tgl+assert+fsm+branch
VCS_COV_HIER    := $(TB_DIR)/cover.cfg
VCS_FSM_CFG     := $(TB_DIR)/cov_fsm.cfg
VCS_FSM_RESET_FILTER := $(TB_DIR)/cov_fsm_reset_filter.cfg
# -cm_tgl structarr 在 VCS 2018 是 LCA 选项，需 -lca；若 license 不允许，删 structarr 与 -lca 即可
VCS_COMPILE_COV_OPTS := -lca \
                        -cm $(VCS_COV_METRICS) -cm_dir $(BUILD_SUBDIR)/cov \
                        -cm_hier $(VCS_COV_HIER) \
                        -cm_tgl portsonly -cm_tgl structarr \
                        -cm_report noinitial -cm_seqnoconst \
                        -cm_fsmcfg $(VCS_FSM_CFG) \
                        -cm_fsmresetfilter $(VCS_FSM_RESET_FILTER) \
                        -cm_fsmopt report2StateFsms+allowTmp+reportvalues+reportWait+upto64
VCS_RUN_COV_OPTS := -cm $(VCS_COV_METRICS) -cm_dir $(BUILD_SUBDIR)/cov \
                    -cm_name $(TEST)_$(SEED) +enable_eh2_fcov=1

# NC(irun) 覆盖率：用 cov_full_nc.ccf 限定 dut-only scope（cover.cfg 等价物）
NC_COV_CCF      := $(TB_DIR)/cov_full_nc.ccf
NC_COMPILE_COV_OPTS := -coverage all -covworkdir $(BUILD_SUBDIR)/cov_work -covoverwrite -covdut core_eh2_tb_top -covfile $(NC_COV_CCF)

# testlist 路由：directed / cosim / riscvdv(默认)
TESTLIST_PATH := $(if $(filter directed,$(TESTLIST)),$(TB_DIR)/directed_tests/directed_testlist.yaml,\
                 $(if $(filter cosim,$(TESTLIST)),$(TB_DIR)/directed_tests/cosim_testlist.yaml,\
                 $(DV_EXT_DIR)/testlist.yaml))

# ============================================================
# .PHONY
# ============================================================
.PHONY: help asm spike cosim rvviref compile compile_vcs compile_nc \
        smoke regress compliance watch_wave signoff clean

# ============================================================
# help
# ============================================================
define HELP_TEXT

EH2 Cosim 验证平台 — 顶层 Makefile 使用手册
============================================================

定位：
  本 Makefile 只服务 eh2-cosim-veri 的动态功能仿真 / cosim 流程。
  主 checker 是 RVVI-TRACE dump → 离线 tracecmp；异步 debug/interrupt/reset 类测试按 testlist
  使用 UVM agent / signature handshake。它不是 lint、formal、synth、STA、gate-level sim 入口。

机器前提：
  1. VCS 或 Incisive/irun。
  2. 支持 C++17 的 g++（系统 GCC 4.8.5 不够）。
  3. riscv32 gcc 工具链。
  4. 机器相关路径写在 env.mk；不要提交 env.mk。

快速入口：
  cp env.mk.example env.mk
  make spike
  make smoke
  make regress TESTLIST=cosim
  make signoff PROFILE=full

产物目录：
  build/smoke_<simulator>/       smoke 编译和运行产物
  build/regress_<simulator>/     regress 编译和运行产物
  build/signoff_<simulator>/     signoff 报告与 stage 产物
  build/rvviref/                 standalone reference CSV
  build/libcosim.so              Spike cosim DPI 共享库

全局变量（多数 target 可用）
------------------------------------------------------------
  CONFIG=default|dual_thread|default_mt
      选择 RTL snapshot。default 使用 rtl/snapshots/default，RVVI_NHART=1。
      dual_thread/default_mt 使用 rtl/snapshots/default_mt，RVVI_NHART=2。
      双线程 tracecmp 运行时通常还要加 SIM_OPTS="+rvvi_nhart=2"。

  SIMULATOR=vcs|nc
      选择仿真器。默认 vcs。nc 表示 Incisive/irun 备选路径。
      signoff 入口只接受 vcs 或 nc；底层 Python 可能显示更多 simulator 选项，但顶层不承诺支持。

  SEED=<int>
      run_regress/signoff 的基础随机 seed。默认 1。

  TEST=<name>
      regress/watch_wave 单测名。为空时 regress 跑整个 TESTLIST。

  TESTLIST=riscvdv|directed|cosim
      regress 的 testlist 路由：
        riscvdv  -> dv/uvm/core_eh2/riscv_dv_extension/testlist.yaml
        directed -> dv/uvm/core_eh2/directed_tests/directed_testlist.yaml
        cosim    -> dv/uvm/core_eh2/directed_tests/cosim_testlist.yaml

  ITERATIONS=<int>
      regress 覆盖 testlist 内每个测试的 iterations。默认使用 testlist 自带值。

  PARALLEL=<int>
      run_regress/signoff 并行作业数。默认 4。

  OUT=<dir>
      regress 输出目录。默认 build/regress_<simulator>。

  SIM_OPTS="<plusargs>"
      透传给仿真的 plusargs。常见值：
        +rvvi_nhart=2              双线程 tracecmp/ref 按 2 hart 处理
        +max_cycles=<N>            覆盖仿真 cycle 预算
        +timeout_ns=<N>            覆盖仿真时间预算
        +rvvi_elf=<path>           指定 RVVI/ref 使用的 ELF
        +rvvi_trace_file=<path>    指定 RVVI dump 文件

  COV=0|1
      是否编译/运行覆盖率选项。默认 1。

  WAVES=0|1
      是否打开波形 dump。默认 0。watch_wave 会强制相关运行带波形。

  VERBOSITY=<uvm-level>
      预留 UVM verbosity 变量。当前顶层命令没有统一透传；需要时用 SIM_OPTS 显式加 plusarg。

  TIMEOUT_NS=<int>
      watch_wave MODE=live 直接使用的仿真超时。默认 10000000。

机器/工具链变量（通常写在 env.mk）
------------------------------------------------------------
  SPIKE_DIR=<dir>
      Spike 源码目录。默认当前仓库的 vendor/spike。

  SPIKE_INSTALL=<dir>
      Spike 安装目录。默认 SPIKE_DIR/install。

  SPIKE_CXX=<path>
      构建 Spike / cosim 的 C++17 编译器。必须支持 C++17。

  SPIKE_CXXFLAGS="<flags>"
      cosim/ref 编译 flags。默认 -std=c++17 -static-libstdc++。

  SPIKE_BUILD=<dir>
      Spike 静态库解包目录。默认 build/spike_objs。

  RISCV_PREFIX=<prefix>
      RISC-V 工具链前缀。默认 riscv32-unknown-elf-。
      tests/asm 使用 RISCV_PREFIX + gcc/objcopy/objdump。

  RISCV_TESTS_FW=<dir>
      compliance 使用的 riscv-tests framework。默认 vendor/riscv-tests。

  RISCV_COMPLIANCE_FW=<dir>
      compliance framework 路径。默认 RISCV_TESTS_FW。

  NC_INSTALL=<dir>
      Incisive 安装根目录。用于 svdpi.h、UVM-1.2 和 NC/irun。

  VCS_HOME=<dir>
      VCS 安装根目录。用于 svdpi.h fallback。

  SVDPI_INCLUDE=<path-or-dir>
      覆盖 svdpi.h 查找结果。默认优先 NC_INSTALL/tools/include/svdpi.h，其次 VCS_HOME/include/svdpi.h。

  VCS=<cmd> / IRUN=<cmd>
      仿真器命令名。默认 vcs / irun。

target：make help
------------------------------------------------------------
用途：
  打印本帮助，不构建、不仿真。
常用：
  make help

target：make asm
------------------------------------------------------------
用途：
  编译 tests/asm/*.S，生成 .elf / .hex / .dis。smoke 会自动依赖 asm。
适用范围：
  顶层 smoke、rvviref、watch_wave 的本地汇编输入。
相关 option：
  RISCV_PREFIX=<prefix>  工具链前缀，默认 riscv32-unknown-elf-。
  ARCH=<isa>             传给 tests/asm/Makefile，默认 rv32imac。
  ABI=<abi>              传给 tests/asm/Makefile，默认 ilp32。
示例：
  make asm
  make asm RISCV_PREFIX=/opt/riscv/bin/riscv32-unknown-elf-

target：make spike
------------------------------------------------------------
用途：
  在 vendor/spike 内 configure/build/install Spike，安装到 SPIKE_INSTALL。
适用范围：
  首次建仓、清理后重建、升级 vendor/spike 后重建。
相关 option：
  SPIKE_DIR=<dir>        默认 vendor/spike。
  SPIKE_INSTALL=<dir>    默认 vendor/spike/install。
  SPIKE_CXX=<path>       C++17 编译器。
限制：
  会使用 vendor/spike/build 作为临时目录，完成后只保留 libsoftfloat.a 缓存。
示例：
  make spike
  make spike SPIKE_CXX=/opt/rh/devtoolset-9/root/usr/bin/g++

target：make cosim
------------------------------------------------------------
用途：
  构建 build/libcosim.so。该库链接库内 Spike，用于 RTL 仿真 DPI。
适用范围：
  compile、smoke、regress、signoff、watch_wave 都依赖或间接依赖它。
相关 option：
  SPIKE_DIR / SPIKE_INSTALL / SPIKE_BUILD / SPIKE_CXX / SPIKE_CXXFLAGS
  SVDPI_INCLUDE / NC_INSTALL / VCS_HOME
前提：
  先有 SPIKE_INSTALL，通常先跑 make spike。
示例：
  make cosim
  make cosim SVDPI_INCLUDE=/path/to/tools/include/svdpi.h

target：make rvviref
------------------------------------------------------------
用途：
  构建并运行 standalone EH2-Spike reference，输出 CSV trace。
适用范围：
  调试 reference 行为、离线比较前检查 ref retire 流。
相关 option：
  BINARY=<elf>           输入 ELF，默认 tests/asm/smoke.elf。
  RVVIREF_STEPS=<int>    ref 步进条数，默认 6。
  RVVIREF_LOG=<path>     输出 CSV，默认 build/rvviref/rvvi_ref_trace.csv。
  SPIKE_*                同 cosim。
示例：
  make rvviref
  make rvviref BINARY=tests/asm/smoke.elf RVVIREF_STEPS=20

target：make compile
------------------------------------------------------------
用途：
  编译 RTL/UVM testbench，不运行测试。
适用范围：
  手动预编译、验证仿真器环境、生成 simv/INCA_libs。
实际分支：
  SIMULATOR=vcs -> make compile_vcs，生成 BUILD_SUBDIR/simv。
  SIMULATOR=nc  -> make compile_nc，生成 BUILD_SUBDIR/INCA_libs。
相关 option：
  SIMULATOR=vcs|nc       默认 vcs。
  CONFIG=default|dual_thread|default_mt
  BUILD_SUBDIR=<dir>     默认 build/compile_<simulator>。
  COV=0|1                是否加入覆盖率编译选项。
  VCS=<cmd> / IRUN=<cmd>
  NC_UVM_HOME=<dir>      默认 NC_INSTALL/tools/methodology/UVM/CDNS-1.2。
  VCS_COV_METRICS / VCS_COV_HIER / VCS_FSM_CFG / VCS_FSM_RESET_FILTER
  NC_COV_CCF
示例：
  make compile
  make compile SIMULATOR=nc COV=0
  make compile CONFIG=dual_thread SIM_OPTS="+rvvi_nhart=2"

target：make smoke
------------------------------------------------------------
用途：
  构建 asm，编译 testbench，运行 tests/asm/smoke.hex。
适用范围：
  最小环境检查、提交前快速 sanity、双线程最小路径检查。
相关 option：
  SIMULATOR=vcs|nc
  CONFIG=default|dual_thread|default_mt
  SIM_OPTS="<plusargs>"  顶层会追加 +rvvi_elf 和 +rvvi_trace_file。
  COV=0|1
  WAVES=0|1
限制：
  smoke 固定 seed=1、UVM test 固定 core_eh2_base_test、binary 固定 tests/asm/smoke.hex。
示例：
  make smoke
  make smoke COV=0
  make smoke CONFIG=dual_thread SIM_OPTS="+rvvi_nhart=2"

target：make regress
------------------------------------------------------------
用途：
  编译 testbench 后运行 directed/cosim/riscvdv 回归。
适用范围：
  日常验证、单测复现、多 seed/多 iteration 回归。
相关 option：
  TESTLIST=riscvdv|directed|cosim
  TEST=<name>            只跑一个测试；为空则跑整个 TESTLIST。
  ITERATIONS=<int>       覆盖 testlist iterations。
  SEED=<int>             起始 seed。
  PARALLEL=<int>         并行数。
  OUT=<dir>              输出目录，默认 build/regress_<simulator>。
  SIMULATOR=vcs|nc
  CONFIG=default|dual_thread|default_mt
  SIM_OPTS="<plusargs>"
  COV=0|1
  WAVES=0|1
行为说明：
  TESTLIST=riscvdv 且 TEST 为空时，顶层附加 --min-passed 50。
  可比较测试会跑 RVVI dump + 离线 tracecmp；testlist 标记 tracecmp disabled 的异步测试走 UVM/signature 兜底。
示例：
  make regress TESTLIST=cosim
  make regress TESTLIST=directed TEST=directed_pmp_smoke
  make regress TESTLIST=riscvdv TEST=riscv_stress_test ITERATIONS=5 PARALLEL=4
  make regress TESTLIST=cosim CONFIG=dual_thread SIM_OPTS="+rvvi_nhart=2"

target：make compliance
------------------------------------------------------------
用途：
  运行 RISC-V compliance signature 流。
适用范围：
  官方 rv32ui/rv32um/rv32uc signature 检查。
相关 option：
  SUITE=run|all|compile
      run     默认入口，运行默认 compliance 集合。
      all     传给子目录 compliance-all。
      compile 只编译 compliance testbench，不运行 suite。
  SIMULATOR=vcs|nc
  COMPLIANCE_BUILD_SUBDIR=<dir>  默认 build/compile_<simulator>。
  COMPLIANCE_SIMV=<path>         默认 COMPLIANCE_BUILD_SUBDIR/simv。
  RISCV_COMPLIANCE_FW=<dir>
  RISCV_TESTS_FW=<dir>
  RISCV_PREFIX=<prefix>
  NC_INSTALL=<dir>
示例：
  make compliance
  make compliance SUITE=all
  make compliance SUITE=compile SIMULATOR=vcs

target：make watch_wave
------------------------------------------------------------
用途：
  跑指定 tests/asm/<TEST>.hex 并打开波形。
适用范围：
  人工 debug，小规模汇编测试波形查看。
必填：
  TEST=<name>            例如 TEST=smoke，对应 tests/asm/smoke.hex 和 smoke.elf。
模式：
  MODE=batch 或空：
      离线跑完再打开波形。
      SIMULATOR=vcs -> Verdi 打开 FSDB。
      SIMULATOR=nc  -> SimVision 打开 SHM。
  MODE=live：
      使用 irun GUI 边仿真边看，强制走 NC 命令路径，需要 X11。
相关 option：
  SIMULATOR=vcs|nc       MODE=batch 使用。
  CONFIG=default|dual_thread|default_mt
  SIM_OPTS="<plusargs>"  MODE=batch 透传；顶层追加 +rvvi_elf/+rvvi_trace_file。
  TIMEOUT_NS=<int>       MODE=live 使用。
  COV=0|1                compile 阶段覆盖率选项。
示例：
  make watch_wave TEST=smoke
  make watch_wave TEST=smoke SIMULATOR=nc
  make watch_wave TEST=smoke MODE=live
  make watch_wave TEST=smoke CONFIG=dual_thread SIM_OPTS="+rvvi_nhart=2"

target：make signoff
------------------------------------------------------------
用途：
  运行或评估 signoff profile，聚合报告、coverage 和 stage waiver。
适用范围：
  交付前验收、full profile 门控、复用既有结果做 gate-only 重评估。
相关 option：
  PROFILE=full|cosim|quick|nightly|riscvdv_smoke
      顶层默认 full。实际 stage 组合由 signoff.py 定义。
  SIMULATOR=vcs|nc
  SEED=<int>
  PARALLEL=<int>
  SIGNOFF_OUT=<dir>      默认 build/signoff_<simulator>。
  GATE_ONLY=0|1
      0：先 asm/compile，再运行 stage。
      1：不重新 asm/compile，只让 signoff.py gate-only 评估已有 stage result。
  SIGNOFF_ITERATIONS=<int>
      覆盖非 smoke stage 的 per-test iterations。
  COV=0|1
      COV=1 时传 --coverage，并使用下面两个 coverage gate。
  SIGNOFF_MIN_LINE_COV=<pct>        默认 55。
  SIGNOFF_MIN_FUNCTIONAL_COV=<pct>  默认 40。
  SIGNOFF_ALLOW_WARNINGS=0|1        默认 1；1 会传 --allow-warnings。
  WAVES=0|1                         1 会传 --waves。
  CLEANUP=0|1                       1 会在结束后尝试清理 lock 文件。
  SIGNOFF_OPTS="<args>"
      额外透传给 signoff.py。默认 --no-fail-on-skip-in-signoff。
      常用：--stages smoke,cosim、--dry-run、--skip-precheck、--no-html-report、
            --no-require-coverage、--coverage-path <path>、--stage-result STAGE=DIR。
行为说明：
  full 当前 stage：smoke / directed / cosim / riscvdv / compliance + coverage。
  directed stage 允许 signoff.py 记录的 threshold waiver；riscvdv 目标是 signoff 计数 395/395。
  2 个 tracked-broken CSR 测试由 skip_in_signoff 记录，不计入 riscvdv stage。
示例：
  make signoff PROFILE=full
  make signoff PROFILE=cosim COV=0
  make signoff PROFILE=full PARALLEL=8 SIGNOFF_ITERATIONS=3
  make signoff GATE_ONLY=1 SIGNOFF_OUT=build/signoff_vcs SIGNOFF_OPTS="--skip-precheck"
  make signoff SIGNOFF_OPTS="--stages smoke,cosim --dry-run"

target：make clean
------------------------------------------------------------
用途：
  清理可再生产物。默认保护长耗时缓存和签发证据。
相关 option：
  SCOPE=full|build|cov|vcs|nc|asm|docs
      full   默认。清 build 中可再生产物、tests/asm 产物、常见仿真临时文件。
      build  清 build/ 下可再生产物；默认保留保护项。
      cov    只清覆盖率数据库。
      vcs    清 build/*_vcs。
      nc     清 build/*_nc。
      asm    调用 tests/asm clean。
      docs   清 docs/build。
  FORCE=0|1
      0：保留 CLEAN_PRESERVE_BUILD / archive_signoffs_*。
      1：连保护项一起删，谨慎使用。
  MODE=delete|archive
      delete 或空：按 SCOPE 删除。
      archive：调用 scripts/clean_workspace.sh，可配 DRY_RUN。
  DRY_RUN=0|1
      MODE=archive 时传给清理脚本。
保护项：
  r3b_final、r4a_final、nightly、libcosim.so、spike_objs、compliance_tb_compile.log、archive_signoffs_*。
示例：
  make clean
  make clean SCOPE=cov
  make clean SCOPE=vcs
  make clean SCOPE=build FORCE=1
  make clean MODE=archive DRY_RUN=1

双线程 / SMT 用法
------------------------------------------------------------
  编译双线程 RTL snapshot：
    make compile CONFIG=dual_thread

  跑双线程 smoke：
    make smoke CONFIG=dual_thread SIM_OPTS="+rvvi_nhart=2"

  跑双线程 cosim directed：
    make regress TESTLIST=cosim CONFIG=dual_thread SIM_OPTS="+rvvi_nhart=2"

  注意：
    CONFIG=dual_thread/default_mt 负责 RTL snapshot 和编译期 RVVI_NHART=2。
    +rvvi_nhart=2 负责运行期离线 tracecmp/ref 按 2 hart 处理。

常见排障
------------------------------------------------------------
  找不到 svdpi.h：
    在 env.mk 设置 NC_INSTALL 或 VCS_HOME，或显式 SVDPI_INCLUDE=<dir-or-file>。

  系统 g++ 太老：
    在 env.mk 设置 SPIKE_CXX 为支持 C++17 的 g++。

  找不到 Spike install：
    先运行 make spike。

  riscv32 工具链找不到：
    设置 RISCV_PREFIX，或把 riscv32-unknown-elf-* 加到 PATH。

  想看 Python 参数全集：
    python3 dv/uvm/core_eh2/scripts/run_regress.py --help
    python3 dv/uvm/core_eh2/scripts/signoff.py --help

endef
export HELP_TEXT

help:
	@echo "$$HELP_TEXT"

# ============================================================
# build 目录
# ============================================================
$(BUILD_DIR):
	@mkdir -p $(BUILD_DIR)

# ============================================================
# cosim — 编译 Spike DPI libcosim.so
# ============================================================
LIBCOSIM := $(BUILD_DIR)/libcosim.so

# 机器相关路径，全部在 env.mk 设（tracked 文件零绝对路径）。
# SPIKE_CXX 必须是 C++17 编译器（系统 gcc 4.8.5 不行 → 用 devtoolset 的 g++ 等）。
SPIKE_DIR      ?= $(CURDIR)/vendor/spike
SPIKE_INSTALL  ?= $(SPIKE_DIR)/install
SPIKE_CXX      ?= g++
SPIKE_CXXFLAGS ?= -std=c++17 -static-libstdc++
SPIKE_BUILD    ?= $(BUILD_DIR)/spike_objs
RISCV_PREFIX   ?= riscv32-unknown-elf-
RISCV_TESTS_FW ?= $(CURDIR)/vendor/riscv-tests
RISCV_COMPLIANCE_FW ?= $(RISCV_TESTS_FW)

# svdpi.h 来源：优先 NC，其次 VCS；可用 SVDPI_INCLUDE=<dir> 覆盖
NC_INSTALL    ?=
SVDPI_INCLUDE ?= $(firstword \
  $(wildcard $(NC_INSTALL)/tools/include/svdpi.h) \
  $(wildcard $(VCS_HOME)/include/svdpi.h))
SVDPI_INCLUDE_DIR := $(dir $(SVDPI_INCLUDE))

spike:
	@echo "=== [spike] 库内构建 Spike (CXX=$(SPIKE_CXX)) ==="
	@if [ ! -d "$(SPIKE_DIR)" ]; then \
	  echo "ERROR: SPIKE_DIR=$(SPIKE_DIR) 不存在。请确认 vendor/spike 已拷入。"; exit 1; fi
	@cd $(SPIKE_DIR) && mkdir -p build && cd build && \
	  ../configure --prefix=$(SPIKE_DIR)/install --enable-commitlog --enable-misaligned CXX=$(SPIKE_CXX) CXXFLAGS="-std=c++17" && \
	  $(MAKE) -j4 && $(MAKE) install
	@tmp_softfloat=$$(mktemp) && \
	  cp $(SPIKE_DIR)/build/libsoftfloat.a $$tmp_softfloat && \
	  rm -rf $(SPIKE_DIR)/build && mkdir -p $(SPIKE_DIR)/build && \
	  mv $$tmp_softfloat $(SPIKE_DIR)/build/libsoftfloat.a
	@echo "=== [spike] 完成: $(SPIKE_INSTALL)/lib ==="

cosim: $(LIBCOSIM)

$(LIBCOSIM): $(COSIM_DIR)/spike_cosim.cc \
             $(COSIM_DIR)/spike_cosim.h | $(BUILD_DIR)
	@if [ -z "$(SPIKE_DIR)" ] || [ ! -d "$(SPIKE_INSTALL)" ]; then \
	  echo "ERROR: SPIKE_INSTALL=$(SPIKE_INSTALL) 不存在。请先运行 make spike。"; exit 1; fi
	@if [ -z "$(SVDPI_INCLUDE)" ]; then \
	  echo "ERROR: 找不到 svdpi.h。请在 env.mk 设 NC_INSTALL 或 VCS_HOME，或显式 SVDPI_INCLUDE=<dir>。"; exit 1; fi
	@echo "=== [cosim] 构建 libcosim.so (svdpi from: $(SVDPI_INCLUDE_DIR)) ==="
	@mkdir -p $(SPIKE_BUILD)
	@cd $(SPIKE_BUILD) && \
	  ar x $(SPIKE_INSTALL)/lib/libriscv.a && \
	  rm -f libfdt.a libsoftfloat.a && \
	  ar x $(SPIKE_INSTALL)/lib/libdisasm.a && \
	  ar x $(SPIKE_INSTALL)/lib/libfesvr.a && \
	  ar x $(SPIKE_INSTALL)/lib/libfdt.a && \
	  ar rcs libspike_all.a *.o
	$(SPIKE_CXX) -shared -fPIC -O2 -g \
	  -I$(COSIM_DIR) -I$(SPIKE_INSTALL)/include -I$(SPIKE_INSTALL)/include/softfloat \
	  -Ivendor/rvvi/include/host/rvvi \
	  -I$(SVDPI_INCLUDE_DIR) $(SPIKE_CXXFLAGS) \
	  -o $(LIBCOSIM) \
	  $(COSIM_DIR)/spike_cosim.cc \
	  -L$(SPIKE_BUILD) -lspike_all \
	  $(SPIKE_DIR)/build/libsoftfloat.a \
	  -lpthread -ldl
	@echo "=== [cosim] 完成 ==="

RVVIREF_BUILD := $(BUILD_DIR)/rvviref
RVVIREF_EXE   := $(RVVIREF_BUILD)/spike_rvvi_main
BINARY        ?= $(ASM_DIR)/smoke.elf
RVVIREF_STEPS ?= 6
RVVIREF_LOG   ?= $(RVVIREF_BUILD)/rvvi_ref_trace.csv

rvviref: asm $(RVVIREF_EXE)
	@if [ ! -f "$(BINARY)" ]; then \
	  echo "ERROR: BINARY=$(BINARY) 不存在。请先运行 make asm 或指定 BINARY=<elf>。"; exit 1; fi
	@mkdir -p $(RVVIREF_BUILD)
	@echo "=== [rvviref] 运行 Spike RVVI ref: $(BINARY) ==="
	$(RVVIREF_EXE) "$(BINARY)" "$(RVVIREF_LOG)" "$(RVVIREF_STEPS)"
	@echo "=== [rvviref] trace: $(RVVIREF_LOG) ==="

$(SPIKE_INSTALL)/lib/libriscv.a:
	@$(MAKE) --no-print-directory spike

$(RVVIREF_EXE): $(COSIM_DIR)/spike_rvvi_main.cc \
                $(COSIM_DIR)/spike_cosim.cc \
                $(COSIM_DIR)/spike_cosim.h $(SPIKE_INSTALL)/lib/libriscv.a | $(BUILD_DIR)
	@if [ -z "$(SPIKE_DIR)" ] || [ ! -d "$(SPIKE_INSTALL)" ]; then \
	  echo "ERROR: SPIKE_INSTALL=$(SPIKE_INSTALL) 不存在。请先运行 make spike。"; exit 1; fi
	@mkdir -p $(RVVIREF_BUILD) $(SPIKE_BUILD)
	@cd $(SPIKE_BUILD) && \
	  ar x $(SPIKE_INSTALL)/lib/libriscv.a && \
	  rm -f libfdt.a libsoftfloat.a && \
	  ar x $(SPIKE_INSTALL)/lib/libdisasm.a && \
	  ar x $(SPIKE_INSTALL)/lib/libfesvr.a && \
	  ar x $(SPIKE_INSTALL)/lib/libfdt.a && \
	  ar rcs libspike_all.a *.o
	$(SPIKE_CXX) -O2 -g \
	  -I$(COSIM_DIR) -Ivendor/rvvi/include/host/rvvi \
	  -I$(SPIKE_INSTALL)/include -I$(SPIKE_INSTALL)/include/softfloat \
	  $(SPIKE_CXXFLAGS) \
	  -o $(RVVIREF_EXE) \
	  $(COSIM_DIR)/spike_rvvi_main.cc $(COSIM_DIR)/spike_cosim.cc \
	  -L$(SPIKE_BUILD) -lspike_all \
	  $(SPIKE_DIR)/build/libsoftfloat.a \
	  -lpthread -ldl

# ============================================================
# asm — 编译 tests/asm/*.S → hex/elf/dis
# ============================================================
asm:
	@echo "=== [asm] 构建 tests/asm/*.hex ==="
	@$(MAKE) --no-print-directory -C $(ASM_DIR) all
	@echo "=== [asm] 完成 ==="

# ============================================================
# compile — RTL/TB 编译（VCS / NC）
# ============================================================
compile: compile_$(SIMULATOR)

compile_vcs: $(LIBCOSIM) | $(BUILD_DIR)
	@echo "=== [compile] VCS UVM testbench (BUILD_SUBDIR=$(BUILD_SUBDIR)) ==="
	@mkdir -p $(BUILD_SUBDIR)
	$(VCS) -full64 -assert svaext -sverilog \
	  -ntb_opts uvm-1.2 +error+500 \
	  +define+GTLSIM +define+UVM_VERDI_COMPWAVE \
	  +define+RVVI_NHART=$(RVVI_NHART) \
	  $(DEFINES) \
	  +incdir+$(SNAPSHOTS) \
	  $(SNAPSHOTS)/eh2_pdef.vh \
	  +incdir+$(TB_DIR)/common/axi4_agent \
	  +incdir+$(TB_DIR)/common/trace_agent \
	  +incdir+$(TB_DIR)/common/irq_agent \
	  +incdir+$(TB_DIR)/common/jtag_agent \
	  +incdir+$(COSIM_DIR) \
	  -f $(RTL_F) -f $(SHARED_F) -f $(TB_F) \
	  -top core_eh2_tb_top \
	  $(CURDIR)/$(LIBCOSIM) \
	  -Mdir=$(BUILD_SUBDIR)/csrc -o $(BUILD_SUBDIR)/simv \
	  -l $(BUILD_SUBDIR)/compile.log \
	  -timescale=1ns/1ps -debug_access+all -kdb \
	  $(if $(filter 1,$(COV)),$(VCS_COMPILE_COV_OPTS),)
	@echo "=== [compile] simv 完成: $(BUILD_SUBDIR)/simv ==="

compile_nc: $(LIBCOSIM) | $(BUILD_DIR)
	@echo "=== [compile] NC (irun) UVM testbench (BUILD_SUBDIR=$(BUILD_SUBDIR)) ==="
	@mkdir -p $(BUILD_SUBDIR)
	$(IRUN) -64bit -uvmhome $(NC_UVM_HOME) -sv -assert \
	  -vlog_ext +.vh +define+UVM_NO_DEPRECATED +define+GTLSIM \
	  +define+RVVI_NHART=$(RVVI_NHART) \
	  $(DEFINES) \
	  +incdir+$(SNAPSHOTS) \
	  $(SNAPSHOTS)/eh2_pdef.vh \
	  +incdir+$(TB_DIR)/common/axi4_agent \
	  +incdir+$(TB_DIR)/common/trace_agent \
	  +incdir+$(TB_DIR)/common/irq_agent \
	  +incdir+$(TB_DIR)/common/jtag_agent \
	  +incdir+$(COSIM_DIR) \
	  -f $(RTL_F) -f $(SHARED_F) -f $(TB_F) \
	  -top core_eh2_tb_top -elaborate \
	  -nclibdirname $(BUILD_SUBDIR)/INCA_libs \
	  -access +rwc -timescale 1ns/1ps -errormax 500 \
	  -sv_lib $(CURDIR)/$(LIBCOSIM) \
	  -l $(BUILD_SUBDIR)/compile.log \
	  $(if $(filter 1,$(COV)),$(NC_COMPILE_COV_OPTS),)
	@echo "=== [compile] NC 完成: $(BUILD_SUBDIR)/INCA_libs ==="

# ============================================================
# 仿真 — smoke / regress / compliance
# ============================================================
smoke: asm
	@$(MAKE) --no-print-directory compile BUILD_SUBDIR=$(BUILD_DIR)/smoke_$(SIMULATOR)
	@echo "=== [smoke] 运行 smoke 测试 ==="
	python3 $(SCRIPTS_DIR)/run_regress.py \
	  --test smoke --binary $(ASM_DIR)/smoke.hex \
	  --simulator $(SIMULATOR) --seed 1 \
	  --rtl-test core_eh2_base_test \
	  --sim-opts "$(SIM_OPTS) +rvvi_elf=$(ASM_DIR)/smoke.elf +rvvi_trace_file=$(BUILD_DIR)/smoke_$(SIMULATOR)/smoke_s1/rvvi_trace.log" \
	  --build-dir $(BUILD_DIR)/smoke_$(SIMULATOR) \
	  --output $(BUILD_DIR)/smoke_$(SIMULATOR) \
	  $(if $(filter 1,$(COV)),--coverage,) \
	  $(if $(filter 1,$(WAVES)),--waves,)
	@echo "=== [smoke] 完成 ==="

regress:
	@$(MAKE) --no-print-directory compile BUILD_SUBDIR=$(BUILD_DIR)/regress_$(SIMULATOR)
	@echo "=== [regress] testlist=$(TESTLIST) parallel=$(PARALLEL) iter=$(if $(ITERATIONS),$(ITERATIONS),testlist) ==="
	python3 $(SCRIPTS_DIR)/run_regress.py \
	  $(if $(TEST),--test $(TEST) --testlist $(TESTLIST_PATH),--testlist $(TESTLIST_PATH)) \
	  --simulator $(SIMULATOR) --seed $(SEED) \
	  $(if $(ITERATIONS),--iterations $(ITERATIONS),) --parallel $(PARALLEL) \
	  --sim-opts "$(SIM_OPTS)" \
	  --build-dir $(BUILD_DIR)/regress_$(SIMULATOR) \
	  --output $(if $(OUT),$(OUT),$(BUILD_DIR)/regress_$(SIMULATOR)) \
	  $(if $(filter riscvdv,$(TESTLIST)),$(if $(TEST),,--min-passed 50),) \
	  $(if $(filter 1,$(COV)),--coverage,) \
	  $(if $(filter 1,$(WAVES)),--waves,)
	@echo "=== [regress] 完成 ==="

compliance:
	@echo "=== [compliance] suite=$(or $(SUITE),run) ==="
	+@if [ "$(SUITE)" != "compile" ]; then \
	  $(MAKE) --no-print-directory compile BUILD_SUBDIR=$(COMPLIANCE_BUILD_SUBDIR); \
	fi
	+@$(MAKE) -C dv/uvm/riscv_compliance \
	  RISCV_COMPLIANCE_FW="$(RISCV_COMPLIANCE_FW)" \
	  RISCV_TESTS_FW="$(RISCV_TESTS_FW)" \
	  RISCV_PREFIX="$(RISCV_PREFIX)" \
	  NC_INSTALL="$(NC_INSTALL)" \
	  SIMULATOR="$(SIMULATOR)" \
	  BUILD_DIR="$(CURDIR)/$(COMPLIANCE_BUILD_SUBDIR)" \
	  SIMV="$(COMPLIANCE_SIMV)" \
	  $(if $(filter all,$(SUITE)),compliance-all,$(if $(filter compile,$(SUITE)),compliance-compile,compliance))

# ============================================================
# watch_wave — 看波形：三形式 / 两模式
#   MODE=batch(默认)：跑完离线看  —— SIMULATOR=vcs→Verdi(FSDB) / SIMULATOR=nc→SimVision(SHM)
#   MODE=live        ：NC 边仿真边看（ncsim + SimVision GUI，强制 NC，需 X11）
#   TEST 必填（读 tests/asm/<TEST>.hex）
# ============================================================
ifeq ($(MODE),live)
watch_wave: asm cosim
	@if [ -z "$(TEST)" ]; then echo "ERROR: 必须指定 TEST=<name>，例：make watch_wave TEST=smoke MODE=live"; exit 1; fi
	@echo "=== [watch_wave] 形式③ NC 边仿真边看 TEST=$(TEST)（需 X11 forwarding）==="
	@mkdir -p $(BUILD_DIR)/watch_$(TEST)_nc/$(TEST)_s1
	irun -64bit -uvmhome $(NC_UVM_HOME) -sv -assert \
	  -vlog_ext +.vh +define+UVM_NO_DEPRECATED +define+GTLSIM \
	  +define+RVVI_NHART=$(RVVI_NHART) \
	  $(DEFINES) +incdir+$(SNAPSHOTS) $(SNAPSHOTS)/eh2_pdef.vh \
	  +incdir+$(TB_DIR)/common/axi4_agent +incdir+$(TB_DIR)/common/trace_agent \
	  +incdir+$(TB_DIR)/common/irq_agent +incdir+$(TB_DIR)/common/jtag_agent \
	  +incdir+$(COSIM_DIR) \
	  -f $(RTL_F) -f $(SHARED_F) -f $(TB_F) -top core_eh2_tb_top \
	  -nclibdirname $(BUILD_DIR)/watch_$(TEST)_nc/INCA_libs \
	  -access +rwc -timescale 1ns/1ps -errormax 500 \
	  -sv_lib $(CURDIR)/$(LIBCOSIM) \
	  +UVM_TESTNAME=core_eh2_base_test +bin=$(ASM_DIR)/$(TEST).hex \
	  +seed=1 +timeout_ns=$(TIMEOUT_NS) \
	  +rvvi_elf=$(ASM_DIR)/$(TEST).elf \
	  -l $(BUILD_DIR)/watch_$(TEST)_nc/$(TEST)_s1/sim.log \
	  -gui -input $(TB_DIR)/nc_waves_interactive.tcl
	@echo "=== [watch_wave] live 退出 ==="
else
watch_wave: asm
	@if [ -z "$(TEST)" ]; then echo "ERROR: 必须指定 TEST=<name>，例：make watch_wave TEST=smoke"; exit 1; fi
	@echo "=== [watch_wave] 形式①/② 离线 dump+查看 SIMULATOR=$(SIMULATOR) TEST=$(TEST) ==="
	@$(MAKE) --no-print-directory compile BUILD_SUBDIR=$(BUILD_DIR)/watch_$(TEST)_$(SIMULATOR) WAVES=1
	python3 $(SCRIPTS_DIR)/run_regress.py \
	  --test $(TEST) --binary $(ASM_DIR)/$(TEST).hex \
	  --simulator $(SIMULATOR) --seed 1 --rtl-test core_eh2_base_test \
	  --sim-opts "$(SIM_OPTS) +rvvi_elf=$(ASM_DIR)/$(TEST).elf +rvvi_trace_file=$(BUILD_DIR)/watch_$(TEST)_$(SIMULATOR)/$(TEST)_s1/rvvi_trace.log" \
	  --build-dir $(BUILD_DIR)/watch_$(TEST)_$(SIMULATOR) \
	  --output $(BUILD_DIR)/watch_$(TEST)_$(SIMULATOR) --waves
	@if [ "$(SIMULATOR)" = "vcs" ]; then \
	  echo "启动 Verdi 看 FSDB..."; \
	  verdi -ssf $(BUILD_DIR)/watch_$(TEST)_vcs/$(TEST)_s1/waves.fsdb & \
	else \
	  echo "启动 SimVision 看 SHM..."; \
	  simvision $(BUILD_DIR)/watch_$(TEST)_nc/$(TEST)_s1/waves.shm & \
	fi
endif

# ============================================================
# signoff — cosim sign-off（stage: smoke/directed/cosim/riscvdv/compliance + 覆盖率）
# ============================================================
signoff:
	@if [ "$(SIMULATOR)" != "vcs" ] && [ "$(SIMULATOR)" != "nc" ]; then \
	  echo "ERROR: signoff 仅支持 SIMULATOR=vcs (默认) 或 nc (当前 $(SIMULATOR))。"; exit 1; fi
	@$(if $(filter 1,$(GATE_ONLY)),,$(MAKE) --no-print-directory asm)
	@$(if $(filter 1,$(GATE_ONLY)),,$(MAKE) --no-print-directory compile BUILD_SUBDIR=$(SIGNOFF_OUT) COV=$(COV))
	@echo "=== [signoff] profile=$(PROFILE) gate_only=$(GATE_ONLY) out=$(SIGNOFF_OUT) ==="
	python3 $(SCRIPTS_DIR)/signoff.py \
	  --profile $(PROFILE) --simulator $(SIMULATOR) \
	  --seed $(SEED) --parallel $(PARALLEL) --output $(SIGNOFF_OUT) \
	  $(if $(filter 1,$(GATE_ONLY)),--gate-only,) \
	  $(if $(SIGNOFF_ITERATIONS),--iterations $(SIGNOFF_ITERATIONS),) \
	  $(if $(filter 1,$(COV)),--coverage --min-line-coverage $(SIGNOFF_MIN_LINE_COV) --min-functional-coverage $(SIGNOFF_MIN_FUNCTIONAL_COV),) \
	  $(if $(filter 1,$(SIGNOFF_ALLOW_WARNINGS)),--allow-warnings,) \
	  $(if $(filter 1,$(WAVES)),--waves,) \
	  $(SIGNOFF_OPTS)
	@$(if $(filter 1,$(CLEANUP)),bash scripts/clean_workspace.sh --lck-only 2>/dev/null || true,)
	@echo "=== [signoff] 完成。报告：$(SIGNOFF_OUT)/report.html ==="

# ============================================================
# clean — 默认保留签发证据+长耗时缓存；SCOPE/MODE/FORCE 控制
# ============================================================
clean:
	@echo "=== [clean] scope=$(SCOPE) mode=$(or $(MODE),delete) force=$(FORCE) dry_run=$(DRY_RUN) ==="
	@if [ "$(MODE)" = "archive" ]; then \
	  bash scripts/clean_workspace.sh $(if $(filter 1,$(DRY_RUN)),--dry-run,); exit 0; fi; \
	case "$(SCOPE)" in \
	  cov) \
	    find $(BUILD_DIR) -mindepth 2 -maxdepth 2 \
	      \( -name 'cov.vdb' -o -name 'cov' -o -name 'cov_report' -o -name 'simv.vdb' \
	         -o -name 'cov_work' -o -name 'cov_merged' \) -exec rm -rf {} + 2>/dev/null || true; \
	    echo "[clean] 已清覆盖率数据库" ;; \
	  vcs) \
	    find $(BUILD_DIR) -mindepth 1 -maxdepth 1 -name '*_vcs' -exec rm -rf {} + 2>/dev/null || true; \
	    echo "[clean] 已清 *_vcs（保留 NC）" ;; \
	  nc) \
	    find $(BUILD_DIR) -mindepth 1 -maxdepth 1 -name '*_nc' -exec rm -rf {} + 2>/dev/null || true; \
	    echo "[clean] 已清 *_nc（保留 VCS）" ;; \
	  asm) \
	    $(MAKE) --no-print-directory -C $(ASM_DIR) clean; \
	    echo "[clean] 已清 tests/asm 产物" ;; \
	  docs) \
	    rm -rf docs/build; echo "[clean] 已清 docs 产物" ;; \
	  build) \
	    if [ "$(FORCE)" = "1" ]; then rm -rf $(BUILD_DIR); mkdir -p $(BUILD_DIR); \
	      echo "[clean] FORCE=1：已彻底清 $(BUILD_DIR)/（含 r3b_final/r4a_final）"; \
	    else \
	      if [ -d $(BUILD_DIR) ]; then find $(BUILD_DIR) -mindepth 1 -maxdepth 1 $(CLEAN_PRESERVE_FIND) -exec rm -rf {} + ; fi; \
	      mkdir -p $(BUILD_DIR); \
	      echo "[clean] 已清 build/ 可再生产物（保留签发证据+缓存）"; fi ;; \
	  full|*) \
	    if [ "$(FORCE)" = "1" ]; then rm -rf $(BUILD_DIR); \
	      echo "[clean] FORCE=1：连保护项一起删"; \
	    else \
	      if [ -d $(BUILD_DIR) ]; then find $(BUILD_DIR) -mindepth 1 -maxdepth 1 $(CLEAN_PRESERVE_FIND) -exec rm -rf {} + ; fi; fi; \
	    $(MAKE) --no-print-directory -C $(ASM_DIR) clean 2>/dev/null || true; \
	    rm -rf out/* .pytest_cache csrc; \
	    rm -f top.vcd tr_db.log ucli.key vc_hdrs.h CDS.log *.fsdb *.fss *.lck *.svf default.svf command.log; \
	    rm -rf verdiLog novas_* DVEfiles INCA_libs cov_work; \
	    rm -f irun.log irun.history ncsim.log .simvision stack.info.* stack_*.log; \
	    mkdir -p out $(BUILD_DIR); \
	    if [ "$(FORCE)" = "1" ]; then echo "[clean] 已彻底清理（FORCE=1）"; \
	    else echo "[clean] 已清可再生产物（保留 r3b_final/r4a_final 等证据；彻底删加 FORCE=1）"; fi ;; \
	esac

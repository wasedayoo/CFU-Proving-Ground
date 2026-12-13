# CFU Proving Ground
CFU Proving Ground is a hardware-software co-design environment for FPGAs based on the RISC-V architecture.
This enables agile development of ASIPs (Application-Specific Integrated Products) through a soft processor supporting the RV32IM and RV64IM instruction sets (including the `Zicsr` extension, machine-mode trap handling, and a machine timer), an RTL-based design flow, and a CFU (Custom Function Unit), which is a resource-efficient ALU-based accelerator.
In addition to bare-metal applications, this environment supports running **μT-Kernel 3.0** (`mtkernel`) on both RV32 and RV64 configurations.

For information on how to create and use Custom Function Units (CFUs), please see [CFU Implementation Guide](cfu.md).

The recommended OS is Ubuntu Linux.
This project has been verified using Vivado **2024.2**.

All changelogs are described in [CHANGELOG.md](CHANGELOG.md).

## Step (1) : Install the required software

If you are using [ACRi Room](https://gw.acri.c.titech.ac.jp/wp/), these software are already installed and you can skip this step.

For RTL simulation, install Verilator version 5 if it is not installed.
See the [Verilator website](https://www.veripool.org/verilator/) for more information.

As an FPGA development tool, install Vivado **2024.2** if it is not installed.
See the  [Vivado site](https://www.amd.com/ja/products/software/adaptive-socs-and-fpgas/vivado.html) for more information.

Our display simulator uses libcairo-deb package, please install it with the following command.
```
$ sudo apt -y install libcairo-dev
```

Please install the RISC-V compiler with the following commands. Installing the compiler can take a long time, so if you don't need it, just skip this.
To build both RV32 and RV64 targets (including μT-Kernel with `Zicsr`), a multilib toolchain (or separate RV32/RV64 toolchains supporting `rv32im_zicsr` / `rv64im_zicsr`) is recommended.
```
$ sudo apt -y install autoconf automake autotools-dev curl python3 libmpc-dev
$ sudo apt -y install libmpfr-dev libgmp-dev gawk build-essential bison flex texinfo
$ sudo apt -y install gperf libtool patchutils bc zlib1g-dev libexpat-dev
$ git clone https://github.com/riscv-collab/riscv-gnu-toolchain
$ cd riscv-gnu-toolchain
$ ./configure --prefix=/tools/cad/riscv/rv64im --enable-multilib
$ make
```

## Step (2) : Clone the repositories and edit the environment variables

Please clone this repository with the following command.
```
$ git clone https://github.com/archlab-sciencetokyo/CFU-Proving-Ground
```

To use **μT-Kernel 3.0**, also clone the μT-Kernel port repository alongside `CFU-Proving-Ground` as `mtkernel_cfu` (the default `MTKERNEL_DIR` is `../mtkernel_cfu`):
```
$ git clone https://github.com/futayuma/mtkernel_CFU_PG.git mtkernel_cfu
```

Open and edit the `Makefile` in the `CFU-Proving-Ground` directory to specify proper absolute paths for your environment.

If you are using [ACRi Room](https://gw.acri.c.titech.ac.jp/wp/), these paths are already set correctly and you do not need to change them.

| variable           | description / path to                                                                                   |
| ------------------ | ------------------------------------------------------------------------------------------------------- |
| `GCC`              | `riscv64-unknown-elf-gcc` (or `riscv32-unknown-elf-gcc` for RV32)                                       |
| `GPP`              | `riscv64-unknown-elf-g++` (or `riscv32-unknown-elf-g++` for RV32)                                       |
| `OBJCOPY`          | `riscv64-unknown-elf-objcopy` (or `riscv32-unknown-elf-objcopy` for RV32)                               |
| `OBJDUMP`          | `riscv64-unknown-elf-objdump` (or `riscv32-unknown-elf-objdump` for RV32)                               |
| `VIVADO`           | `vivado`                                                                                                |
| `VPP`              | `v++` (only required when using HLS CFU)                                                                |
| `RTLSIM`           | `verilator`                                                                                             |
| `MTKERNEL_DIR`     | Path to the μT-Kernel 3.0 source directory (default: `../mtkernel_cfu`)                                 |
| `MTKERNEL_APP_SRC` | μT-Kernel user application source file (default: `$(MTKERNEL_DIR)/kernel/usermain/usermain.c`)          |
| `MTKERNEL_CONSOLE` | μT-Kernel console backend: `CFU_CONSOLE_TOHOST` (default, for RTL simulation) or `CFU_CONSOLE_LCD`      |

## Step (3) : RTL simulation on a RISC-V processor

This project uses Verilator and a custom display emulator.
The default `make` target (`all: prog build`) builds a **μT-Kernel 3.0** application (`make prog`) and compiles the Verilator RTL simulator and display emulator (`make build`).

### Running μT-Kernel 3.0 (Default)

Compile μT-Kernel 3.0 (`$(MTKERNEL_APP_SRC)`) and the RTL simulator with the following commands:
```
$ cd CFU-Proving-Ground
$ make
```

Run the RTL simulation with terminal console output (`MTKERNEL_CONSOLE=CFU_CONSOLE_TOHOST`, the default):
```
$ make run
```
In `CFU_CONSOLE_TOHOST` mode, `tm_printf` / `tm_putstring` output is printed to stdout via `tohost` (`0x80000000`), and the simulation finishes automatically when `usermain()` returns and μT-Kernel shuts down.

To run another μT-Kernel sample application (such as `usermain0.c` through `usermain10.c` in `../mtkernel_cfu/kernel/usermain/`), override `MTKERNEL_APP_SRC`:
```
$ make prog MTKERNEL_APP_SRC=../mtkernel_cfu/kernel/usermain/usermain1.c
$ make build
$ make run
```

To direct μT-Kernel console output to the ST7789 display emulator instead of `tohost`, build with `MTKERNEL_CONSOLE=CFU_CONSOLE_LCD` and run `make drun`:
```
$ make prog MTKERNEL_CONSOLE=CFU_CONSOLE_LCD
$ make build
$ make drun
```

> [!NOTE]
> The μT-Kernel system timer frequency (`CFU_MTKERNEL_TIMER_HZ`) is automatically derived from `CLK_FREQ_MHZ` in `config.vh` (default: `145` MHz).

### Running the bare-metal application (`main.c`) with display emulator

You can also build and simulate the bare-metal application (`main.c`) with the display emulator:
```
$ cd CFU-Proving-Ground
$ make baremetal-prog
$ make build
$ make drun
```

![sim](figures/sim.png)

The simulation will not finish. Please press Ctrl + C in the terminal to end the simulation.

## Step (4) : Run the RISC-V processor on an FPGA board

Memory initialization files `memi.txt` and `memd.txt` are generated before synthesis.

- **For μT-Kernel 3.0** (using the ST7789 LCD for console output on the FPGA board):
```
$ make prog MTKERNEL_CONSOLE=CFU_CONSOLE_LCD
```
You can also specify a custom application via `MTKERNEL_APP_SRC=...`.

- **For the bare-metal application (`main.c`)**:
```
$ make baremetal-prog
```

The default FPGA board is Arty A7.
If you want to use Nexys A7, modify `Makefile` to use `TARGET=nexys_a7`.
If you want to use Cmod A7, modify `Makefile` to use `TARGET=cmod_a7`.

Copy the proper `main.xdc` and `build.tcl` using the following command.
This initialization is necessary once.
```
$ make init
```

Generate a bitstream file with the following command:
```
$ make bit
```
The generated bitstream file is copied to `build/main.bit`.
Configure and run the FPGA with this `main.bit`.
When running with `CFU_CONSOLE_LCD` (μT-Kernel) or the bare-metal `main.c`, the application outputs to the connected ST7789 display, similar to the simulation.

> [!NOTE]
> Note that a mini display (ST7789 TFT LCD) should be appropriately connected to the Pmod JC of Arty A7-35T FPGA board.
> ![arty](figures/arty.JPG)
> This [site](https://github.com/kisek/fpga_arty_a7_st7789) will explain the way to connect a mini display to Arty A7-35T FPGA board.
>
> For Nexys A7, connect to JXADC.
> ![nexys](figures/nexys.JPEG)
>

## Memory Map
The default memory map is shown below.
The sizes of instruction memory and data memory can be changed in `config.vh`.
If you change the size of the instruction or data memory, please appropriately modify `LENGTH` in `app/mtkernel_link.ld` (for μT-Kernel) and/or `app/baremetal_link.ld` (for bare-metal).

| addr                    | description                                                                 |
| ----------------------- | --------------------------------------------------------------------------- |
| 0x00000000 - 0x00007FFF | 32KiB Instruction Memory                                                    |
| 0x10000000 - 0x10007FFF | 32KiB Data Memory                                                           |
| 0x20000000 - 0x2000FFFF | 64KiB Video Memory                                                          |
| 0x40000000              | performance counter control (0: reset, 1: start, 2: stop)                   |
| 0x40000004              | mcycle                                                                      |
| 0x40000008              | mcycleh                                                                     |
| 0x60004000              | machine timer `mtimecmp` (low 32-bit in RV32 / 64-bit in RV64)              |
| 0x60004004              | machine timer `mtimecmp` (high 32-bit)                                      |
| 0x6000BFF8              | machine timer `mtime` (low 32-bit in RV32 / 64-bit in RV64)                 |
| 0x6000BFFC              | machine timer `mtime` (high 32-bit)                                         |
| 0x80000000              | tohost (simulation console character output; `0x00020000` ends simulation)  |

## Write a bitstream
When using the Vivado Hardware Server, you can use `scripts/prog_dev.tcl`.

In `scripts/prog_dev.tcl`, please specify the IP ADDRESS and PORT number of the host where the Vivado Hardware Server is running.
Once the specification is complete, you can write the bitstream to the board with `make conf`.

## How to Modify Memory Size?
To change the memory size, you must modify the configuration on both the hardware and software sides.

### Hardware Side
On the hardware side, you can change the memory size by modifying the `config.vh` file.
The unit is in bytes.
For example, if you want to use 64KiB of DMEM (Data Memory), you would set: `` `define DMEM_SIZE (64*1024) ``

```verilog
// ram
`define IMEM_SIZE (32*1024) // instruction memory size in byte
`define DMEM_SIZE (32*1024)  // data memory size in byte
```

### Software Side
The compiler is unaware of the amount of memory the hardware provides. The user must specify this configuration using the linker script:
- `app/mtkernel_link.ld` for μT-Kernel 3.0 (`make prog`)
- `app/baremetal_link.ld` for bare-metal applications (`make baremetal-prog`)

Specifically, you need to change the `LENGTH` value in the `MEMORY` section of the corresponding linker script.

For example, if the hardware has 64KiB of DMEM, you would set the `LENGTH` to `0x00010000` (which is 65,536, or 64 * 1024): `dmem (rw) : ORIGIN = 0x10000000, LENGTH = 0x00010000`
```
MEMORY {
    imem (rx) : ORIGIN = 0x00000000, LENGTH = 0x00008000
    dmem (rw) : ORIGIN = 0x10000000, LENGTH = 0x00008000
}
```
> [!NOTE]
> Even if FPGA board has sufficient Block RAM, you might be unable to generate a bitstream in Vivado when you increase the size of the `dmem`.
> This is likely because the `dmem` description does not adhere to the Vivado User Guide.

## How to Switch between RV32 and RV64?
The current default configuration in `config.vh` uses RV64 (`RV64IM_Zicsr`). To switch to RV32 (`RV32IM_Zicsr`), replace the following line in `config.vh`:

```verilog
`define RV64
```

with:

```verilog
`define RV32
```

(or comment out `` `define RV64 ``).

`Makefile` automatically detects `` `define RV64 `` in `config.vh` and selects the corresponding compiler, architecture/ABI flags, and memory initialization format for both μT-Kernel 3.0 and bare-metal builds. Run `make` (or `make baremetal-prog && make build`) again after changing the definition to rebuild the software and RTL simulation for the selected architecture. To switch back to RV64, restore `` `define RV64 ``.

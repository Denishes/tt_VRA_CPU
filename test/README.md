# VRA CPU simulation tests

Copy this directory into the root of your Tiny Tapeout project. Keep the project's existing `test/tb.v` and confirm its `user_project` instance names your VRA top module. The wrapper must expose `clk`, `rst_n`, `ena`, `ui_in`, `uo_out`, `uio_in`, `uio_out` and `uio_oe` with the standard Tiny Tapeout widths. The suite uses these pins for every check.

## Run

Use GNU Make, Icarus Verilog, and the cocotb version pinned by your Tiny Tapeout project. From the project root:

```sh
make -C test
```

The Makefile defaults to all top-level `.v` and `.sv` files under `src/`. If your project has nested files, compile-order requirements, or extra variants in that directory, set `PROJECT_SOURCES` to the ordered list of source paths relative to `src/`. Use the source list in your project's `info.yaml` as a guide.

For Sky130 gate-level functional simulation, use the Tiny Tapeout workflow's `test/gate_level_netlist.v`, the powered `GL_TEST` wrapper, and your installed Sky130 models:

```sh
make -C test GATES=yes PDK_ROOT=/path/to/pdks
```

## Coverage

| Test | Checks |
| --- | --- |
| Program registers and startup | Loads and fetches all 32 slots, checks WE gating and rising-edge-only writes, verifies address zero executes on startup, and checks sequential PC wrap. |
| External RAM and bus direction | Writes and reads two complementary patterns across all 16 words, checks the 5-bit data width, rising-edge writes, WE gating, asynchronous reads, and output enable in all four modes. |
| Transfers, debug and reset | Tests register transfers, indirect load and store with V = 31 used as the R source, all 16 debug selectors, reset of architectural state, and program and RAM retention across reset. |
| Arithmetic and control flow | Covers ordinary and overflowing addition, subtraction with borrow and with a zero result, both paths of JC and JZ, absolute targets, positive and negative relative wrap, and JMP 0. Together the tests exercise all 12 instructions. |

## Match the suite to your RTL

Both memories use the supplied register-array module with rising-edge writes gated by WE and asynchronous reads. The suite retains the VRA design's 32 × 8 program memory and 16 × 5 data RAM. The loader changes address and data during clock-low before the rising edge. The edge checks change the data after that edge with WE still asserted and confirm that the captured value survives the falling edge. External writes are expected to work during CPU reset.

The full CPU RTL was unavailable. The tests still assume rising-edge instruction effects, falling-edge PC updates, and at most one initial falling edge that holds PC at zero. The startup check expects the immediate at address zero to take effect on the first rising edge.

| Setting | Default and purpose |
| --- | --- |
| `VRA_R_WIDTH` | `auto` accepts debug readback of 15 or 31 after moving V = 31 into R. Set `4` or `5` for a strict check. Both require physical RAM address 15. |
| `VRA_RAM_OE` | `0xff` expects all eight bidirectional pins to be driven in RAM-read mode, with bits 7–5 zero. Set `0x1f` if your RTL only enables bits 4–0. The suite still checks the documented zero padding on the wrapper's raw `uio_out` port. |
| `VRA_ADD_MICROCODE` | Unset by default. Selectors D and E must resolve and fit 12 bits. Set this to the exact control word for the test's ADD instruction, byte `0x78`, to enforce its encoding. |
| `VRA_HALF_NS` | `100` ns per clock half and per pin-settle interval. Increase it if your functional gate simulation requires more settling time. |

Example strict R-width run:

```sh
make -C test VRA_R_WIDTH=4
```

The direction test observes the active-high `uio_oe` mask on the standard split-port wrapper. On hardware, release the external data bus before selecting RAM-read mode. Functional simulation and physical timing signoff are separate checks.

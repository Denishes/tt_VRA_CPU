# SPDX-FileCopyrightText: © 2024 Tiny Tapeout
# SPDX-License-Identifier: Apache-2.0

"""Pin-level functional tests for the documented VRA CPU."""

import os

import cocotb
from cocotb.triggers import Timer


V, PC, RAM_IN, RAM_ADDR, RAM_OUT, A, V_IN, ALU, FLAGS = range(9)
PC_INC, PC_SUM, NEXT_PC, IR, MC_LOW, MC_HIGH, R = range(9, 16)
TO_R, FROM_A, TO_A, LOAD, STORE, ADD, SUB, NOP = range(0x20, 0xA0, 0x10)
JC, JZ, JMP = 0xA0, 0xC0, 0xE0
RAM_READ, PROGRAM, RAM_WRITE, WE = 0x40, 0x80, 0xC0, 0x20
HALF_NS = int(os.getenv("VRA_HALF_NS", "100"))
RAM_OE = int(os.getenv("VRA_RAM_OE", "0xff"), 0)
R_WIDTH = os.getenv("VRA_R_WIDTH", "auto")


def equal(actual, expected, context):
    assert actual == expected, f"{context}: got 0x{actual:02X}, expected 0x{expected:02X}"


class Bench:
    def __init__(self, dut):
        self.dut = dut
        self.image = []

    async def settle(self):
        # Positional unit works with both cocotb 1.x and 2.x.
        await Timer(HALF_NS, "ns")

    def read(self, port, context):
        value = getattr(self.dut, port).value
        try:
            return int(value)
        except ValueError as error:
            raise AssertionError(f"{context}: {port} has unresolved bits ({value})") from error

    async def select(self, control):
        self.dut.ui_in.value = control
        await self.settle()
        expected = RAM_OE if control >> 6 == 1 else 0
        equal(self.read("uio_oe", f"UI={control:#04x}"), expected, f"UI={control:#04x} UIO OE")

    async def edge(self, high):
        self.dut.clk.value = high
        await self.settle()

    async def pulse(self):
        await self.edge(1)
        await self.edge(0)

    async def reset(self):
        self.dut.ena.value = 1
        self.dut.clk.value = 0
        self.dut.ui_in.value = 0
        self.dut.uio_in.value = 0
        self.dut.rst_n.value = 0
        await self.settle()
        await self.pulse()

    async def write(self, mode, address, data):
        await self.select(mode | address)
        self.dut.uio_in.value = data
        await self.select(mode | WE | address)
        await self.pulse()
        await self.select(mode | address)

    async def load(self, code):
        assert len(code) <= 32
        self.image = list(code) + [JMP] * (32 - len(code))
        for address, byte in enumerate(self.image):
            await self.write(PROGRAM, address, byte)

    async def ram(self, address, expected):
        # The Tiny Tapeout wrapper exposes separate input and output paths.
        await self.select(RAM_READ | address)
        actual = self.read("uio_out", f"RAM[{address}]")
        equal(actual, expected, f"external RAM[{address}]")

    async def debug(self, channel):
        await self.select(channel)
        return self.read("uo_out", f"debug channel 0x{channel:X}")

    async def check(self, **signals):
        channels = {"v": V, "pc": PC, "a": A, "r": R, "ir": IR, "flags": FLAGS}
        for name, expected in signals.items():
            actual = await self.debug(channels[name])
            if name == "flags":
                actual &= 3
            equal(actual, expected, name)

    async def start(self, first_v, next_pc=1):
        """Run address zero and tolerate one documented startup hold of PC."""
        await self.check(v=0, a=0, r=0, pc=0, flags=0, ir=self.image[0])
        self.dut.rst_n.value = 1
        await self.settle()
        await self.check(v=0, pc=0)
        await self.edge(1)
        await self.check(v=first_v, pc=0)
        await self.edge(0)
        if await self.debug(PC) == 0:
            await self.edge(1)
            await self.check(v=first_v, pc=0)
            await self.edge(0)
        await self.check(v=first_v, pc=next_pc, ir=self.image[next_pc])

    async def step(self, pc, next_pc, **state):
        opcode = self.image[pc]
        try:
            await self.check(pc=pc, ir=opcode)
            await self.edge(1)
            await self.check(pc=pc, **state)
            await self.edge(0)
            await self.check(pc=next_pc, ir=self.image[next_pc], **state)
        except AssertionError as error:
            raise AssertionError(f"PC {pc:02X}, instruction {opcode:02X}: {error}") from error


@cocotb.test()
async def program_registers_startup_and_sequential_wrap(dut):
    b = Bench(dut)
    await b.reset()
    # Every slot starts with a distinct immediate, so address aliasing is visible.
    code = [(address + 13) & 31 for address in range(32)]
    await b.load(code)

    # WE held entirely during clock-low must leave the previously loaded byte intact.
    await b.select(PROGRAM | 5)
    dut.uio_in.value = 31
    await b.select(PROGRAM | WE | 5)
    await b.select(PROGRAM | 5)

    # Only the rising edge may capture data. Keep WE asserted while changing
    # the input during clock-high, across the falling edge, and at clock-low.
    await b.select(PROGRAM | 17)
    dut.uio_in.value = 21
    await b.select(PROGRAM | WE | 17)
    await b.edge(1)
    dut.uio_in.value = 30
    await b.settle()
    await b.edge(0)
    dut.uio_in.value = 22
    await b.settle()
    await b.select(PROGRAM | 17)
    b.image[17] = 21

    # A clock pulse in program mode with WE clear must also leave storage intact.
    await b.select(PROGRAM | 23)
    dut.uio_in.value = 31
    await b.pulse()
    await b.start(code[0])
    for pc in range(1, 32):
        await b.step(pc, (pc + 1) & 31, v=b.image[pc])
    await b.step(0, 1, v=code[0])


@cocotb.test()
async def external_ram_and_bus_direction(dut):
    b = Bench(dut)
    await b.reset()
    for invert in (0, 31):
        pattern = [((address * 7 + 19) & 31) ^ invert for address in range(16)]
        for address, value in enumerate(pattern):
            # The upper input bits must not become part of the 5-bit data word.
            await b.write(RAM_WRITE, address, value | 0xE0)
        for address, value in enumerate(pattern):
            await b.ram(address, value)

    address = 15
    dut.uio_in.value = pattern[address] ^ 31
    await b.select(RAM_WRITE | WE | address)
    await b.select(RAM_WRITE | address)
    await b.pulse()
    await b.ram(address, pattern[address])
    # Change the input during clock-high while WE stays asserted. Only the
    # rising-edge value should reach the edge-triggered data RAM.
    await b.select(RAM_WRITE | address)
    dut.uio_in.value = 7
    await b.select(RAM_WRITE | WE | address)
    await b.edge(1)
    dut.uio_in.value = 24
    await b.settle()
    await b.edge(0)
    await b.ram(address, 7)
    await b.select(0)
    await b.select(PROGRAM)
    await b.select(RAM_WRITE)


@cocotb.test()
async def transfers_debug_and_reset_retention(dut):
    b = Bench(dut)
    await b.reset()
    await b.write(RAM_WRITE, 15, 29)
    await b.write(RAM_WRITE, 14, 18)
    # Nonzero low nibbles exercise decoding of the documented don't-care bits.
    await b.load([31, TO_R | 3, LOAD | 6, TO_A | 7, 3, ADD | 8,
                  FROM_A | 2, 17, STORE | 1, NOP | 9, JMP])
    await b.start(31)
    await b.step(1, 2, v=31)
    r_value = await b.debug(R)
    if R_WIDTH == "auto":
        assert r_value in (15, 31), f"MOV R,V with V=31: unexpected R={r_value}"
    else:
        assert R_WIDTH in ("4", "5"), "VRA_R_WIDTH must be auto, 4 or 5"
        equal(r_value, (1 << int(R_WIDTH)) - 1, "MOV R,V width")
    dut._log.info("R debug readback after MOV R,V with V=31: 0x%02X", r_value)
    equal(await b.debug(RAM_ADDR), 15, "indirect physical RAM address")
    equal(await b.debug(RAM_OUT), 29, "indirect RAM output")
    equal(await b.debug(V_IN), 29, "V input during indirect load")
    await b.step(2, 3, v=29, r=r_value)
    await b.step(3, 4, a=29)
    await b.step(4, 5, v=3)
    equal(await b.debug(ALU), 0, "combinational ADD result")
    equal(await b.debug(FLAGS), 0x0C, "combinational ADD carry/zero")
    equal(await b.debug(PC_INC), 1, "sequential PC increment")
    equal(await b.debug(PC_SUM), 6, "PC adder during ADD")
    equal(await b.debug(NEXT_PC), 6, "next PC during ADD")
    microcode = await b.debug(MC_LOW) | (await b.debug(MC_HIGH) << 8)
    assert microcode < 0x1000, f"debug microcode exceeds 12 bits: {microcode:#x}"
    expected = os.getenv("VRA_ADD_MICROCODE")
    if expected is not None:
        equal(microcode, int(expected, 0), "ADD microcode")
    dut._log.info("ADD debug microcode: 0x%03X", microcode)
    await b.step(5, 6, v=0, flags=3)
    await b.step(6, 7, v=29, a=29, flags=3)
    await b.step(7, 8, v=17, flags=3)
    equal(await b.debug(RAM_IN), 17, "RAM input during indirect store")
    await b.step(8, 9, v=17, r=r_value, flags=3)
    await b.step(9, 10, v=17, a=29, r=r_value, flags=3)
    await b.step(10, 10, v=17, flags=3)
    await b.ram(15, 17)
    await b.ram(14, 18)

    await b.reset()
    await b.check(v=0, a=0, r=0, pc=0, flags=0, ir=31)
    await b.ram(15, 17)
    await b.ram(14, 18)
    await b.start(31)
    await b.step(1, 2, v=31, r=r_value)
    await b.step(2, 3, v=17)


@cocotb.test()
async def arithmetic_branches_and_relative_jumps(dut):
    b = Bench(dut)
    await b.reset()
    await b.write(RAM_WRITE, 6, 19)
    code = [
        1, TO_A, 5, ADD, JC | 20, JZ | 20, TO_R, STORE,
        31, ADD, JC | 12, JMP, JZ | 14, JMP, 0, SUB,
        JZ | 20, JC | 19, JMP, 1, SUB, JC | 23, JZ | 25, JMP,
        JMP, 8, SUB, JMP,
    ]
    await b.load(code)
    await b.start(1)
    await b.step(1, 2, a=1)
    await b.step(2, 3, v=5)
    await b.step(3, 4, v=6, flags=0)
    await b.step(4, 5, flags=0)
    await b.step(5, 6, flags=0)
    await b.step(6, 7, r=6)
    await b.step(7, 8, v=6)
    await b.step(8, 9, v=31)
    await b.step(9, 10, v=0, flags=3)
    await b.step(10, 12, flags=3)
    await b.step(12, 14, flags=3)
    await b.step(14, 15, v=0, flags=3)
    await b.step(15, 16, v=31, flags=2)
    await b.step(16, 17, flags=2)
    await b.step(17, 19, flags=2)
    await b.step(19, 20, v=1, flags=2)
    await b.step(20, 21, v=0, flags=1)
    await b.step(21, 22, flags=1)
    await b.step(22, 25, flags=1)
    await b.step(25, 26, v=8, flags=1)
    await b.step(26, 27, v=7, flags=0)
    await b.step(27, 27, v=7, flags=0)
    await b.ram(6, 6)

    # Start with an immediate, then use a negative wrap and a positive wrap.
    # 1 - 2 = 31, then 31 + 3 = 2. Finish with a backward jump and a loop.
    await b.reset()
    wrap = [7, JMP | 30, JMP | 2, JMP, JMP | 31] + [JMP] * 26 + [JMP | 3]
    await b.load(wrap)
    await b.start(7)
    await b.step(1, 31, v=7)
    await b.step(31, 2, v=7)
    await b.step(2, 4, v=7)
    await b.step(4, 3, v=7)
    await b.step(3, 3, v=7)


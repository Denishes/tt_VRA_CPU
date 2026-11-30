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


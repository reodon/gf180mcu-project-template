# SPDX-FileCopyrightText: © 2025 Project Template Contributors
# SPDX-License-Identifier: Apache-2.0

# Tests of chip_top through its pads, with a model of the microcontroller
# that is the SPI master of the chip (see src/chip_core.sv):
#
#   input_PAD[0]   SCLK
#   input_PAD[1]   in_enable, 1 = input SPI (L6_DATA, IN_STATUS, IN_ERRORS)
#   input_PAD[2]   MOSI
#   input_PAD[3]   CS_N of the output SPI (the ST1 registers of m07)
#   bidir_PAD[7]   MISO, driven only while one of the slaves is selected
#   bidir_PAD[6]   st1_update, one clock when a complete ST1 is readable
#
# SPI mode 0, MSB first, 64-bit frames: {RW (1 = read), reserved [62:58],
# word address [57:32]} then 32 bits of data.
#
#   test_spi_registers  register reads and writes on both slaves, MISO
#                       released when no slave is selected
#   test_spi_input      L6_DATA writes, the word buffer, the error counters
#   test_spi_l6_to_st1  an L6 file written over the input SPI as a
#                       microcontroller would, until an ST1 can be read over
#                       the output SPI (L6_FILE, L6_MAX_MESSAGES; with
#                       2026248A.l6 the first ST1 is complete after 2
#                       messages, about 150 k clocks, 30 s with Icarus)
#
# With Icarus (the default), chip_core is first converted to plain Verilog by
# yosys-slang, see chip_core_for_icarus.

import os
import re
import subprocess
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import Timer, ClockCycles
from cocotb_tools.runner import get_runner

sim = os.getenv("SIM", "icarus")
gl = os.getenv("GL", False)
pdk_root = os.getenv("PDK_ROOT", Path(__file__).resolve().parent / "../gf180mcu")
pdk = os.getenv("PDK", "gf180mcuD")
scl = os.getenv("SCL", "gf180mcu_fd_sc_mcu7t5v0")
pad = os.getenv("PAD", "gf180mcu_fd_io")
sram = os.getenv("SRAM", "gf180mcu_fd_ip_sram")
slot = os.getenv("SLOT", "1x1")

# L6 messages (raw, 250 bytes = 2000 bits each) for test_spi_l6_to_st1.
l6_file = Path(os.getenv(
    "L6_FILE",
    Path(__file__).resolve().parent / "../../veryl-qzp/assets/2026248A.l6"))
l6_max_messages = int(os.getenv("L6_MAX_MESSAGES", "40"))

hdl_toplevel = "chip_top"

CLK_MHZ = 25                 # the clock of the design (CLOCK_PERIOD 40 ns)
CLK_NS = 1000 / CLK_MHZ
SCLK_HALF_NS = 4 * CLK_NS    # f_sclk = f_clk / 8, as m01 advises for reads

# Input pads
SCLK, IN_ENABLE, MOSI, CS_N = 0, 1, 2, 3
# Bidir pads
ST1_UPDATE, MISO = 6, 7

# Input SPI (byte addresses)
A_L6_DATA   = 0x000
A_IN_STATUS = 0x004
A_IN_ERRORS = 0x008
# Output SPI, the ST1 window of m07
ST1_BASE         = 0xC000
A_ST1_STATUS     = ST1_BASE + 0x000
A_ST1_MSG_INFO   = ST1_BASE + 0x004
A_ST1_EPOCH      = ST1_BASE + 0x008
A_ST1_SSR_INFO   = ST1_BASE + 0x00C
A_ST1_LENGTH     = ST1_BASE + 0x010
A_ST1_SOURCE     = ST1_BASE + 0x014
ST1_SLOT0        = ST1_BASE + 0x080
ST1_SLOT_SIZE    = 0x80
ST1_WINDOW       = 0x800

# m07 of src/chip_core.sv keeps 4 GNSS slots.
M07_NGNSS = 4


def bit(value, i):
    """Bit i of a pad vector as a character, '0', '1', 'z' or 'x'."""
    s = str(value).lower()
    return s[len(s) - 1 - i]


class SpiMaster:
    """The microcontroller: SPI master in mode 0 on the pads of chip_top.

    cocotb cannot drive single bits of input_PAD, so the whole vector is
    driven from a copy kept here. Bits other than the SPI ones (sel on a
    1x1 slot) stay 0.
    """

    def __init__(self, dut):
        self.dut = dut
        self.pads = 1 << CS_N    # SCLK low, nothing selected
        self.dut.input_PAD.value = self.pads

    def _set(self, i, v):
        if v:
            self.pads |= 1 << i
        else:
            self.pads &= ~(1 << i)

    def _drive(self):
        self.dut.input_PAD.value = self.pads

    def miso(self):
        return bit(self.dut.bidir_PAD.value, MISO)

    async def frame(self, out_spi, word):
        """One 64-bit frame; returns the 64 bits seen on MISO."""
        half = Timer(SCLK_HALF_NS, unit="ns")
        # Select, with the first bit on MOSI.
        if out_spi:
            self._set(CS_N, 0)
        else:
            self._set(IN_ENABLE, 1)
        self._set(MOSI, (word >> 63) & 1)
        self._drive()
        await half

        miso = 0
        for i in range(63, -1, -1):
            # MISO and MOSI are sampled on the rising edge of SCLK.
            m = self.miso()
            assert m in "01", f"MISO is '{m}' at bit {i} of a frame"
            miso = (miso << 1) | int(m)
            self._set(SCLK, 1)
            self._drive()
            await half
            self._set(SCLK, 0)
            if i > 0:
                self._set(MOSI, (word >> (i - 1)) & 1)
            self._drive()
            await half

        # Deselect, and leave the chip select high for a while.
        self._set(CS_N, 1)
        self._set(IN_ENABLE, 0)
        self._set(MOSI, 0)
        self._drive()
        await Timer(2 * SCLK_HALF_NS, unit="ns")
        return miso

    @staticmethod
    def command(read, addr):
        assert addr % 4 == 0
        return ((1 if read else 0) << 63) | ((addr >> 2) << 32)

    async def read(self, out_spi, addr):
        miso = await self.frame(out_spi, self.command(True, addr))
        assert miso >> 32 == 0, \
            f"MISO not 0 during the command of a read of {addr:#x}: {miso >> 32:#x}"
        return miso & 0xFFFFFFFF

    async def write(self, out_spi, addr, data):
        miso = await self.frame(out_spi, self.command(False, addr) | (data & 0xFFFFFFFF))
        assert miso == 0, f"MISO not 0 during a write of {addr:#x}: {miso:#x}"

    async def cut_frame(self, out_spi, word, bits):
        """A frame cut after `bits` bits by deselecting the slave."""
        self._set(CS_N if out_spi else IN_ENABLE, 0 if out_spi else 1)
        self._drive()
        await Timer(SCLK_HALF_NS, unit="ns")
        for i in range(63, 63 - bits, -1):
            self._set(MOSI, (word >> i) & 1)
            self._drive()
            await Timer(SCLK_HALF_NS, unit="ns")
            self._set(SCLK, 1)
            self._drive()
            await Timer(SCLK_HALF_NS, unit="ns")
            self._set(SCLK, 0)
            self._drive()
        self._set(CS_N, 1)
        self._set(IN_ENABLE, 0)
        self._set(MOSI, 0)
        self._drive()
        await Timer(2 * SCLK_HALF_NS, unit="ns")

    # The registers of the chip

    async def in_read(self, addr):
        return await self.read(False, addr)

    async def in_write(self, addr, data):
        await self.write(False, addr, data)

    async def out_read(self, addr):
        return await self.read(True, addr)


def in_status(v):
    return {
        "buf_full": v & 1,
        "busy": (v >> 1) & 1,
        "locked": (v >> 2) & 1,
        "synced": (v >> 3) & 1,
        "words": v >> 16,
    }


def in_errors(v):
    return {"dropped": v & 0xFF, "aborted": (v >> 8) & 0xFF, "lost": (v >> 16) & 0xFF}


def st1_status(v):
    return {
        "valid": v & 1,
        "busy": (v >> 1) & 1,
        "error": (v >> 2) & 1,
        "trunc": (v >> 3) & 1,
        "m03_status": (v >> 4) & 7,
        "generation": v >> 16,
    }


async def set_defaults(dut):
    dut.input_PAD.value = 1 << CS_N

async def enable_power(dut):
    dut.VDD.value = 1
    dut.VSS.value = 0

async def start_clock(clock, freq=CLK_MHZ):
    """Start the clock @ freq MHz"""
    c = Clock(clock, 1 / freq * 1000, "ns")
    cocotb.start_soon(c.start())


async def reset(reset, active_low=True, time_ns=1000):
    """Reset dut"""
    cocotb.log.info("Reset asserted...")

    reset.value = not active_low
    await Timer(time_ns, "ns")
    reset.value = active_low

    cocotb.log.info("Reset deasserted.")


async def start_up(dut):
    """Startup sequence"""
    await set_defaults(dut)
    if gl:
        await enable_power(dut)
    await start_clock(dut.clk_PAD)
    await reset(dut.rst_n_PAD)
    # The reset is released through two flip-flops.
    await ClockCycles(dut.clk_PAD, 4)


@cocotb.test()
async def test_spi_registers(dut):
    """Reads and writes of the registers of both SPI slaves"""

    logger = cocotb.log.getChild("test_spi_registers")
    await start_up(dut)
    mcu = SpiMaster(dut)

    # No slave selected: MISO is released for the other devices on the bus.
    await ClockCycles(dut.clk_PAD, 10)
    assert mcu.miso() == "z", f"MISO driven while no slave is selected: '{mcu.miso()}'"

    # Input SPI after reset
    status = await mcu.in_read(A_IN_STATUS)
    logger.info("IN_STATUS %#010x %s", status, in_status(status))
    assert status == 0, f"IN_STATUS after reset {status:#x}"
    errors = await mcu.in_read(A_IN_ERRORS)
    assert errors == 0, f"IN_ERRORS after reset {errors:#x}"
    assert await mcu.in_read(A_L6_DATA) == 0
    assert await mcu.in_read(0x00C) == 0
    assert await mcu.in_read(ST1_BASE) == 0, "the input SPI answers in the ST1 window"
    assert mcu.miso() == "z", "MISO driven after a frame of the input SPI"

    # Writes to unused addresses are ignored.
    await mcu.in_write(0x00C, 0xFFFFFFFF)
    await mcu.in_write(A_IN_STATUS, 0xFFFFFFFF)
    assert await mcu.in_read(A_IN_STATUS) == 0
    assert await mcu.in_read(A_IN_ERRORS) == 0

    # Output SPI: no ST1 yet, the bank is empty.
    st1 = await mcu.out_read(A_ST1_STATUS)
    logger.info("ST1_STATUS %#010x %s", st1, st1_status(st1))
    assert st1 == 0, f"ST1_STATUS after reset {st1:#x}"
    for addr in range(ST1_BASE, ST1_BASE + ST1_WINDOW, 0x100):
        assert await mcu.out_read(addr) == 0, f"{addr:#x} not 0 after reset"
    # Outside the window
    assert await mcu.out_read(ST1_BASE + ST1_WINDOW) == 0
    assert await mcu.out_read(A_IN_STATUS) == 0, "the output SPI answers at IN_STATUS"
    assert mcu.miso() == "z", "MISO driven after a frame of the output SPI"

    # A write to the output SPI is ignored (read only registers).
    await mcu.write(True, A_ST1_STATUS, 0xFFFFFFFF)
    assert await mcu.out_read(A_ST1_STATUS) == 0

    # Nothing went to the L6 chain.
    assert await mcu.in_read(A_IN_STATUS) == 0
    assert await mcu.in_read(A_IN_ERRORS) == 0

    logger.info("Done!")


@cocotb.test()
async def test_spi_input(dut):
    """L6_DATA writes, the word buffer and the error counters"""

    logger = cocotb.log.getChild("test_spi_input")
    await start_up(dut)
    mcu = SpiMaster(dut)

    # One word: taken at once by the bit pacer, which sends it for 32 * 25
    # clocks.
    await mcu.in_write(A_L6_DATA, 0x12345678)
    s = in_status(await mcu.in_read(A_IN_STATUS))
    logger.info("after one word: %s", s)
    assert s["words"] == 1 and s["busy"] == 1 and s["buf_full"] == 0, s

    # Back to back writes: a frame takes 64 * 8 clocks, less than the 800
    # clocks of a word, so the buffer fills and words get dropped.
    n = 6
    for i in range(n):
        await mcu.in_write(A_L6_DATA, 0xA5A50000 + i)
    s = in_status(await mcu.in_read(A_IN_STATUS))
    e = in_errors(await mcu.in_read(A_IN_ERRORS))
    logger.info("after %d words back to back: %s %s", n, s, e)
    assert e["dropped"] >= 1, "no word dropped although the buffer was full"
    assert s["words"] - 1 + e["dropped"] == n, (s, e)
    assert e["aborted"] == 0 and e["lost"] == 0, e

    # Writing IN_ERRORS clears the counters, not the word count.
    await mcu.in_write(A_IN_ERRORS, 0)
    assert await mcu.in_read(A_IN_ERRORS) == 0
    words = in_status(await mcu.in_read(A_IN_STATUS))["words"]
    assert words == s["words"]

    # A microcontroller that waits for IN_STATUS[0] loses nothing.
    for i in range(n):
        while in_status(await mcu.in_read(A_IN_STATUS))["buf_full"]:
            pass
        await mcu.in_write(A_L6_DATA, 0x5A5A0000 + i)
    s = in_status(await mcu.in_read(A_IN_STATUS))
    e = in_errors(await mcu.in_read(A_IN_ERRORS))
    logger.info("after %d words with flow control: %s %s", n, s, e)
    assert s["words"] == words + n and e["dropped"] == 0, (s, e)

    # A frame cut by the chip select is reported and not written.
    await mcu.cut_frame(False, SpiMaster.command(False, A_L6_DATA) | 0xFFFFFFFF, 40)
    s = in_status(await mcu.in_read(A_IN_STATUS))
    e = in_errors(await mcu.in_read(A_IN_ERRORS))
    logger.info("after a cut frame: %s %s", s, e)
    assert e["aborted"] == 1 and s["words"] == words + n, (s, e)

    # The bit pacer runs dry.
    await ClockCycles(dut.clk_PAD, 3 * 32 * 25)
    s = in_status(await mcu.in_read(A_IN_STATUS))
    assert s["busy"] == 0 and s["buf_full"] == 0, s

    logger.info("Done!")


@cocotb.test(skip=not l6_file.exists())
async def test_spi_l6_to_st1(dut):
    """L6 messages in over the input SPI, an ST1 out over the output SPI"""

    logger = cocotb.log.getChild("test_spi_l6_to_st1")
    await start_up(dut)
    mcu = SpiMaster(dut)

    data = l6_file.read_bytes()
    msg_bytes = 250
    n_msg = min(l6_max_messages, len(data) // msg_bytes)
    data = data[:n_msg * msg_bytes]
    words = [int.from_bytes(data[i:i + 4].ljust(4, b"\0"), "big")
             for i in range(0, len(data), 4)]
    logger.info("%s: %d messages, %d words", l6_file.name, n_msg, len(words))

    # st1_update is a one-clock pulse on a pad: count it in the background.
    updates = 0

    async def count_updates():
        nonlocal updates
        while True:
            await ClockCycles(dut.clk_PAD, 1)
            if bit(dut.bidir_PAD.value, ST1_UPDATE) == "1":
                updates += 1

    cocotb.start_soon(count_updates())

    # The microcontroller writes a word whenever IN_STATUS says the buffer is
    # free, and after each message looks at ST1_STATUS.
    st1 = st1_status(0)
    sent = 0
    words_per_msg = msg_bytes * 8 / 32
    for k, w in enumerate(words):
        while True:
            s = in_status(await mcu.in_read(A_IN_STATUS))
            if not s["buf_full"]:
                break
        await mcu.in_write(A_L6_DATA, w)
        sent += 1
        if int((k + 1) / words_per_msg) != int(k / words_per_msg):
            msg = int((k + 1) / words_per_msg)
            st1 = st1_status(await mcu.out_read(A_ST1_STATUS))
            logger.info("message %d sent: IN_STATUS %s, ST1_STATUS %s, updates %d",
                        msg, s, st1, updates)
            if st1["valid"] and not st1["busy"] and st1["generation"] >= 1:
                break

    # Let the last bits through the chain.
    while in_status(await mcu.in_read(A_IN_STATUS))["busy"]:
        pass
    await ClockCycles(dut.clk_PAD, 2000)

    s = in_status(await mcu.in_read(A_IN_STATUS))
    e = in_errors(await mcu.in_read(A_IN_ERRORS))
    logger.info("IN_STATUS %s, IN_ERRORS %s", s, e)
    assert s["words"] == sent, f"{s['words']} words taken, {sent} sent"
    assert e == {"dropped": 0, "aborted": 0, "lost": 0}, e
    assert s["locked"] == 1, "m02 not locked on the L6 stream"
    assert s["synced"] == 1, "m03 not synced on the CLAS messages"

    # Read one complete ST1, the way m07 asks: same GENERATION with VALID 1
    # and BUSY 0 before and after.
    status = await mcu.out_read(A_ST1_STATUS)
    st1 = st1_status(status)
    logger.info("ST1_STATUS %#010x %s, st1_update seen %d times", status, st1, updates)
    assert st1["valid"] == 1, f"no complete ST1 in {n_msg} messages"
    assert st1["busy"] == 0 and st1["error"] == 0, st1
    assert updates == st1["generation"], \
        f"st1_update pad pulsed {updates} times, GENERATION {st1['generation']}"

    msg_info = await mcu.out_read(A_ST1_MSG_INFO)
    epoch = await mcu.out_read(A_ST1_EPOCH)
    ssr_info = await mcu.out_read(A_ST1_SSR_INFO)
    length = await mcu.out_read(A_ST1_LENGTH)
    source = await mcu.out_read(A_ST1_SOURCE)
    nsys = (ssr_info >> 12) & 0xF
    logger.info("ST1: MSG_INFO %#x, EPOCH %d s, SSR_INFO %#x (Nsys %d), LENGTH %d bits,"
                " SOURCE %#x", msg_info, epoch, ssr_info, nsys, length, source)
    assert msg_info == (1 << 12) | 4073, f"ST1_MSG_INFO {msg_info:#x}"
    assert epoch < 604800, f"ST1_EPOCH {epoch}"
    assert 1 <= nsys <= 15, f"Nsys {nsys}"
    assert length > 0, "ST1_LENGTH 0"

    for i in range(M07_NGNSS):
        base = ST1_SLOT0 + i * ST1_SLOT_SIZE
        info = await mcu.out_read(base + 0x00)
        count = await mcu.out_read(base + 0x04)
        sat_lo = await mcu.out_read(base + 0x08)
        sat_hi = await mcu.out_read(base + 0x0C)
        sig = await mcu.out_read(base + 0x10)
        nsat, nsig, ncell = count & 0xFF, (count >> 8) & 0xFF, (count >> 16) & 0x3FF
        logger.info("GNSS slot %d: INFO %#x (GNSS ID %d), Nsat %d, Nsig %d, Ncell %d,"
                    " SAT_MASK %#012x, SIG_MASK %#x",
                    i, info, (info >> 4) & 0xF, nsat, nsig, ncell, sat_hi << 32 | sat_lo, sig)
        if i < min(nsys, M07_NGNSS):
            assert info & 1, f"GNSS slot {i} not valid, Nsys {nsys}"
            assert nsat == bin(sat_lo).count("1") + bin(sat_hi).count("1"), \
                f"slot {i}: Nsat {nsat} and the satellite mask disagree"
            assert nsig == bin(sig).count("1"), \
                f"slot {i}: Nsig {nsig} and the signal mask disagree"
            assert ncell == nsat * nsig, f"slot {i}: Ncell {ncell} != {nsat} * {nsig}"
        else:
            assert info == 0 and count == 0, f"GNSS slot {i} beyond Nsys {nsys} not empty"

    again = await mcu.out_read(A_ST1_STATUS)
    assert again == status, f"ST1 changed while read: {status:#x} -> {again:#x}"
    assert mcu.miso() == "z"

    logger.info("Done!")


def slot_pads():
    """NUM_INPUT_PADS, NUM_BIDIR_PADS, NUM_ANALOG_PADS of the slot, from
    src/slot_defines.svh."""
    text = (Path(__file__).resolve().parent / "../src/slot_defines.svh").read_text()
    block = re.search(rf"`ifdef SLOT_{slot.upper()}\b(.*?)`endif", text, re.S).group(1)
    return [int(re.search(rf"`define {name}\s+(\d+)", block).group(1))
            for name in ("NUM_INPUT_PADS", "NUM_BIDIR_PADS", "NUM_ANALOG_PADS")]


def chip_core_for_icarus(build_dir):
    """chip_core and the Veryl modules as plain Verilog, for Icarus Verilog.

    Icarus cannot read the SystemVerilog that Veryl writes (m03_.sv: `case
    ... inside`, packages), so yosys-slang, as in the LibreLane flow,
    elaborates chip_core for the slot and writes it out flattened. The SRAM
    macros are left as instances of the real models. chip_top.sv, read by
    Icarus itself, passes the pad counts as parameters, hence the dummy
    parameters added to the module.
    """
    src = Path(__file__).resolve().parent / "../src"
    build_dir.mkdir(parents=True, exist_ok=True)
    out = build_dir / "chip_core_rtl.v"
    sram_bb = build_dir / "sram_blackbox.v"
    sram_bb.write_text(
        "(* blackbox *)\n"
        f"module {sram}__sram512x8m8wm1 (CLK, CEN, GWEN, WEN, A, D, Q);\n"
        "  input CLK; input CEN; input GWEN; input [7:0] WEN; input [8:0] A;\n"
        "  input [7:0] D; output [7:0] Q;\n"
        "endmodule\n")
    n_in, n_bidir, n_analog = slot_pads()
    files = " ".join(str(src / f) for f in VERYL_SOURCES + ["chip_top.sv", "chip_core.sv"])
    script = (
        f"read_slang --single-unit -DSLOT_{slot.upper()} -DSRAM_{sram} -I{src} "
        f"{sram_bb} {files} --top chip_core "
        f"-G NUM_INPUT_PADS={n_in} -G NUM_BIDIR_PADS={n_bidir} -G NUM_ANALOG_PADS={n_analog}; "
        f"proc; bwmuxmap; opt_clean; write_verilog -noattr {out}")
    subprocess.run(["yosys", "-q", "-l", str(build_dir / "yosys_chip_core.log"), "-p", script],
                   check=True)
    text = out.read_text()
    head = "module chip_core("
    assert text.count(head) == 1, f"{out}: no single chip_core module"
    text = text.replace(head, "module chip_core #(\n"
                        f"  parameter NUM_INPUT_PADS = {n_in},\n"
                        f"  parameter NUM_BIDIR_PADS = {n_bidir},\n"
                        f"  parameter NUM_ANALOG_PADS = {n_analog}\n) (")
    out.write_text(text)
    return out


# The modules generated by Veryl, in the order of VERILOG_FILES in
# librelane/config.yaml.
VERYL_SOURCES = ["gf256.sv", "m03_.sv", "rs_syndrome.sv", "rs_bm.sv", "rs_chien.sv",
                 "rs_decoder.sv", "m01_.sv", "m02_.sv", "m07_.sv"]


def chip_top_runner():

    proj_path = Path(__file__).resolve().parent

    sources = []
    defines = {f"SLOT_{slot.upper()}": True}
    includes = [proj_path / "../src/"]

    # Set the LibreLane PDK/SCL/PAD defines
    defines[f"PDK_{pdk.replace('-','_')}"] = True
    defines[f"SCL_{scl}"] = True
    defines[f"PAD_{pad}"] = True
    defines[f"SRAM_{sram}"] = True

    if gl:
        # SCL models
        sources.append(Path(pdk_root) / pdk / "libs.ref" / scl / "verilog" / f"{scl}.v")
        if scl != "gf180mcu_as_sc_mcu7t3v3":
            sources.append(Path(pdk_root) / pdk / "libs.ref" / scl / "verilog" / "primitives.v")

        # We use the powered netlist
        sources.append(proj_path / f"../final/pnl/{hdl_toplevel}.pnl.v")

        defines.update({"FUNCTIONAL": True, "USE_POWER_PINS": True})
    elif sim == "icarus":
        sources.append(proj_path / "../src/chip_top.sv")
        sources.append(chip_core_for_icarus(proj_path / "sim_build"))
    else:
        for f in VERYL_SOURCES + ["chip_top.sv", "chip_core.sv"]:
            sources.append(proj_path / "../src" / f)

    sources += [
        # IO pad models
        Path(pdk_root) / pdk / f"libs.ref/{pad}/verilog/{pad}.v",

        # SRAM macros
        Path(pdk_root) / pdk / f"libs.ref/{sram}/verilog/{sram}__sram512x8m8wm1.v",

        # Custom IP
        proj_path / "../ip/gf180mcu_ws_ip__logo/vh/gf180mcu_ws_ip__logo.v",
        proj_path / "../ip/gf180mcu_ws_ip__marker/vh/gf180mcu_ws_ip__marker.v",
        proj_path / "../ip/gf180mcu_ws_ip__qrcode_id/vh/gf180mcu_ws_ip__qrcode_id.v",
        proj_path / "../ip/gf180mcu_ws_ip__shuttle_id/vh/gf180mcu_ws_ip__shuttle_id.v",
        proj_path / "../ip/gf180mcu_ws_ip__project_id/vh/gf180mcu_ws_ip__project_id.v",

    ]

    build_args = []

    if sim == "icarus":
        # For debugging
        # build_args = ["-Winfloop", "-pfileline=1"]
        pass

    if sim == "verilator":
        build_args = ["--timing", "--trace", "--trace-fst", "--trace-structs"]

    runner = get_runner(sim)
    runner.build(
        sources=sources,
        hdl_toplevel=hdl_toplevel,
        defines=defines,
        always=True,
        includes=includes,
        build_args=build_args,
        waves=True,
    )

    plusargs = []

    runner.test(
        hdl_toplevel=hdl_toplevel,
        test_module="chip_top_tb,",
        plusargs=plusargs,
        waves=True,
    )


if __name__ == "__main__":
    chip_top_runner()

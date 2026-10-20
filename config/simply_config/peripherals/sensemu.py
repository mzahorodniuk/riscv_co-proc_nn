# Description: SENSEMU, the sensor emulator's slave (embedded only, steps 17 and
#              19, test only): an AXI4 slave on MBUS with the emulator's
#              registers and its push window (hw/xilinx/rtl/sens/sens_emu_regs.sv).
#              The core reads the emulated sensor through the Quad SPI on PBUS.

from general.addr_range import Addr_Ranges
from .peripheral import Peripheral

class SensEmu(Peripheral):
	# Registers up to the emulator's push window, 0x800 .. 0xFFF
	min_addr_space = 0x1000

	def __init__(self, base_name: str, addr_ranges_list: Addr_Ranges, clock_domain: str, clock_frequency: int):

		super().__init__(base_name, addr_ranges_list, clock_domain, clock_frequency)

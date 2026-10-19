# Description: SPI, a Xilinx AXI Quad SPI master on PBUS (embedded, step 19): the
#              core reads the sensor through it (standard SPI, one slave select,
#              16-byte FIFOs). Registers per PG153, 0x00 .. 0x7F.

from general.addr_range import Addr_Ranges
from .peripheral import Peripheral

class Spi(Peripheral):
	# AXI-Lite register space of axi_quad_spi: 0x60 .. 0x74 used, 7 address bits
	min_addr_space = 0x80

	def __init__(self, base_name: str, addr_ranges_list: Addr_Ranges, clock_domain: str, clock_frequency: int):

		super().__init__(base_name, addr_ranges_list, clock_domain, clock_frequency)
		self.HAL_DRIVER = True

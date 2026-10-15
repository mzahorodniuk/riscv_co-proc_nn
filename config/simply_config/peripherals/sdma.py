# Description: SDMA, the sensor DMA (embedded only, step 17): an AXI4 slave on
#              MBUS with its registers and the sensor emulator's push window
#              (hw/xilinx/rtl/sdma/sdma_top.sv). Its ring writes come in
#              through its own MBUS master, SDMA_MASTER.

from general.addr_range import Addr_Ranges
from .peripheral import Peripheral

class SDma(Peripheral):
	# Registers up to the emulator's push window, 0x800 .. 0xFFF
	min_addr_space = 0x1000

	def __init__(self, base_name: str, addr_ranges_list: Addr_Ranges, clock_domain: str, clock_frequency: int):

		super().__init__(base_name, addr_ranges_list, clock_domain, clock_frequency)

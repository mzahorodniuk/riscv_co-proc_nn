# Description: NNMEM, the memory the CPU shares with the NN co-processor
#              (embedded only). Port A is an AXI BRAM controller on MBUS
#              (ips/embedded/xlnx_nnmem_<n>), port B belongs to the co-processor.

from general.addr_range import Addr_Ranges
from .peripheral import Peripheral
from .bram import Bram

class NNMem(Peripheral):
	def __init__(self, base_name: str, addr_ranges_list: Addr_Ranges, clock_domain: str, clock_frequency: int):

		super().__init__(base_name, addr_ranges_list, clock_domain, clock_frequency)
		self.IS_A_MEMORY = True

	# Same depth rule as BRAM (range size / XLEN bytes), written into
	# <root_path>/xlnx_nnmem_<n>/config.tcl
	def config_ip(self, root_path: str, **kwargs) -> None:
		Bram.config_ip(self, root_path, **kwargs)

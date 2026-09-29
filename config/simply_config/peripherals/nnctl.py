# Description: NNCTL, the NN co-processor's bus front-end (embedded only): an
#              AXI4 slave on MBUS (hw/xilinx/rtl/coproc/nn_coproc_axi.sv) that
#              lets any core issue co-processor ops with loads and stores.

from general.addr_range import Addr_Ranges
from .peripheral import Peripheral

class NNCtl(Peripheral):
	# Registers up to the write-issued op window, 0x200 + 4 * 63
	min_addr_space = 0x300

	def __init__(self, base_name: str, addr_ranges_list: Addr_Ranges, clock_domain: str, clock_frequency: int):

		super().__init__(base_name, addr_ranges_list, clock_domain, clock_frequency)

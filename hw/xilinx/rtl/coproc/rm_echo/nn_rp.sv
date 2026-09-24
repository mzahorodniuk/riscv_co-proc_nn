// Description: Echo Reconfigurable Module of the NN co-processor. It computes
//              nothing useful; it exercises the APU path, the shim and the RP
//              memory port:
//                INFO 1/2/3  RM_ID / 0 / 0
//                0x3F ECHO   a + b, one cycle after the command
//                0x3E DELAY  a, b[15:0] cycles after the command
//                0x3D HANG   never answers (the shim times out)
//                0x3C MEMW   writes b to word a of the shared memory, returns 0
//                0x3B MEMR   returns word a of the shared memory
//              Every other op returns NN_ERR_UNSUPPORTED.

module nn_rp
  import nn_coproc_pkg::*;
(
    input  logic clk_i,
    input  logic rst_ni,

    input  logic        cmd_valid_i,
    input  logic [ 5:0] cmd_op_i,
    input  logic [31:0] cmd_a_i,
    input  logic [31:0] cmd_b_i,
    output logic        rsp_valid_o,
    output logic [31:0] rsp_data_o,

    output logic                 mem_en_o,
    output logic [          3:0] mem_we_o,
    output logic [NN_MEM_AW-1:0] mem_addr_o,
    output logic [         31:0] mem_wdata_o,
    input  logic [         31:0] mem_rdata_i,

    input  logic [NN_SPARE_W-1:0] spare_i,
    output logic [NN_SPARE_W-1:0] spare_o,
    output logic                  irq_o
);

  localparam logic [31:0] RM_ID = 32'h0EC0_0001;

  localparam logic [5:0] OP_ECHO  = 6'h3F;
  localparam logic [5:0] OP_DELAY = 6'h3E;
  localparam logic [5:0] OP_HANG  = 6'h3D;
  localparam logic [5:0] OP_MEMW  = 6'h3C;
  localparam logic [5:0] OP_MEMR  = 6'h3B;

  typedef enum logic [1:0] {
    IDLE,
    WAIT_CNT,
    WAIT_MEM,
    HANG
  } state_e;

  state_e        state_q;
  logic   [15:0] cnt_q;
  logic   [31:0] data_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q     <= IDLE;
      cnt_q       <= '0;
      data_q      <= '0;
      rsp_valid_o <= 1'b0;
      rsp_data_o  <= '0;
      mem_en_o    <= 1'b0;
      mem_we_o    <= '0;
      mem_addr_o  <= '0;
      mem_wdata_o <= '0;
    end else begin
      rsp_valid_o <= 1'b0;
      mem_en_o    <= 1'b0;
      mem_we_o    <= '0;

      unique case (state_q)
        IDLE: begin
          if (cmd_valid_i) begin
            unique case (cmd_op_i)
              NN_OP_INFO: begin
                rsp_valid_o <= 1'b1;
                unique case (cmd_a_i)
                  NN_INFO_RM_ID: rsp_data_o <= RM_ID;
                  NN_INFO_CRC,
                  NN_INFO_CAPS:  rsp_data_o <= '0;
                  default:       rsp_data_o <= NN_ERR_ARG;
                endcase
              end
              OP_ECHO: begin
                rsp_valid_o <= 1'b1;
                rsp_data_o  <= cmd_a_i + cmd_b_i;
              end
              OP_DELAY: begin
                data_q  <= cmd_a_i;
                cnt_q   <= cmd_b_i[15:0];
                state_q <= WAIT_CNT;
              end
              OP_HANG: begin
                state_q <= HANG;
              end
              OP_MEMW: begin
                mem_en_o    <= 1'b1;
                mem_we_o    <= 4'hF;
                mem_addr_o  <= cmd_a_i[NN_MEM_AW-1:0];
                mem_wdata_o <= cmd_b_i;
                rsp_valid_o <= 1'b1;
                rsp_data_o  <= '0;
              end
              OP_MEMR: begin
                mem_en_o   <= 1'b1;
                mem_addr_o <= cmd_a_i[NN_MEM_AW-1:0];
                cnt_q      <= 16'(NN_MEM_RD_LAT);
                state_q    <= WAIT_MEM;
              end
              default: begin
                rsp_valid_o <= 1'b1;
                rsp_data_o  <= NN_ERR_UNSUPPORTED;
              end
            endcase
          end
        end

        WAIT_CNT: begin
          if (cnt_q == '0) begin
            rsp_valid_o <= 1'b1;
            rsp_data_o  <= data_q;
            state_q     <= IDLE;
          end else begin
            cnt_q <= cnt_q - 1'b1;
          end
        end

        WAIT_MEM: begin
          if (cnt_q == '0) begin
            rsp_valid_o <= 1'b1;
            rsp_data_o  <= mem_rdata_i;
            state_q     <= IDLE;
          end else begin
            cnt_q <= cnt_q - 1'b1;
          end
        end

        HANG: ;  // left only by reset

        default: state_q <= IDLE;
      endcase
    end
  end

  assign spare_o = NN_SPARE_W'(1) << NN_SPARE_RM_PRESENT;
  assign irq_o   = 1'b0;

endmodule

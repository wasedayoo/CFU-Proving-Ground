/******************************************************************************************/
`default_nettype none
`include "config.vh"
/******************************************************************************************/
`ifdef RV64
`define PROC_IS_RV64 1
`else
`define PROC_IS_RV64 0
`endif

`define DBUS_OFFSET_W $clog2(`XBYTES)
`define PC_W $clog2(`IMEM_SIZE)  // PC width
`define ITYPE_W `INSTR_TYPE_WIDTH

/******************************************************************************************/
module cpu (
    input  wire                        clk_i,
    input  wire                        rst_i,
    input  wire                        stall_i,
    input  wire                        timer_irq_i,
    output wire [`IBUS_ADDR_WIDTH-1:0] ibus_araddr_o,
    input  wire [`IBUS_DATA_WIDTH-1:0] ibus_rdata_i,
    output wire [`DBUS_ADDR_WIDTH-1:0] dbus_addr_o,
    output wire                        dbus_wvalid_o,
    output wire [`DBUS_DATA_WIDTH-1:0] dbus_wdata_o,
    output wire [`DBUS_STRB_WIDTH-1:0] dbus_wstrb_o,
    input  wire [`DBUS_DATA_WIDTH-1:0] dbus_rdata_i
);
    wire w_stall = stall_i;

//------------------------------------------------------------------------------
// pipeline registers
//------------------------------------------------------------------------------
    // IF: Instruction Fetch
    reg [          `XLEN-1:0] r_pc;  // program counter

    // ID: Instruction Decode
    reg                       IfId_v;
    reg [          `XLEN-1:0] IfId_pc;
    reg [               31:0] IfId_ir;
    reg                       IfId_br_pred_tkn;
    reg [                1:0] IfId_pat_hist;
    reg                       IfId_load_muldiv_use;
    reg [       `ITYPE_W-1:0] IfId_instr_type;
    reg                       IfId_rf_we;
    reg [                4:0] IfId_rd;
    reg [                4:0] IfId_rs1;
    reg [                4:0] IfId_rs2;
    reg [                3:0] IfId_set;
    reg                       IfId_rs1_wb_hit;
    reg                       IfId_rs2_wb_hit;
    reg [          `XLEN-1:0] IfId_wb_bypass_data;

    // EX: Execution
    reg                       IdEx_v;
    reg [          `XLEN-1:0] IdEx_pc;
    reg [               31:0] IdEx_ir;
    reg                       IdEx_br_pred_tkn;
    reg [                1:0] IdEx_pat_hist;
    reg [`ALU_CTRL_WIDTH-1:0] IdEx_alu_ctrl;
    reg [`BRU_CTRL_WIDTH-1:0] IdEx_bru_ctrl;
    reg [`LSU_CTRL_WIDTH-1:0] IdEx_lsu_ctrl;
    reg [`MUL_CTRL_WIDTH-1:0] IdEx_mul_ctrl;
    reg [`DIV_CTRL_WIDTH-1:0] IdEx_div_ctrl;
    reg [`CFU_CTRL_WIDTH-1:0] IdEx_cfu_ctrl;
    reg [                2:0] IdEx_csr_ctrl;
    reg                       IdEx_sel_mstatus;
    reg                       IdEx_sel_mie;
    reg                       IdEx_sel_mtvec;
    reg                       IdEx_sel_mscratch;
    reg                       IdEx_sel_mepc;
    reg                       IdEx_sel_mcause;
    reg                       IdEx_sel_mset;
    reg                       IdEx_is_mret;
    reg                       IdEx_is_ecall;
    reg                       IdEx_rs1_fwd_Ma_to_Ex;
    reg                       IdEx_rs2_fwd_Ma_to_Ex;
    reg [          `XLEN-1:0] IdEx_src1;
    reg [          `XLEN-1:0] IdEx_src2;
    reg [          `XLEN-1:0] IdEx_imm;
    reg                       IdEx_rf_we;
    reg [                4:0] IdEx_rd;
    reg [                3:0] IdEx_set;
    reg [          `XLEN-1:0] IdEx_j_pc4;

    // MA: Memory Access
    reg                       ExMa_v;
    reg [          `XLEN-1:0] ExMa_pc;
    reg [               31:0] ExMa_ir;
    reg [                1:0] ExMa_pat_hist;
    reg                       ExMa_is_ctrl_tsfr;
    reg                       ExMa_br_tkn;
    reg                       ExMa_br_misp_rslt1;
    reg                       ExMa_br_misp_rslt2;
    reg [          `XLEN-1:0] ExMa_br_tkn_pc;
    reg [`LSU_CTRL_WIDTH-1:0] ExMa_lsu_ctrl;
    reg [ `DBUS_OFFSET_W-1:0] ExMa_dbus_offset;
    reg                       ExMa_rf_we;
    reg [                4:0] ExMa_rd;
    reg [                3:0] ExMa_set;
    reg [          `XLEN-1:0] ExMa_rslt;
    reg [          `XLEN-1:0] ExMa_mdc_rslt;  // mul_div_cfu_rslt
    reg                       ExMa_csr_we;
    reg                       ExMa_sel_mstatus;
    reg                       ExMa_sel_mie;
    reg                       ExMa_sel_mtvec;
    reg                       ExMa_sel_mscratch;
    reg                       ExMa_sel_mepc;
    reg                       ExMa_sel_mcause;
    reg                       ExMa_sel_mset;
    reg [          `XLEN-1:0] ExMa_csr_wdata;
    reg                       ExMa_is_mret;
    reg [          `XLEN-1:0] ExMa_mret_pc;
    reg                       ExMa_is_ecall;
    reg                       ExMa_j_b_insn;  // jump or branch insn
    reg                       ExMa_mul_stall;
    reg                       ExMa_div_stall;
    reg                       ExMa_stall;

    // WB: Write Back
    reg                       MaWb_v;
    reg [          `XLEN-1:0] MaWb_pc;
    reg [               31:0] MaWb_ir;
    reg                       MaWb_rf_we;
    reg [                4:0] MaWb_rd;
    reg [                3:0] MaWb_set;
    reg [          `XLEN-1:0] MaWb_rslt;

//------------------------------------------------------------------------------
// pipeline control
//------------------------------------------------------------------------------
    reg                       rst;
    always @(posedge clk_i) if (!w_stall) rst <= rst_i;

    wire Ma_br_tkn = (ExMa_v && ExMa_br_tkn);
    wire Ma_mret   = (ExMa_v && ExMa_is_mret && !ExMa_stall);
    wire Ma_ecall  = (ExMa_v && ExMa_is_ecall && !ExMa_stall);
    wire [`XLEN-1:0] Ma_retire_next_pc =
        ExMa_br_tkn ? ExMa_br_tkn_pc : ExMa_pc + 4;
    wire Ma_timer_irq = ExMa_v && timer_irq_i && csr_timer_irq_enabled &&
                        !ExMa_stall && !w_stall && !Ma_ecall && !Ma_mret &&
                        !ExMa_csr_we;
    wire        Ma_trap        = Ma_ecall || Ma_timer_irq;
    wire        Ma_csr_flush   = ExMa_v && ExMa_csr_we && !ExMa_stall;
    wire        Ma_br_misp     = (rst) ? 1 :
                                 (ExMa_v && ExMa_is_ctrl_tsfr &&
                                 ((Ma_br_tkn) ? ExMa_br_misp_rslt1 : ExMa_br_misp_rslt2));
    wire        Ma_flush       = Ma_br_misp || Ma_mret || Ma_trap || Ma_csr_flush;
    wire [`XLEN-1:0] Ma_redirect_pc  = (rst)         ? `RESET_VECTOR :
                                       (Ma_trap)     ? csr_mtvec :
                                       (Ma_mret)     ? ExMa_mret_pc :
                                       (ExMa_br_tkn) ? ExMa_br_tkn_pc : ExMa_pc+4;

    wire If_v = (Ma_flush) ? 0 : (IfId_load_muldiv_use) ? IfId_v : 1;
    wire Id_v = (Ma_flush || IfId_load_muldiv_use) ? 0 : IfId_v;
    wire Ex_v = (Ma_flush) ? 0 : IdEx_v;
    wire Ma_v = ExMa_v && !Ma_ecall;
    wire stall = ExMa_stall;

//------------------------------------------------------------------------------
// IF: Instruction Fetch
//------------------------------------------------------------------------------
    wire [`PC_W-1:0] If_pc;  // the program counter of the next clock cycle
    wire [`PC_W-1:0] If_pc_inc;  //
    wire If_pc_stall;
    wire [1:0] If_pat_hist;
    wire If_br_pred_tkn;
    wire [`XLEN-1:0] If_br_pred_pc;
    wire [`ITYPE_W-1:0] If_instr_type;
    wire If_rf_we;
    wire [4:0] If_rd;
    wire [4:0] If_rs1;
    wire [4:0] If_rs2;
    wire [31:0] If_ir;  // instruction from imem

    assign ibus_araddr_o = If_pc;  // read address of imem
    assign If_ir = ibus_rdata_i;  // instruction from imem

    bimodal bimodal (
        .clk_i        (clk_i),           // input  wire
        .rst_i        (rst),             // input  wire
        .stall_i      (w_stall),         // input  wire
        .raddr_i      (If_pc),           // input  wire [`XLEN-1:0]
        .pat_hist_o   (If_pat_hist),     // output reg        [1:0]
        .br_pred_tkn_o(If_br_pred_tkn),  // output wire
        .br_pred_pc_o (If_br_pred_pc),   // output reg  [`XLEN-1:0]
        .br_tkn_i     (Ma_br_tkn),       // input  wire
        .br_tsfr_i    (ExMa_j_b_insn),   // input  wire
        .waddr_i      (ExMa_pc),         // input  wire [`XLEN-1:0]
        .pat_hist_i   (ExMa_pat_hist),   // input  wire       [1:0]
        .br_tkn_pc_i  (ExMa_br_tkn_pc)   // input  wire [`XLEN-1:0]
    );

    assign If_pc_stall = ExMa_stall || IfId_load_muldiv_use;
    assign If_pc_inc = (If_pc_stall) ? 0 : 4;
    assign If_pc = (w_stall) ? r_pc :
                   (Ma_flush                     ) ? Ma_redirect_pc :
                   (!If_pc_stall & If_br_pred_tkn) ? If_br_pred_pc : r_pc+If_pc_inc;

    pre_decoder pre_decoder (
        .ir_i        (If_ir),          // input  wire         [31:0]
        .instr_type_o(If_instr_type),  // output wire [`ITYPE_W-1:0]
        .rf_we_o     (If_rf_we),       // output wire
        .rd_o        (If_rd),          // output wire          [4:0]
        .rs1_o       (If_rs1),         // output wire          [4:0]
        .rs2_o       (If_rs2)          // output wire          [4:0]
    );

    wire If_load_muldiv_use = IfId_v && !Ma_flush && !IfId_load_muldiv_use
                              && (Id_lsu_ctrl[`LSU_CTRL_IS_LOAD] ||
                                  Id_mul_ctrl[`MUL_CTRL_IS_MUL] ||
                                  Id_div_ctrl[`DIV_CTRL_IS_DIV] ||
                                  Id_cfu_ctrl[`CFU_CTRL_IS_CFU]  )
                              && IfId_rf_we && (IfId_set == csr_cur_set)
                              && ((IfId_rd==If_rs1) || (IfId_rd==If_rs2));

    always @(posedge clk_i) if (!w_stall) begin
        r_pc <= If_pc;  // update pc
        if (rst) begin
            IfId_v               <= 0;
            IfId_pc              <= 0;
            IfId_ir              <= `NOP;
            IfId_load_muldiv_use <= 0;
        end else if (!ExMa_stall) begin
            IfId_v               <= If_v;
            IfId_load_muldiv_use <= If_load_muldiv_use;
            if (!IfId_load_muldiv_use) begin
                IfId_pc          <= r_pc;
                IfId_ir          <= If_ir;
                IfId_br_pred_tkn <= If_br_pred_tkn;
                IfId_pat_hist    <= If_pat_hist;
                IfId_instr_type  <= If_instr_type;
                IfId_rf_we       <= If_rf_we;
                IfId_rd          <= If_rd;
                IfId_rs1         <= If_rs1;
                IfId_rs2         <= If_rs2;
                IfId_set         <= csr_cur_set;
            end
        end
    end

//------------------------------------------------------------------------------
// ID: Instruction Decode
//------------------------------------------------------------------------------
    // instruction decoder
    wire [`SRC2_CTRL_WIDTH-1:0] Id_src2_ctrl;
    wire [ `ALU_CTRL_WIDTH-1:0] Id_alu_ctrl;
    wire [ `BRU_CTRL_WIDTH-1:0] Id_bru_ctrl;
    wire [ `LSU_CTRL_WIDTH-1:0] Id_lsu_ctrl;
    wire [ `MUL_CTRL_WIDTH-1:0] Id_mul_ctrl;
    wire [ `DIV_CTRL_WIDTH-1:0] Id_div_ctrl;
    wire [ `CFU_CTRL_WIDTH-1:0] Id_cfu_ctrl;
    wire [                2:0] Id_csr_ctrl;
    wire                       Id_sel_mstatus;
    wire                       Id_sel_mie;
    wire                       Id_sel_mtvec;
    wire                       Id_sel_mscratch;
    wire                       Id_sel_mepc;
    wire                       Id_sel_mcause;
    wire                       Id_sel_mset;
    wire                       Id_is_mret;
    wire                       Id_is_ecall;
    decoder decoder (
        .ir_i       (IfId_ir),       // input  wire                 [31:0]
        .src2_ctrl_o(Id_src2_ctrl),  // output wire [`SRC2_CTRL_WIDTH-1:0]
        .alu_ctrl_o (Id_alu_ctrl),   // output wire  [`ALU_CTRL_WIDTH-1:0]
        .bru_ctrl_o (Id_bru_ctrl),   // output wire  [`BRU_CTRL_WIDTH-1:0]
        .lsu_ctrl_o (Id_lsu_ctrl),   // output wire  [`LSU_CTRL_WIDTH-1:0]
        .mul_ctrl_o (Id_mul_ctrl),   // output wire  [`MUL_CTRL_WIDTH-1:0]
        .div_ctrl_o (Id_div_ctrl),   // output wire  [`DIV_CTRL_WIDTH-1:0]
        .cfu_ctrl_o (Id_cfu_ctrl),   // output wire  [`CFU_CTRL_WIDTH-1:0]
        .sel_mstatus_o  (Id_sel_mstatus),
        .sel_mie_o      (Id_sel_mie),
        .sel_mtvec_o    (Id_sel_mtvec),
        .sel_mscratch_o (Id_sel_mscratch),
        .sel_mepc_o     (Id_sel_mepc),
        .sel_mcause_o   (Id_sel_mcause),
        .sel_mset_o     (Id_sel_mset),
        .csr_ctrl_o (Id_csr_ctrl),   // output wire                 [2:0]
        .is_mret_o  (Id_is_mret),    // output wire
        .is_ecall_o (Id_is_ecall)    // output wire
    );

    // immediate value generator
    wire [`XLEN-1:0] Id_imm;
    imm_gen imm_gen (
        .ir_i        (IfId_ir),          // input  wire         [31:0]
        .instr_type_i(IfId_instr_type),  // input  wire [`ITYPE_W-1;0]
        .imm_o       (Id_imm)            // output wire    [`XLEN-1:0]
    );

    // register file
    wire [`XLEN-1:0] Id_xrs1_t;
    wire [`XLEN-1:0] Id_xrs2_t;
    wire [`XLEN-1:0] Id_xrs1;
    wire [`XLEN-1:0] Id_xrs2;
    wire             Wb_xreg_we = MaWb_v && MaWb_rf_we && !ExMa_stall;
    wire             Id_enable  = !w_stall && !rst && !If_pc_stall;
    wire             Id_we      = Wb_xreg_we && !w_stall;
    wire [      8:0] Id_rs1_addr = Id_enable ? {csr_cur_set, If_ir[19:15]} : {IfId_set, IfId_rs1};
    wire [      8:0] Id_rs2_addr = Id_enable ? {csr_cur_set, If_ir[24:20]} : {IfId_set, IfId_rs2};
    wire [      8:0] Wb_rd_addr  = {MaWb_set, MaWb_rd};

    regfile xreg (
        .clk_i  (clk_i),        // input  wire
        .rs1_i  (Id_rs1_addr),  // input  wire       [8:0]
        .rs2_i  (Id_rs2_addr),  // input  wire       [8:0]
        .xrs1_o (Id_xrs1_t),    // output wire [`XLEN-1:0]
        .xrs2_o (Id_xrs2_t),    // output wire [`XLEN-1:0]
        .we_i   (Id_we),        // input  wire
        .rd_i   (Wb_rd_addr),   // input  wire       [8:0]
        .wdata_i(MaWb_rslt)     // input  wire [`XLEN-1:0]
    );

    always @(posedge clk_i) if (!w_stall) begin
        IfId_wb_bypass_data <= MaWb_rslt;
        if (rst) begin
            IfId_rs1_wb_hit <= 1'b0;
            IfId_rs2_wb_hit <= 1'b0;
        end else begin
            IfId_rs1_wb_hit <= Id_we && (Wb_rd_addr == Id_rs1_addr);
            IfId_rs2_wb_hit <= Id_we && (Wb_rd_addr == Id_rs2_addr);
        end
    end

    assign Id_xrs1 = (IfId_rs1 == 0) ? 0 :
                     (Id_we && ({IfId_set, IfId_rs1} == Wb_rd_addr)) ? MaWb_rslt :
                     IfId_rs1_wb_hit ? IfId_wb_bypass_data : Id_xrs1_t;
    assign Id_xrs2 = (IfId_rs2 == 0) ? 0 :
                     (Id_we && ({IfId_set, IfId_rs2} == Wb_rd_addr)) ? MaWb_rslt :
                     IfId_rs2_wb_hit ? IfId_wb_bypass_data : Id_xrs2_t;

    // data forwarding
    wire Id_rs1_fwd_Ma_to_Ex = IdEx_v && IdEx_rf_we && (IdEx_set == IfId_set) && (IdEx_rd == IfId_rs1);
    wire Id_rs2_fwd_Ma_to_Ex = IdEx_v && IdEx_rf_we && (IdEx_set == IfId_set) && (IdEx_rd == IfId_rs2);
    wire Id_rs1_fwd_Wb_to_Ex = ExMa_v && ExMa_rf_we && (ExMa_set == IfId_set) && (ExMa_rd == IfId_rs1);
    wire Id_rs2_fwd_Wb_to_Ex = ExMa_v && ExMa_rf_we && (ExMa_set == IfId_set) && (ExMa_rd == IfId_rs2);

    wire Id_use_imm = Id_src2_ctrl[`SRC2_CTRL_USE_AUIPC] | Id_src2_ctrl[`SRC2_CTRL_USE_IMM];

    // source select
    wire [`XLEN-1:0] Id_src1 = (Id_src2_ctrl[`SRC2_CTRL_USE_AUIPC]) ? IfId_pc :
                               (Id_rs1_fwd_Wb_to_Ex) ? Ma_rslt : Id_xrs1;
    wire [`XLEN-1:0] Id_src2 = (Id_rs2_fwd_Wb_to_Ex) ? Ma_rslt :
                               (Id_use_imm) ? Id_imm : Id_xrs2;

    wire [`XLEN-1:0] Id_j_pc4 = (Id_bru_ctrl[`BRU_CTRL_IS_JAL_JALR]) ? IfId_pc + 4 : 0;

    always @(posedge clk_i) if (!w_stall) begin
        if (rst) begin
            IdEx_v  <= 0;
            IdEx_pc <= 0;
            IdEx_ir <= `NOP;
        end else if (!ExMa_stall) begin
            IdEx_v                <= Id_v;
            IdEx_pc               <= IfId_pc;
            IdEx_j_pc4            <= Id_j_pc4;
            IdEx_ir               <= IfId_ir;
            IdEx_br_pred_tkn      <= IfId_br_pred_tkn;
            IdEx_pat_hist         <= IfId_pat_hist;
            IdEx_alu_ctrl         <= Id_alu_ctrl;
            IdEx_bru_ctrl         <= Id_bru_ctrl;
            IdEx_lsu_ctrl         <= Id_lsu_ctrl;
            IdEx_mul_ctrl         <= Id_mul_ctrl;
            IdEx_div_ctrl         <= Id_div_ctrl;
            IdEx_csr_ctrl         <= Id_csr_ctrl;
            IdEx_sel_mstatus      <= Id_sel_mstatus;
            IdEx_sel_mie          <= Id_sel_mie;
            IdEx_sel_mtvec        <= Id_sel_mtvec;
            IdEx_sel_mscratch     <= Id_sel_mscratch;
            IdEx_sel_mepc         <= Id_sel_mepc;
            IdEx_sel_mcause       <= Id_sel_mcause;
            IdEx_sel_mset         <= Id_sel_mset;
            IdEx_is_mret          <= Id_is_mret;
            IdEx_is_ecall         <= Id_is_ecall;
            IdEx_rs1_fwd_Ma_to_Ex <= Id_rs1_fwd_Ma_to_Ex;
            IdEx_rs2_fwd_Ma_to_Ex <= Id_rs2_fwd_Ma_to_Ex;
            IdEx_src1             <= Id_src1;
            IdEx_src2             <= Id_src2;
            IdEx_imm              <= Id_imm;
            IdEx_rf_we            <= IfId_rf_we;
            IdEx_rd               <= IfId_rd;
            IdEx_set              <= IfId_set;
            IdEx_cfu_ctrl         <= Id_cfu_ctrl;  // Note
        end
    end

//------------------------------------------------------------------------------
// EX: Execution
//------------------------------------------------------------------------------
    wire Ex_valid = Ex_v && !ExMa_stall;

    ///// data forwarding
    wire [`XLEN-1:0] Ex_src1 = (IdEx_rs1_fwd_Ma_to_Ex) ? ExMa_rslt : IdEx_src1;
    wire [`XLEN-1:0] Ex_src2 = (IdEx_rs2_fwd_Ma_to_Ex) ? ExMa_rslt : IdEx_src2;

    ///// control and status registers
    wire [ `XLEN-1:0] csr_rdata;
    wire [ `XLEN-1:0] csr_mepc;
    wire [ `XLEN-1:0] csr_mtvec;
    wire              csr_timer_irq_enabled;
    wire [       3:0] csr_cur_set;
    wire [ `XLEN-1:0] Ex_csr_src = IdEx_csr_ctrl[2] ?
                                   {{(`XLEN-5){1'b0}}, IdEx_ir[19:15]} : Ex_src1;
    wire              Ex_csr_rw = (IdEx_csr_ctrl[1:0] == 2'b01);
    wire              Ex_csr_rs = (IdEx_csr_ctrl[1:0] == 2'b10);
    wire              Ex_csr_rc = (IdEx_csr_ctrl[1:0] == 2'b11);
    wire              Ex_csr_we = Ex_valid &&
                                  (IdEx_csr_ctrl != 0) &&
                                  (Ex_csr_rw || (IdEx_ir[19:15] != 0));
    wire [ `XLEN-1:0] Ex_csr_wdata =
        Ex_csr_rw ? Ex_csr_src :
        Ex_csr_rs ? (csr_rdata | Ex_csr_src) :
        Ex_csr_rc ? (csr_rdata & ~Ex_csr_src) : csr_rdata;
    wire [ `XLEN-1:0] Ex_mret_pc = csr_mepc;

    csr_file csr (
        .clk_i  (clk_i),
        .rst_i  (rst),
        .rsel_mstatus_i (IdEx_sel_mstatus),
        .rsel_mie_i     (IdEx_sel_mie),
        .rsel_mtvec_i   (IdEx_sel_mtvec),
        .rsel_mscratch_i(IdEx_sel_mscratch),
        .rsel_mepc_i    (IdEx_sel_mepc),
        .rsel_mcause_i  (IdEx_sel_mcause),
        .rsel_mset_i    (IdEx_sel_mset),
        .rdata_o(csr_rdata),
        .mepc_o (csr_mepc),
        .mtvec_o(csr_mtvec),
        .timer_irq_enabled_o(csr_timer_irq_enabled),
        .cur_set_o(csr_cur_set),
        .we_i   (ExMa_v && ExMa_csr_we && !ExMa_stall && !w_stall),
        .wsel_mstatus_i (ExMa_sel_mstatus),
        .wsel_mie_i     (ExMa_sel_mie),
        .wsel_mtvec_i   (ExMa_sel_mtvec),
        .wsel_mscratch_i(ExMa_sel_mscratch),
        .wsel_mepc_i    (ExMa_sel_mepc),
        .wsel_mcause_i  (ExMa_sel_mcause),
        .wsel_mset_i    (ExMa_sel_mset),
        .wdata_i(ExMa_csr_wdata),
        .mret_i (Ma_mret && !ExMa_stall && !w_stall),
        .trap_i (Ma_trap && !ExMa_stall && !w_stall),
        .trap_pc_i(Ma_timer_irq ? Ma_retire_next_pc : ExMa_pc),
        .trap_cause_i(Ma_timer_irq ?
            {1'b1, {(`XLEN-4){1'b0}}, 3'd7} :
            {{(`XLEN-4){1'b0}}, 4'd11})
    );

    ///// arithmetic logic unit
    wire [`XLEN-1:0] Ex_alu_rslt;
    alu alu (
        .alu_ctrl_i(IdEx_alu_ctrl),  // input  wire [`ALU_CTRL_WIDTH-1:0]
        .src1_i    (Ex_src1),        // input  wire           [`XLEN-1:0]
        .src2_i    (Ex_src2),        // input  wire           [`XLEN-1:0]
        .j_pc4_i   (IdEx_j_pc4),     // input  wire           [`XLEN-1:0]
        .rslt_o    (Ex_alu_rslt)     // output wire           [`XLEN-1:0]
    );

    ///// branch resolution unit
    wire             Ex_is_ctrl_tsfr;
    wire             Ex_br_tkn;
    wire             Ex_br_misp_rslt1;
    wire             Ex_br_misp_rslt2;
    wire [`XLEN-1:0] Ex_br_tkn_pc;
    bru bru (
        .bru_ctrl_i     (IdEx_bru_ctrl),     // input  wire [`BRU_CTRL_WIDTH-1:0]
        .src1_i         (Ex_src1),           // input  wire           [`XLEN-1:0]
        .src2_i         (Ex_src2),           // input  wire           [`XLEN-1:0]
        .pc_i           (IdEx_pc),           // input  wire           [`XLEN-1:0]
        .imm_i          (IdEx_imm),          // input  wire           [`XLEN-1:0]
        .npc_i          (IfId_pc),           // input  wire           [`XLEN-1:0]
        .br_pred_tkn_i  (IdEx_br_pred_tkn),  // input  wire
        .is_ctrl_tsfr_o (Ex_is_ctrl_tsfr),   // output wire
        .br_tkn_o       (Ex_br_tkn),         // output wire
        .br_misp_rslt1_o(Ex_br_misp_rslt1),  // output wire
        .br_misp_rslt2_o(Ex_br_misp_rslt2),  // output wire
        .br_tkn_pc_o    (Ex_br_tkn_pc)       // output wire           [`XLEN-1:0]
    );

    ///// store unit
    wire [         `XLEN-1:0] dbus_addr = dbus_addr_o;  // for simulation
    wire [         `XLEN-1:0] dbus_wdata = dbus_wdata_o;  // for simulation
    wire [`DBUS_OFFSET_W-1:0] dbus_offset;  // Note
    store_unit store_unit (
        .valid_i      (Ex_valid && !w_stall), // input  wire
        .lsu_ctrl_i   (IdEx_lsu_ctrl),  // input  wire [`LSU_CTRL_WIDTH-1:0]
        .src1_i       (Ex_src1),        // input  wire           [`XLEN-1:0]
        .src2_i       (Ex_src2),        // input  wire           [`XLEN-1:0]
        .imm_i        (IdEx_imm),       // input  wire           [`XLEN-1:0]
        .dbus_addr_o  (dbus_addr_o),    // output wire           [`XLEN-1:0]
        .dbus_offset_o(dbus_offset),    // output wire    [OFFSET_WIDTH-1:0]
        .dbus_wvalid_o(dbus_wvalid_o),  // output wire
        .dbus_wdata_o (dbus_wdata_o),   // output wire           [`XLEN-1:0]
        .dbus_wstrb_o (dbus_wstrb_o)    // output wire         [`XBYTES-1:0]
    );

    ///// multiplier unit
    wire             Ex_mul_stall;
    wire [`XLEN-1:0] Ex_mul_rslt;
    multiplier multiplier (
        .clk_i     (clk_i),          // input  wire
        .rst_i     (rst),            // input  wire // Note
        .stall_i   (w_stall),        // input  wire
        .valid_i   (Ex_valid),       // input  wire
        .mul_ctrl_i(IdEx_mul_ctrl),  // input  wire [`MUL_CTRL_WIDTH-1:0]
        .src1_i    (Ex_src1),        // input  wire           [`XLEN-1:0]
        .src2_i    (Ex_src2),        // input  wire           [`XLEN-1:0]
        .stall_o   (Ex_mul_stall),   // output wire
        .rslt_o    (Ex_mul_rslt)     // output wire           [`XLEN-1:0]
    );

    ///// divider unit
    wire             Ex_div_stall;
    wire [`XLEN-1:0] Ex_div_rslt;
    divider divider (
        .clk_i     (clk_i),          // input  wire
        .rst_i     (rst),            // input  wire
        .stall_i   (w_stall),        // input  wire // Note
        .valid_i   (Ex_valid),       // input  wire
        .div_ctrl_i(IdEx_div_ctrl),  // input  wire [`DIV_CTRL_WIDTH-1:0]
        .src1_i    (Ex_src1),        // input  wire           [`XLEN-1:0]
        .src2_i    (Ex_src2),        // input  wire           [`XLEN-1:0]
        .stall_o   (Ex_div_stall),   // output wire
        .rslt_o    (Ex_div_rslt)     // output wire           [`XLEN-1:0]
    );

    ///// custom function unit
    wire             Ex_cfu_en = IdEx_cfu_ctrl[0] & Ex_valid;
    wire             Ex_cfu_stall;
    wire [`XLEN-1:0] Ex_cfu_rslt;
    cfu cfu (
        .clk_i   (clk_i),                // input  wire
        .en_i    (Ex_cfu_en),            // input  wire
        .funct3_i(IdEx_cfu_ctrl[3:1]),   // input  wire [ 2:0]
        .funct7_i(IdEx_cfu_ctrl[10:4]),  // input  wire [ 6:0]
        .src1_i  (Ex_src1),              // input  wire [`XLEN-1:0]
        .src2_i  (Ex_src2),              // input  wire [`XLEN-1:0]
        .stall_o (Ex_cfu_stall),         // output wire
        .rslt_o  (Ex_cfu_rslt)           // output wire [`XLEN-1:0]
    );

    always @(posedge clk_i) if (!w_stall) begin
        ExMa_mul_stall <= Ex_mul_stall;
        ExMa_div_stall <= Ex_div_stall;
        ExMa_stall     <= Ex_mul_stall | Ex_div_stall | Ex_cfu_stall;
        ExMa_mdc_rslt  <= Ex_mul_rslt | Ex_div_rslt | Ex_cfu_rslt;
        if (rst) begin
            ExMa_v  <= 0;
            ExMa_pc <= 0;
            ExMa_ir <= `NOP;
        end else if (!ExMa_stall) begin
            ExMa_v             <= Ex_v;
            ExMa_pc            <= IdEx_pc;
            ExMa_ir            <= IdEx_ir;
            ExMa_pat_hist      <= IdEx_pat_hist;
            ExMa_is_ctrl_tsfr  <= Ex_is_ctrl_tsfr;
            ExMa_br_tkn        <= Ex_br_tkn;
            ExMa_br_misp_rslt1 <= Ex_br_misp_rslt1;
            ExMa_br_misp_rslt2 <= Ex_br_misp_rslt2;
            ExMa_br_tkn_pc     <= Ex_br_tkn_pc;
            ExMa_lsu_ctrl      <= IdEx_lsu_ctrl;
            ExMa_dbus_offset   <= dbus_offset;
            ExMa_rf_we         <= IdEx_rf_we;
            ExMa_rd            <= IdEx_rd;
            ExMa_set           <= IdEx_set;
            ExMa_rslt          <= (IdEx_csr_ctrl != 0) ? csr_rdata : Ex_alu_rslt;
            ExMa_csr_we        <= Ex_csr_we;
            ExMa_sel_mstatus   <= IdEx_sel_mstatus;
            ExMa_sel_mie       <= IdEx_sel_mie;
            ExMa_sel_mtvec     <= IdEx_sel_mtvec;
            ExMa_sel_mscratch  <= IdEx_sel_mscratch;
            ExMa_sel_mepc      <= IdEx_sel_mepc;
            ExMa_sel_mcause    <= IdEx_sel_mcause;
            ExMa_sel_mset      <= IdEx_sel_mset;
            ExMa_csr_wdata     <= Ex_csr_wdata;
            ExMa_is_mret       <= IdEx_is_mret && Ex_valid;
            ExMa_mret_pc       <= Ex_mret_pc;
            ExMa_is_ecall      <= IdEx_is_ecall && Ex_valid;
            ExMa_j_b_insn      <= IdEx_bru_ctrl[0] & Ex_valid;
        end
    end

//------------------------------------------------------------------------------
// MA: Memory Access
//------------------------------------------------------------------------------
    // load unit
    wire [`XLEN-1:0] Ma_load_rslt;
    load_unit load_unit (
        .lsu_ctrl_i   (ExMa_lsu_ctrl),     // input  wire [`LSU_CTRL_WIDTH-1:0]
        .dbus_offset_i(ExMa_dbus_offset),  // input  wire    [OFFSET_WIDTH-1:0]
        .dbus_rdata_i (dbus_rdata_i),      // input  wire           [`XLEN-1:0]
        .rslt_o       (Ma_load_rslt)       // output wire           [`XLEN-1:0]
    );

    wire [`XLEN-1:0] Ma_rslt = ExMa_rslt | ExMa_mdc_rslt | Ma_load_rslt;

    always @(posedge clk_i) if (!w_stall) begin
        if (rst) begin
            MaWb_v  <= 0;
            MaWb_pc <= 0;
            MaWb_ir <= `NOP;
        end else if (!ExMa_stall) begin
            MaWb_v     <= Ma_v;
            MaWb_pc    <= ExMa_pc;
            MaWb_ir    <= ExMa_ir;
            MaWb_rf_we <= ExMa_rf_we;
            MaWb_rd    <= ExMa_rd;
            MaWb_set   <= ExMa_set;
            MaWb_rslt  <= Ma_rslt;
        end
    end

//------------------------------------------------------------------------------
// WB: Write Back
//------------------------------------------------------------------------------
endmodule

`define BTB_IDXW $clog2(`BTB_ENTRY)  // BTB index width
`define BTB_OSTW $clog2(`IBUS_DATA_WIDTH/8)  // BTB offset width
/******************************************************************************************/
module bimodal (
    input  wire             clk_i,
    input  wire             rst_i,
    input  wire             stall_i,
    input  wire [     31:0] raddr_i,
    output wire [      1:0] pat_hist_o,
    output wire             br_pred_tkn_o,
    output wire [`PC_W-1:0] br_pred_pc_o,
    input  wire             br_tkn_i,
    input  wire             br_tsfr_i,
    input  wire [     31:0] waddr_i,
    input  wire [      1:0] pat_hist_i,
    input  wire [     31:0] br_tkn_pc_i
);

    integer i;
    (* ram_style = "block" *) reg [`PC_W-1:0] btb[0:`BTB_ENTRY-1];  // BTB, branch target buf
    initial for (i = 0; i < `BTB_ENTRY; i = i + 1) btb[i] = 0;  // init with weak untaken

    wire [1:0] w_cnt = (br_tkn_i) ? pat_hist_i + (pat_hist_i < 3) : pat_hist_i - (pat_hist_i > 0);
    wire [`BTB_IDXW-1:0] btb_ridx = raddr_i[`BTB_IDXW+`BTB_OSTW-1:`BTB_OSTW];
    wire [`BTB_IDXW-1:0] btb_widx = waddr_i[`BTB_IDXW+`BTB_OSTW-1:`BTB_OSTW];

    reg [31:0] r_btb_entry;
    always @(posedge clk_i) if (!stall_i) begin
        r_btb_entry <= btb[btb_ridx];
        if (br_tsfr_i) begin
            btb[btb_widx] <= {br_tkn_pc_i[`PC_W-1:2], w_cnt};  // lower tow bits for counter
        end
    end

    assign pat_hist_o    = r_btb_entry[1:0];
    assign br_pred_tkn_o = r_btb_entry[1];
    assign br_pred_pc_o  = {r_btb_entry[`PC_W-1:2], 2'b0};
endmodule

/******************************************************************************************/
module pre_decoder (
    input  wire [31:0] ir_i,
    output wire [ 2:0] instr_type_o,
    output wire        rf_we_o,
    output wire [ 4:0] rd_o,
    output wire [ 4:0] rs1_o,
    output wire [ 4:0] rs2_o
);

    wire [4:0] opcode = ir_i[6:2];
    assign instr_type_o = (opcode == 5'b01101) ? `U_TYPE :  // LUI
        (opcode == 5'b00101) ? `U_TYPE :  // AUIPC
        (opcode == 5'b11011) ? `J_TYPE :  // JAL
        (opcode == 5'b11001) ? `I_TYPE :  // JALR
        (opcode == 5'b11000) ? `B_TYPE :  // BRANCH
        (opcode == 5'b00000) ? `I_TYPE :  // LOAD
        (opcode == 5'b01000) ? `S_TYPE :  // STORE
        (opcode == 5'b00100) ? `I_TYPE :  // OP-IMM
        (`PROC_IS_RV64 && opcode == 5'b00110) ? `I_TYPE :  // OP-IMM-32
        (opcode == 5'b01100) ? `R_TYPE :  // OP
        (`PROC_IS_RV64 && opcode == 5'b01110) ? `R_TYPE :  // OP-32
        (opcode == 5'b00010) ? `R_TYPE :  // CUSTOM-0
        (opcode == 5'b11100 && ir_i[14:12] != 3'b000) ? `I_TYPE : `NONE_TYPE;  // CSR

    assign rd_o = ((instr_type_o == `S_TYPE) | (instr_type_o == `B_TYPE)) ? 0 : ir_i[11:7];
    assign rs1_o = ((instr_type_o == `U_TYPE) | (instr_type_o == `J_TYPE)) ? 0 : ir_i[19:15];
    assign rs2_o = ((instr_type_o == `I_TYPE) |
                    (instr_type_o == `U_TYPE) | (instr_type_o == `J_TYPE)) ? 0 : ir_i[24:20];
    assign rf_we_o = (rd_o != 0);
endmodule

/******************************************************************************************/
module regfile (  ///// 16-set synchronous BRAM register file (2x SDP RAMB36E1)
    input  wire        clk_i,
    input  wire [ 8:0] rs1_i,
    input  wire [ 8:0] rs2_i,
    output wire [`XLEN-1:0] xrs1_o,
    output wire [`XLEN-1:0] xrs2_o,
    input  wire        we_i,
    input  wire [ 8:0] rd_i,
    input  wire [`XLEN-1:0] wdata_i
);

    integer i;
    (* ram_style = "block" *) reg [`XLEN-1:0] ram_a[0:511];
    (* ram_style = "block" *) reg [`XLEN-1:0] ram_b[0:511];
    initial begin
        for (i = 0; i < 512; i = i + 1) begin
            ram_a[i] = {`XLEN{1'b0}};
            ram_b[i] = {`XLEN{1'b0}};
        end
    end

    reg [`XLEN-1:0] r_xrs1 = {`XLEN{1'b0}};
    reg [`XLEN-1:0] r_xrs2 = {`XLEN{1'b0}};

    always @(posedge clk_i) begin
        if (we_i) begin
            ram_a[rd_i] <= wdata_i;
            ram_b[rd_i] <= wdata_i;
        end
        r_xrs1 <= ram_a[rs1_i];
        r_xrs2 <= ram_b[rs2_i];
    end

    assign xrs1_o = r_xrs1;
    assign xrs2_o = r_xrs2;
endmodule

/******************************************************************************************/
module alu (
    input  wire [`ALU_CTRL_WIDTH-1:0] alu_ctrl_i,
    input  wire [          `XLEN-1:0] src1_i,
    input  wire [          `XLEN-1:0] src2_i,
    input  wire [          `XLEN-1:0] j_pc4_i,
    output wire [          `XLEN-1:0] rslt_o
);

    wire w_signed = alu_ctrl_i[`ALU_CTRL_IS_SIGNED];
    wire w_neg    = alu_ctrl_i[`ALU_CTRL_IS_NEG];
    wire w_less   = alu_ctrl_i[`ALU_CTRL_IS_LESS];
    wire w_is_w   = alu_ctrl_i[`ALU_CTRL_IS_W];

    wire [`XLEN+1:0] adder_src1   = {w_signed && src1_i[`XLEN-1], src1_i, 1'b1};
    wire [`XLEN+1:0] adder_src2   = {w_signed && src2_i[`XLEN-1], src2_i, 1'b0} ^ {(`XLEN+2){w_neg}};
    wire [`XLEN+1:0] adder_rslt_t = adder_src1 + adder_src2;
    wire             less_rslt    = w_less && adder_rslt_t[`XLEN+1];
    wire [`XLEN-1:0] adder_rslt   = alu_ctrl_i[`ALU_CTRL_IS_ADD] ? adder_rslt_t[`XLEN:1] : 0;

    // w-type instructions
    wire        [31:0] src1_32 = src1_i[31:0];
    wire         [4:0] shamt_32 = src2_i[4:0];
    wire        [31:0] left_shift_32 = src1_32 << shamt_32;
    wire signed [32:0] right_shifter_src1_32 = {w_signed && src1_32[31], src1_32};
    wire        [32:0] arith_shift_32_tmp = right_shifter_src1_32 >>> shamt_32;
    wire        [31:0] right_shift_32 = arith_shift_32_tmp[31:0];

    wire signed [              `XLEN:0] right_shifter_src1;
    wire        [$clog2(`XLEN)-1:0] shamt = src2_i[$clog2(`XLEN)-1:0];
    wire        [              `XLEN:0] arith_shift_tmp;
    assign right_shifter_src1 = {w_signed && src1_i[`XLEN-1], src1_i};
    assign arith_shift_tmp = right_shifter_src1 >>> shamt;

    wire [`XLEN-1:0] left_shifter_rslt =
        alu_ctrl_i[`ALU_CTRL_IS_SHIFT_LEFT] ? (w_is_w ? {32'b0, left_shift_32} : src1_i << shamt) : 0;
    wire [`XLEN-1:0] right_shifter_rslt =
        alu_ctrl_i[`ALU_CTRL_IS_SHIFT_RIGHT] ?
        (w_is_w ? {32'b0, right_shift_32} : arith_shift_tmp[`XLEN-1:0]) : 0;

    wire [`XLEN-1:0] bitwise_rslt =
        (alu_ctrl_i[`ALU_CTRL_IS_XOR_OR] ? src1_i ^ src2_i : 0) |
        (alu_ctrl_i[`ALU_CTRL_IS_OR_AND] ? src1_i & src2_i : 0);
    wire [`XLEN-1:0] lui_rslt = alu_ctrl_i[`ALU_CTRL_IS_SRC2] ? src2_i : 0;

    wire [`XLEN-1:0] rslt_t = less_rslt | adder_rslt | left_shifter_rslt | right_shifter_rslt |
                              bitwise_rslt | lui_rslt | j_pc4_i;
    wire [`XLEN-1:0] w_rslt = ({`XLEN{rslt_t[31]}} << 32) | rslt_t[31:0];

    assign rslt_o = w_is_w ? w_rslt : rslt_t;
endmodule

/******************************************************************************************/
module bru (
    input  wire [`BRU_CTRL_WIDTH-1:0] bru_ctrl_i,
    input  wire [          `XLEN-1:0] src1_i,
    input  wire [          `XLEN-1:0] src2_i,
    input  wire [          `XLEN-1:0] pc_i,
    input  wire [          `XLEN-1:0] imm_i,
    input  wire [          `XLEN-1:0] npc_i,
    input  wire                       br_pred_tkn_i,
    output wire                       is_ctrl_tsfr_o,
    output wire                       br_tkn_o,
    output wire                       br_misp_rslt1_o,
    output wire                       br_misp_rslt2_o,
    output wire [          `XLEN-1:0] br_tkn_pc_o
);

    wire signed [`XLEN:0] sext_src1 = {bru_ctrl_i[`BRU_CTRL_IS_SIGNED] && src1_i[`XLEN-1], src1_i};
    wire signed [`XLEN:0] sext_src2 = {bru_ctrl_i[`BRU_CTRL_IS_SIGNED] && src2_i[`XLEN-1], src2_i};

    wire               w_eq = (src1_i == src2_i);  // equal
    wire               w_lt = (sext_src1 < sext_src2);  // less than

    assign br_tkn_o = bru_ctrl_i[`BRU_CTRL_IS_JAL_JALR] |
                     (bru_ctrl_i[`BRU_CTRL_IS_BEQ] &  w_eq) |
                     (bru_ctrl_i[`BRU_CTRL_IS_BNE] & !w_eq) |
                     (bru_ctrl_i[`BRU_CTRL_IS_BLT] &  w_lt) |
                     (bru_ctrl_i[`BRU_CTRL_IS_BGE] & !w_lt);

    wire [`XLEN-1:0] br_tkn_pc_t;
    assign br_tkn_pc_t     = ((bru_ctrl_i[`BRU_CTRL_IS_JALR]) ? src1_i : pc_i) + imm_i;
    assign br_tkn_pc_o     = {br_tkn_pc_t[`XLEN-1:1], 1'b0};

    assign is_ctrl_tsfr_o  = (bru_ctrl_i[`BRU_CTRL_IS_CTRL_TSFR] || br_pred_tkn_i);

    assign br_misp_rslt1_o = (npc_i != br_tkn_pc_o);
    assign br_misp_rslt2_o = (npc_i != (pc_i + 'h4));
endmodule

module divider (
    input  wire                       clk_i,
    input  wire                       rst_i,
    input  wire                       stall_i,
    input  wire                       valid_i,
    input  wire [`DIV_CTRL_WIDTH-1:0] div_ctrl_i,
    input  wire [          `XLEN-1:0] src1_i,
    input  wire [          `XLEN-1:0] src2_i,
    output wire                       stall_o,
    output wire [`XLEN-1:0] rslt_o
);

    localparam DIV_IDLE  = 2'd0;
    localparam DIV_CHECK = 2'd1;
    localparam DIV_EXEC  = 2'd2;
    localparam DIV_RET   = 2'd3;

    reg [1:0] state = DIV_IDLE;
    assign stall_o = (w_state != DIV_IDLE);

    reg        is_dividend_neg;
    reg        is_divisor_neg;
    reg [`XLEN-1:0] remainder;
    reg [`XLEN-1:0] divisor;
    reg [`XLEN-1:0] quotient;
    reg        is_div_rslt_neg;
    reg        is_rem_rslt_neg;
    reg        is_rem;
    reg        is_w;
    reg [$clog2(`XLEN)-1:0] cntr;

    wire [`XLEN-1:0] uintx_remainder = is_dividend_neg ? ~remainder + 1'b1 : remainder;
    wire [`XLEN-1:0] uintx_divisor   = is_divisor_neg ? ~divisor + 1'b1 : divisor;
    wire [  `XLEN:0] difference      = {remainder[`XLEN-2:0], quotient[`XLEN-1]} - divisor;
    wire             q               = !difference[`XLEN];

    wire [`XLEN-1:0] raw_rslt = is_rem ?
        (is_rem_rslt_neg ? ~remainder + 1'b1 : remainder) :
        (is_div_rslt_neg ? ~quotient + 1'b1 : quotient);
    wire [`XLEN-1:0] word_rslt = ({`XLEN{raw_rslt[31]}} << 32) | raw_rslt[31:0];
    assign rslt_o = (state != DIV_RET) ? 0 : (is_w ? word_rslt : raw_rslt);

    wire w_div    = div_ctrl_i[`DIV_CTRL_IS_DIV];
    wire w_signed = div_ctrl_i[`DIV_CTRL_IS_SIGNED];
    wire w_is_w   = div_ctrl_i[`DIV_CTRL_IS_W];
    wire [`XLEN-1:0] signed_src1_word = ({`XLEN{src1_i[31]}} << 32) | src1_i[31:0];
    wire [`XLEN-1:0] signed_src2_word = ({`XLEN{src2_i[31]}} << 32) | src2_i[31:0];
    wire [`XLEN-1:0] unsigned_src1_word = {32'd0, src1_i[31:0]};
    wire [`XLEN-1:0] unsigned_src2_word = {32'd0, src2_i[31:0]};
    wire [`XLEN-1:0] s1 = w_is_w ? (w_signed ? signed_src1_word : unsigned_src1_word) : src1_i;
    wire [`XLEN-1:0] s2 = w_is_w ? (w_signed ? signed_src2_word : unsigned_src2_word) : src2_i;

    wire [1:0] w_state = w_init ? DIV_CHECK :
                     (state == DIV_CHECK && divisor == 0) ? DIV_RET :
                     (state == DIV_CHECK && divisor != 0) ? DIV_EXEC :
                     (state == DIV_EXEC && cntr == 0) ? DIV_RET :
                     (state == DIV_EXEC && cntr != 0) ? DIV_EXEC : DIV_IDLE;

    wire w_init = (state == DIV_IDLE && valid_i && w_div);
    always @(posedge clk_i) if (!stall_i) begin
        if (rst_i) begin
            state <= DIV_IDLE;
        end else begin
            is_rem          <= w_init ? div_ctrl_i[`DIV_CTRL_IS_REM] : is_rem;
            is_w            <= w_init ? w_is_w : is_w;
            is_dividend_neg <= w_init ? w_signed && s1[`XLEN-1] : is_dividend_neg;
            is_divisor_neg  <= w_init ? w_signed && s2[`XLEN-1] : is_divisor_neg;
            is_div_rslt_neg <= w_init ? w_signed && (s1[`XLEN-1] ^ s2[`XLEN-1]) :
                               (state == DIV_CHECK && divisor == 0) ? 0 : is_div_rslt_neg;
            is_rem_rslt_neg <= w_init ? w_signed && s1[`XLEN-1] :
                               (state == DIV_CHECK && divisor == 0) ? 0 : is_rem_rslt_neg;

            divisor         <= w_init ? s2 :
                               (state == DIV_CHECK && divisor != 0) ? uintx_divisor : divisor;

            {remainder, quotient} <= w_init ? {s1, {`XLEN{1'b0}}} :
                (state == DIV_CHECK && divisor == 0) ? {remainder, {`XLEN{1'b1}}} :
                (state == DIV_CHECK && divisor != 0) ? {{`XLEN{1'b0}}, uintx_remainder} :
                (state == DIV_EXEC) ?
                    (q ? {difference[`XLEN-1:0], quotient[`XLEN-2:0], 1'b1} :
                         {remainder[`XLEN-2:0], quotient, 1'b0}) :
                {remainder, quotient};

            cntr <= (state == DIV_CHECK) ? `XLEN - 1 :
                    (state == DIV_EXEC) ? cntr - 1'b1 : cntr;
            state <= w_state;
        end
    end
endmodule
/******************************************************************************************/
module multiplier (
    input  wire        clk_i,
    input  wire        rst_i,
    input  wire        stall_i,
    input  wire        valid_i,
    input  wire [`MUL_CTRL_WIDTH-1:0] mul_ctrl_i,
    input  wire [`XLEN-1:0] src1_i,
    input  wire [`XLEN-1:0] src2_i,
    output wire        stall_o,
    output wire [`XLEN-1:0] rslt_o
);
`ifdef RV64
    localparam MUL_IDLE    = 3'd0;
    localparam MUL_PARTIAL = 3'd1;
    localparam MUL_PAIR    = 3'd2;
    localparam MUL_ROW     = 3'd3;
    localparam MUL_SUM     = 3'd4;
    localparam MUL_PRODUCT = 3'd5;
    localparam MUL_FORMAT  = 3'd6;
    localparam MUL_RET     = 3'd7;

    reg [2:0] state = MUL_IDLE;
    reg [63:0] multiplicand;
    reg [63:0] multiplier;
    reg [31:0] partial [0:15];
    reg [47:0] pair [0:7];
    reg [79:0] row [0:3];
    reg [95:0] sum [0:1];
    reg [127:0] product;
    reg [63:0] correction;
    reg [63:0] result;
    reg is_high;
    reg is_w;

    assign rslt_o = (state == MUL_RET) ? result : 0;

    wire w_mul         = mul_ctrl_i[`MUL_CTRL_IS_MUL];
    wire w_src1_signed = mul_ctrl_i[`MUL_CTRL_IS_SRC1_SIGNED];
    wire w_src2_signed = mul_ctrl_i[`MUL_CTRL_IS_SRC2_SIGNED];
    wire w_is_high     = mul_ctrl_i[`MUL_CTRL_IS_HIGH];
    wire w_is_w        = mul_ctrl_i[`MUL_CTRL_IS_W];
    wire [2:0] w_state = (state == MUL_IDLE && valid_i && w_mul) ? MUL_PARTIAL :
                         (state == MUL_PARTIAL) ? MUL_PAIR :
                         (state == MUL_PAIR) ? MUL_ROW :
                         (state == MUL_ROW) ? MUL_SUM :
                         (state == MUL_SUM) ? MUL_PRODUCT :
                         (state == MUL_PRODUCT) ? MUL_FORMAT :
                         (state == MUL_FORMAT) ? MUL_RET : MUL_IDLE;

    always @(posedge clk_i) begin
        if (rst_i) begin
            state <= MUL_IDLE;
        end else if (!stall_i) begin
            if (state == MUL_IDLE && valid_i && w_mul) begin
                multiplicand <= src1_i;
                multiplier <= src2_i;
                correction <= ((w_src1_signed && src1_i[63]) ? src2_i : 64'b0) +
                              ((w_src2_signed && src2_i[63]) ? src1_i : 64'b0);
                is_high <= w_is_high;
                is_w <= w_is_w;
            end

            if (state == MUL_PARTIAL) begin
                partial[ 0] <= multiplicand[15: 0] * multiplier[15: 0];
                partial[ 1] <= multiplicand[15: 0] * multiplier[31:16];
                partial[ 2] <= multiplicand[15: 0] * multiplier[47:32];
                partial[ 3] <= multiplicand[15: 0] * multiplier[63:48];
                partial[ 4] <= multiplicand[31:16] * multiplier[15: 0];
                partial[ 5] <= multiplicand[31:16] * multiplier[31:16];
                partial[ 6] <= multiplicand[31:16] * multiplier[47:32];
                partial[ 7] <= multiplicand[31:16] * multiplier[63:48];
                partial[ 8] <= multiplicand[47:32] * multiplier[15: 0];
                partial[ 9] <= multiplicand[47:32] * multiplier[31:16];
                partial[10] <= multiplicand[47:32] * multiplier[47:32];
                partial[11] <= multiplicand[47:32] * multiplier[63:48];
                partial[12] <= multiplicand[63:48] * multiplier[15: 0];
                partial[13] <= multiplicand[63:48] * multiplier[31:16];
                partial[14] <= multiplicand[63:48] * multiplier[47:32];
                partial[15] <= multiplicand[63:48] * multiplier[63:48];
            end

            if (state == MUL_PAIR) begin
                pair[0] <= {16'b0, partial[ 0]} + {partial[ 1], 16'b0};
                pair[1] <= {16'b0, partial[ 2]} + {partial[ 3], 16'b0};
                pair[2] <= {16'b0, partial[ 4]} + {partial[ 5], 16'b0};
                pair[3] <= {16'b0, partial[ 6]} + {partial[ 7], 16'b0};
                pair[4] <= {16'b0, partial[ 8]} + {partial[ 9], 16'b0};
                pair[5] <= {16'b0, partial[10]} + {partial[11], 16'b0};
                pair[6] <= {16'b0, partial[12]} + {partial[13], 16'b0};
                pair[7] <= {16'b0, partial[14]} + {partial[15], 16'b0};
            end

            if (state == MUL_ROW) begin
                row[0] <= {32'b0, pair[0]} + {pair[1], 32'b0};
                row[1] <= {32'b0, pair[2]} + {pair[3], 32'b0};
                row[2] <= {32'b0, pair[4]} + {pair[5], 32'b0};
                row[3] <= {32'b0, pair[6]} + {pair[7], 32'b0};
            end

            if (state == MUL_SUM) begin
                sum[0] <= {16'b0, row[0]} + {row[1], 16'b0};
                sum[1] <= {16'b0, row[2]} + {row[3], 16'b0};
            end

            if (state == MUL_PRODUCT)
                product <= {32'b0, sum[0]} + {sum[1], 32'b0};

            if (state == MUL_FORMAT) begin
                if (is_w)
                    result <= {{32{product[31]}}, product[31:0]};
                else if (is_high)
                    result <= product[127:64] - correction;
                else
                    result <= product[63:0];
            end

            state <= w_state;
        end
    end
    assign stall_o = (w_state != MUL_IDLE);
`else
    localparam MUL_IDLE = 2'd0;
    localparam MUL_EXEC = 2'd1;
    localparam MUL_RET  = 2'd2;

    reg               [           1:0] state = MUL_IDLE;
    reg signed        [       `XLEN:0] r_multiplicand;  // XLEN+1 bit
    reg signed        [       `XLEN:0] r_multiplier;  // XLEN+1 bit
    reg               [ 2 * `XLEN-1:0] product;  // 2*XLEN bit
    reg                                is_high;

    assign rslt_o = (state != MUL_RET) ? 0 :
                    is_high ? product[2 * `XLEN-1:`XLEN] : product[`XLEN-1:0];

    wire w_mul         = mul_ctrl_i[`MUL_CTRL_IS_MUL];
    wire w_src1_signed = mul_ctrl_i[`MUL_CTRL_IS_SRC1_SIGNED];
    wire w_src2_signed = mul_ctrl_i[`MUL_CTRL_IS_SRC2_SIGNED];
    wire w_is_high     = mul_ctrl_i[`MUL_CTRL_IS_HIGH];
    wire [1:0] w_state = (state == MUL_IDLE && valid_i && w_mul) ? MUL_EXEC :
                         (state == MUL_EXEC) ? MUL_RET : MUL_IDLE;

    always @(posedge clk_i) if (!stall_i) begin
        if (rst_i) begin
            state <= MUL_IDLE;
        end else begin
            if (state == MUL_IDLE) r_multiplicand <= {w_src1_signed && src1_i[`XLEN-1], src1_i};
            if (state == MUL_IDLE) r_multiplier <= {w_src2_signed && src2_i[`XLEN-1], src2_i};
            if (state == MUL_IDLE) is_high <= w_is_high;
            if (state == MUL_EXEC) product <= r_multiplicand * r_multiplier;
            state <= w_state;
        end
    end
    assign stall_o = (w_state != MUL_IDLE);
`endif
endmodule

/******************************************************************************************/
module store_unit (
    input  wire                        valid_i,
    input  wire [ `LSU_CTRL_WIDTH-1:0] lsu_ctrl_i,
    input  wire [           `XLEN-1:0] src1_i,
    input  wire [           `XLEN-1:0] src2_i,
    input  wire [           `XLEN-1:0] imm_i,
    output wire [           `XLEN-1:0] dbus_addr_o,
    output wire [  `DBUS_OFFSET_W-1:0] dbus_offset_o,
    output wire                        dbus_wvalid_o,
    output wire [           `XLEN-1:0] dbus_wdata_o,
    output wire [`DBUS_STRB_WIDTH-1:0] dbus_wstrb_o
);

    wire memory_access = lsu_ctrl_i[`LSU_CTRL_IS_STORE] || lsu_ctrl_i[`LSU_CTRL_IS_LOAD];
    assign dbus_addr_o = (valid_i && memory_access) ? src1_i + imm_i : 0;
    assign dbus_offset_o = dbus_addr_o[`DBUS_OFFSET_W-1:0];
    assign dbus_wvalid_o = valid_i && lsu_ctrl_i[`LSU_CTRL_IS_STORE];

    wire w_sb = lsu_ctrl_i[`LSU_CTRL_IS_BYTE];
    wire w_sh = lsu_ctrl_i[`LSU_CTRL_IS_HALFWORD];
    wire w_sw = lsu_ctrl_i[`LSU_CTRL_IS_WORD];
    wire w_sd = lsu_ctrl_i[`LSU_CTRL_IS_DOUBLEWORD];
    wire invalid_size = !(w_sb || w_sh || w_sw || w_sd);

    localparam [`XBYTES-1:0] BYTE_MASK = {`XBYTES{1'b1}} >> (`XBYTES - 1);
    localparam [`XBYTES-1:0] HALFWORD_MASK = {`XBYTES{1'b1}} >> (`XBYTES - 2);
    localparam [`XBYTES-1:0] WORD_MASK = {`XBYTES{1'b1}} >> (`XBYTES - 4);
    localparam [`XBYTES-1:0] DOUBLEWORD_MASK = {`XBYTES{1'b1}};

    wire [`XLEN-1:0] byte_data         = {`XBYTES{src2_i[7:0]}};
    wire [`XLEN-1:0] halfword_data     = {(`XBYTES / 2){src2_i[15:0]}};
    wire [`XLEN-1:0] word_data         = {(`XBYTES / 4){src2_i[31:0]}};
    wire [`XLEN-1:0] default_data      =
        w_sd ? src2_i : (`PROC_IS_RV64 && invalid_size) ? src2_i : {`XLEN{1'b0}};

    assign dbus_wdata_o = w_sb ? byte_data :
                          w_sh ? halfword_data :
                          w_sw ? word_data : default_data;

    wire [`XBYTES-1:0] mask = w_sb ? BYTE_MASK :
                              w_sh ? HALFWORD_MASK :
                              w_sw ? WORD_MASK :
                              w_sd ? DOUBLEWORD_MASK :
                              (`PROC_IS_RV64 && invalid_size) ? DOUBLEWORD_MASK : {`XBYTES{1'b0}};

    assign dbus_wstrb_o = mask << dbus_offset_o;
endmodule

/******************************************************************************************/
module load_unit (
    input  wire [`LSU_CTRL_WIDTH-1:0] lsu_ctrl_i,
    input  wire [`DBUS_OFFSET_W-1:0] dbus_offset_i,
    input  wire [`XLEN-1:0] dbus_rdata_i,
    output wire [`XLEN-1:0] rslt_o
);

    wire w_lb     = lsu_ctrl_i[`LSU_CTRL_IS_BYTE];
    wire w_lh     = lsu_ctrl_i[`LSU_CTRL_IS_HALFWORD];
    wire w_lw     = lsu_ctrl_i[`LSU_CTRL_IS_WORD];
    wire w_ld     = lsu_ctrl_i[`LSU_CTRL_IS_DOUBLEWORD];
    wire w_signed = lsu_ctrl_i[`LSU_CTRL_IS_SIGNED];
    wire w_load   = lsu_ctrl_i[`LSU_CTRL_IS_LOAD];
    wire invalid_size = !(w_lb || w_lh || w_lw || w_ld);

    wire [`XLEN-1:0] d_shifted     = dbus_rdata_i >> {dbus_offset_i, 3'b0};  // data
    wire      [ 7:0] byte_data     = d_shifted[7:0];
    wire      [15:0] halfword_data = d_shifted[15:0];
    wire      [31:0] word_data     = d_shifted[31:0];

    wire [`XLEN-1:0] byte_rslt     = ({`XLEN{w_signed && byte_data[7]}} << 8) | byte_data;
    wire [`XLEN-1:0] halfword_rslt = ({`XLEN{w_signed && halfword_data[15]}} << 16) | halfword_data;
    wire [`XLEN-1:0] word_rslt     = ({`XLEN{w_signed && word_data[31]}} << 32) | word_data;
    wire [`XLEN-1:0] default_rslt  =
        w_ld ? d_shifted : (`PROC_IS_RV64 && invalid_size) ? d_shifted : {`XLEN{1'b0}};

    assign rslt_o = !w_load ? 0 :
                    w_lb ? byte_rslt :
                    w_lh ? halfword_rslt :
                    w_lw ? word_rslt : default_rslt;
endmodule

/******************************************************************************************/
module imm_gen (
    input  wire [        31:0] ir_i,
    input  wire [`ITYPE_W-1:0] instr_type_i,
    output wire [   `XLEN-1:0] imm_o
);

    wire [31:0] ir = ir_i;
    wire        i_ = (instr_type_i == `I_TYPE);
    wire        s_ = (instr_type_i == `S_TYPE);
    wire        j_ = (instr_type_i == `J_TYPE);
    wire        b_ = (instr_type_i == `B_TYPE);
    wire        u_ = (instr_type_i == `U_TYPE);

    wire        imm0 = (i_) ? ir[20] : (s_) ? ir[7] : 0;
    wire [ 3:0] imm4_1 = (i_ | j_) ? ir[24:21] : (s_ | b_) ? ir[11:8] : 0;
    wire [ 5:0] imm10_5 = (i_ | s_ | b_ | j_) ? ir[30:25] : 0;
    wire        imm11 = (i_ | s_) ? ir[31] : (b_) ? ir[7] : (j_) ? ir[20] : 0;
    wire [ 7:0] imm19_12 = (i_ | s_ | b_) ? {8{ir[31]}} : (u_ | j_) ? ir[19:12] : 0;
    wire [10:0] imm30_20 = (i_ | s_ | b_ | j_) ? {11{ir[31]}} : (u_) ? ir[30:20] : 0;
    wire [31:0] imm32 = {ir[31], imm30_20, imm19_12, imm11, imm10_5, imm4_1, imm0};
    assign imm_o = ({`XLEN{imm32[31]}} << 32) | imm32;
endmodule

/******************************************************************************************/
module decoder (
    input  wire [                31:0] ir_i,
    output wire [`SRC2_CTRL_WIDTH-1:0] src2_ctrl_o,
    output wire [ `ALU_CTRL_WIDTH-1:0] alu_ctrl_o,
    output wire [ `BRU_CTRL_WIDTH-1:0] bru_ctrl_o,
    output wire [ `LSU_CTRL_WIDTH-1:0] lsu_ctrl_o,
    output wire [ `MUL_CTRL_WIDTH-1:0] mul_ctrl_o,
    output wire [ `DIV_CTRL_WIDTH-1:0] div_ctrl_o,
    output wire [ `CFU_CTRL_WIDTH-1:0] cfu_ctrl_o,
    output wire [                 2:0] csr_ctrl_o,
    output wire                        sel_mstatus_o,
    output wire                        sel_mie_o,
    output wire                        sel_mtvec_o,
    output wire                        sel_mscratch_o,
    output wire                        sel_mepc_o,
    output wire                        sel_mcause_o,
    output wire                        sel_mset_o,
    output wire                        is_mret_o,
    output wire                        is_ecall_o
);

    wire [31:0] ir = ir_i;
    wire [ 6:0] opcode = ir[6:0];
    wire [ 4:0] op = ir[6:2];
    wire [ 2:0] f3 = ir[14:12];
    wire [ 6:0] f7 = ir[31:25];
    assign cfu_ctrl_o = (op == 5'b00010) ? {f7, f3, 1'b1} : 0;

    wire is_csr = (opcode == 7'b1110011) && (f3 != 3'b000) && (f3 != 3'b100);
    assign csr_ctrl_o = is_csr ? f3 : 3'b000;
    assign sel_mstatus_o = is_csr && (ir[31:20] == 12'h300);
    assign sel_mie_o = is_csr && (ir[31:20] == 12'h304);
    assign sel_mtvec_o = is_csr && (ir[31:20] == 12'h305);
    assign sel_mscratch_o = is_csr && (ir[31:20] == 12'h340);
    assign sel_mepc_o = is_csr && (ir[31:20] == 12'h341);
    assign sel_mcause_o = is_csr && (ir[31:20] == 12'h342);
    assign sel_mset_o = is_csr && (ir[31:20] == 12'h7c0);
    assign is_mret_o = (ir == 32'h30200073);
    assign is_ecall_o = (ir == 32'h00000073);

    wire src2_c0 = (op == 5'b00101);  // AUIPC
    wire src2_c1 = (op == 5'b01101) | (op == 5'b00100) | (`PROC_IS_RV64 && op == 5'b00110);  // LUI, OP-IMM, OP-IMM-32
    assign src2_ctrl_o = {src2_c1, src2_c0};

    wire bru_c0 = (op == 5'b11011) || (op == 5'b11001) || (op == 5'b11000);  // IS_CTRL_TSFR
    wire bru_c1 = (op == 5'b11000) && (f3 == 4 || f3 == 5);  // IS_SIGNED
    wire bru_c2 = (op == 5'b11000) && (f3 == 0);  // IS_BEQ
    wire bru_c3 = (op == 5'b11000) && (f3 == 1);  // IS_BNE
    wire bru_c4 = (op == 5'b11000) && (f3 == 4 || f3 == 6);  // IS_BLT
    wire bru_c5 = (op == 5'b11000) && (f3 == 5 || f3 == 7);  // IS_BGE
    wire bru_c6 = (op == 5'b11001);  // IS_JALR
    wire bru_c7 = (op == 5'b11011) || (op == 5'b11001);  // IS_JAL_JALR
    assign bru_ctrl_o = {bru_c7, bru_c6, bru_c5, bru_c4, bru_c3, bru_c2, bru_c1, bru_c0};

    wire lsu_c0 = (op == 0);  // IS_LOAD
    wire lsu_c1 = (op == 8);  // IS_STORE
    wire lsu_c2 = (op == 0 && (f3 == 0 || f3 == 1 || f3 == 2));  // IS_SIGNED
    wire lsu_c3 = (op == 0 && (f3 == 0 || f3 == 4)) || (op == 8 && (f3 == 0));  // BYTE
    wire lsu_c4 = (op == 0 && (f3 == 1 || f3 == 5)) || (op == 8 && (f3 == 1));  // HALFWORD
    wire lsu_c5 = (op == 0 && f3 == 2) || (op == 8 && f3 == 2) || (op == 0 && `PROC_IS_RV64 && f3 == 6);  // WORD
    wire lsu_c6 = `PROC_IS_RV64 && ((op == 0 && f3 == 3) || (op == 8 && f3 == 3));  // DOUBLEWORD
    assign lsu_ctrl_o = {lsu_c6, lsu_c5, lsu_c4, lsu_c3, lsu_c2, lsu_c1, lsu_c0};

    wire mul_c0_base = (op == 12) && (f7 == 1) &&
                       (f3 == 0 || f3 == 1 || f3 == 2 || f3 == 3);  // IS_MUL
    wire mul_c0 = mul_c0_base ||
                  (`PROC_IS_RV64 && (op == 14) && (f7 == 1) && (f3 == 0));  // IS_MUL
    wire mul_c1 = (op == 12) && (f7 == 1) && (f3 == 1 || f3 == 2);  // IS_SRC1_SIGNED
    wire mul_c2 = (op == 12) && (f7 == 1) && (f3 == 1);  // IS_SRC2_SIGNED
    wire mul_c3 = (op == 12) && (f7 == 1) && (f3 == 1 || f3 == 2 || f3 == 3);  // IS_HIGH
    wire mul_c4 = `PROC_IS_RV64 && (op == 14) && (f7 == 1) && (f3 == 0);  // IS_W
    assign mul_ctrl_o = {mul_c4, mul_c3, mul_c2, mul_c1, mul_c0};

    wire is_div_op = (op == 12) || (`PROC_IS_RV64 && op == 14);
    wire div_c0_base = (f7 == 1) && (f3 == 4 || f3 == 5 || f3 == 6 || f3 == 7);
    wire div_c0 = is_div_op && div_c0_base;  // IS_DIV
    wire div_c1_base = (f7 == 1) && (f3 == 4 || f3 == 6);  // IS_SIGNED
    wire div_c1 = is_div_op && div_c1_base;  // IS_SIGNED
    wire div_c2_base = (f7 == 1) && (f3 == 6 || f3 == 7);
    wire div_c2 = is_div_op && div_c2_base;  // IS_REM
    wire div_c3 = `PROC_IS_RV64 && (op == 14) && (f7 == 1) &&
                   (f3 == 4 || f3 == 5 || f3 == 6 || f3 == 7);  // IS_W
    assign div_ctrl_o = {div_c3, div_c2, div_c1, div_c0};

    wire [9:0] f10 = {f7, f3};
    wire is_op_imm = (op == 5'b00100) ||
                     (`PROC_IS_RV64 && op == 5'b00110);  // OP-IMM, OP-IMM-32
    wire is_op = (op == 5'b01100) ||
                 (`PROC_IS_RV64 && op == 5'b01110);  // OP, OP-32
    wire is_srai_imm = (f3 == 5) &&
                       ((op == 5'b00100 && f7[6:1] == 6'b010000 &&
                         (`PROC_IS_RV64 || f7[0] == 1'b0)) ||
                        (`PROC_IS_RV64 && op == 5'b00110 && f7 == 7'b0100000));
    wire alu_c0 = (is_op_imm && f3 == 2) ||
                  is_srai_imm ||
                  (is_op && (f10 == 10'b10 || f10 == 10'b0100000101));  // IS_SIGNED
    wire alu_c1 = (is_op_imm && (f3 == 2 || f3 == 3)) ||
                  (is_op && (f10 == 10'b100000000 || f10 == 10'b10 || f10 == 10'b11));  // IS_NEG
    wire alu_c2 = (is_op_imm && (f3 == 2 || f3 == 3)) ||
                  (is_op && (f10 == 10'b10 || f10 == 10'b11));  // IS_LESS
    wire alu_c3 = (op == 5'b00101) || (is_op_imm && f3 == 0) ||
                  (is_op && (f10 == 10'b0 || f10 == 10'b100000000));  // IS_ADD
    wire alu_c4 = (is_op_imm && f3 == 1 && f7[6:1] == 6'b0) ||
                  (is_op && f10 == 1);  // IS_SHIFT_LEFT
    wire alu_c5 = (is_op_imm && f3 == 5 &&
                   (f7[6:1] == 6'b0 || f7[6:1] == 6'b010000)) ||
                  (is_op && (f10 == 10'b101 || f10 == 10'b0100000101));  // IS_SHIFT_RIGHT
    wire alu_c6 = (is_op_imm && (f3 == 4 || f3 == 6)) ||
                  (is_op && (f10 == 4 || f10 == 6));  //IS_XOR_OR
    wire alu_c7 = (is_op_imm && (f3 == 6 || f3 == 7)) ||
                  (is_op && (f10 == 6 || f10 == 7));  //IS_OR_AND
    wire alu_c8 = (op == 5'b01101);  // IS_SRC2
    wire alu_c9 = `PROC_IS_RV64 && (op == 5'b00110 || op == 5'b01110);  // IS_W
    assign alu_ctrl_o = {
        alu_c9, alu_c8, alu_c7, alu_c6, alu_c5, alu_c4, alu_c3, alu_c2, alu_c1, alu_c0
    };
endmodule

/******************************************************************************************/
module csr_file (
    input  wire             clk_i,
    input  wire             rst_i,

    input  wire             rsel_mstatus_i,
    input  wire             rsel_mie_i,
    input  wire             rsel_mtvec_i,
    input  wire             rsel_mscratch_i,
    input  wire             rsel_mepc_i,
    input  wire             rsel_mcause_i,
    input  wire             rsel_mset_i,
    output wire [`XLEN-1:0] rdata_o,
    output wire [`XLEN-1:0] mepc_o,
    output wire [`XLEN-1:0] mtvec_o,
    output wire             timer_irq_enabled_o,
    output wire [      3:0] cur_set_o,

    input  wire             we_i,
    input  wire             wsel_mstatus_i,
    input  wire             wsel_mie_i,
    input  wire             wsel_mtvec_i,
    input  wire             wsel_mscratch_i,
    input  wire             wsel_mepc_i,
    input  wire             wsel_mcause_i,
    input  wire             wsel_mset_i,
    input  wire [`XLEN-1:0] wdata_i,
    input  wire             mret_i,
    input  wire             trap_i,
    input  wire [`XLEN-1:0] trap_pc_i,
    input  wire [`XLEN-1:0] trap_cause_i
);

    localparam [1:0] PRIV_M = 2'b11;
    reg [`XLEN-1:0] mstatus;
    reg [`XLEN-1:0] mie;
    reg [`XLEN-1:0] mtvec;
    reg [`XLEN-1:0] mscratch;
    reg [`XLEN-1:0] mepc;
    reg [`XLEN-1:0] mcause;
    reg [      3:0] cur_set;
    reg [      3:0] next_set;

    assign mepc_o = mepc;
    assign mtvec_o = mtvec;
    assign timer_irq_enabled_o = mstatus[3] && mie[7];
    assign cur_set_o = cur_set;

    assign rdata_o = ({`XLEN{rsel_mstatus_i}} & mstatus) |
                     ({`XLEN{rsel_mie_i}} & mie) |
                     ({`XLEN{rsel_mtvec_i}} & mtvec) |
                     ({`XLEN{rsel_mscratch_i}} & mscratch) |
                     ({`XLEN{rsel_mepc_i}} & mepc) |
                     ({`XLEN{rsel_mcause_i}} & mcause) |
                     ({`XLEN{rsel_mset_i}} & {{(`XLEN-8){1'b0}}, cur_set, next_set});

    always @(posedge clk_i) begin
        if (rst_i) begin
            mstatus  <= {{(`XLEN-13){1'b0}}, PRIV_M, 11'b0};
            mie      <= {`XLEN{1'b0}};
            mtvec    <= {`XLEN{1'b0}};
            mscratch <= {`XLEN{1'b0}};
            mepc     <= {`XLEN{1'b0}};
            mcause   <= {`XLEN{1'b0}};
            cur_set  <= 4'd0;
            next_set <= 4'd0;
        end else if (trap_i) begin
            mepc           <= {trap_pc_i[`XLEN-1:2], 2'b00};
            mcause         <= trap_cause_i;
            mstatus[7]     <= mstatus[3];
            mstatus[3]     <= 1'b0;
            mstatus[12:11] <= PRIV_M;
            cur_set        <= 4'd0;
        end else if (mret_i) begin
            mstatus[3]     <= mstatus[7];
            mstatus[7]     <= 1'b1;
            mstatus[12:11] <= PRIV_M;
            cur_set        <= next_set;
        end else if (we_i) begin
            if (wsel_mstatus_i) begin
                mstatus[`XLEN-1:13] <= wdata_i[`XLEN-1:13];
                mstatus[10:0]       <= wdata_i[10:0];
                mstatus[12:11]      <= PRIV_M;
            end
            if (wsel_mie_i)    mie      <= wdata_i;
            if (wsel_mtvec_i)    mtvec    <= {wdata_i[`XLEN-1:2], 2'b00};
            if (wsel_mscratch_i) mscratch <= wdata_i;
            if (wsel_mepc_i)     mepc     <= {wdata_i[`XLEN-1:2], 2'b00};
            if (wsel_mcause_i) mcause   <= wdata_i;
            if (wsel_mset_i)   next_set <= wdata_i[3:0];
        end
    end

endmodule

`undef PROC_IS_RV64
/******************************************************************************************/

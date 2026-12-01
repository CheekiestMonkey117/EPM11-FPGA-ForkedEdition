`timescale 1ns/1ps

// Work in progress.
// My general structure:
// - Inputs/outputs, and Internal signals. (I need to work on naming conventions, and remove redundancies)
// - Synchronisers for the M_request.
// - STAGE 1: Handshake
// - STAGE 2 (and 3): Data bus, I made two FSMs, one for the posedge and another for the negedge. This gives us the DDR speed, and also I found
// makes it much easier to read each step of the protocol.
// - STAGE 4: fetch read data. When a read is issued, we need to wait for the slave to fetch the data. I still need to finish this.

module busv2 (
    input   logic           s_clk,
    input   logic           s_valid,
    input   logic           m_clk,

    inout   wire            ms_io,
    inout   wire    [15:0]  ms_data,

    output  logic   [31:0]  m_axi_awaddr,
    output  logic   [2:0]   m_axi_awprot,
    output  logic           m_axi_awvalid = 1'b0,
    input   logic           m_axi_awready,
    output  logic   [31:0]  m_axi_wdata,
    output  logic   [3:0]   m_axi_wstrb,
    output  logic           m_axi_wvalid = 1'b0,
    input   logic           m_axi_wready,
    input   logic   [1:0]   m_axi_bresp,
    input   logic           m_axi_bvalid,
    output  logic           m_axi_bready,
    output  logic   [31:0]  m_axi_araddr,
    output  logic   [2:0]   m_axi_arprot,
    output  logic           m_axi_arvalid = 1'b0,
    input   logic           m_axi_arready,
    input   logic   [31:0]  m_axi_rdata,
    input   logic   [1:0]   m_axi_rresp,
    input   logic           m_axi_rvalid,
    output  logic           m_axi_rready

);




// -----------------------------------------------------------------------
// internal signals (Apologies for the current mess)
// -----------------------------------------------------------------------
logic i_ack       = 1'b0;    // value the slave drives onto ms_io
logic i_bus_drive = 1'b0; // slave cannot write to ms_data initially.
logic [15:0] i_rx_crc = '0;
logic [3:0][15:0] i_rx_word = '0;
logic [3:0] i_crc_pass = 4'b0000;
wire [15:0] i_rx_status = {{2{i_crc_pass[3], ~i_crc_pass[3]}}, {2{i_crc_pass[2], ~i_crc_pass[2]}}, {2{i_crc_pass[1], ~i_crc_pass[1]}}, {2{i_crc_pass[0], ~i_crc_pass[0]}}};
logic [15:0] i_bus_out_rise = 16'h0000, i_bus_out_fall = 16'h0000;
wire i_crc_ok;
logic i_wr_transaction = 1'b1;
logic [2:0] i_rise_beat = 3'd0; // number of m_clk rising edges seen since i_data_phase went high
logic i_fall_tg = 1'b0;
wire [3:0] i_next_tick = {i_rise_beat, ~(i_rise_beat[0] ^ i_fall_tg)};
wire i_m_clk, i_wr_req;
logic i_m_clk_d1 = 1'b0, i_done_d1 = 1'b0, i_wr_req_d1 = 1'b0, i_axi_wr_busy = 1'b0;
logic [5:0] i_timeout_cnt = 6'd0;
logic [1:0] i_bus_state = 2'b00;
wire  i_ack_drive = i_bus_state[0], i_data_phase = i_bus_state[1];
logic i_done_async = 1'b0;
wire i_done;





// --------------------------------------------
// State/Case Names
// --------------------------------------------

localparam logic [1:0] IDLE_ST = 2'b00, HANDSHAKE_ST = 2'b01, DATA_ST = 2'b10;
localparam logic [4:0] T1_ADDR_HI_ST      = 5'b0001?, T2_ADDR_HI_CRC_ST    = 5'b0010?, T3_ADDR_LO_ST      = 5'b0011?, T4_ADDR_LO_CRC_ST     = 5'b0100?,
                       T5_WR_DATA_HI_ST   = 5'b01011, T6_WR_DATA_HI_CRC_ST = 5'b01101, T7_WR_DATA_LO_ST   = 5'b01111, T8_WR_DATA_LO_CRC_ST  = 5'b10001,
                       T9_WR_CHECK_ST     = 5'b10011, T10_WR_TAKE_BUS_ST   = 5'b10101, T11_WR_STATUS_ST   = 5'b10111,
                       T5_RD_FETCH_ST     = 5'b01010, T6_RD_TAKE_BUS_ST    = 5'b01100, T7_RD_SEND_HI_ST   = 5'b01110, T8_RD_SEND_HI_CRC_ST  = 5'b10000,
                       T9_RD_SEND_LO_ST   = 5'b10010, T10_RD_SEND_LO_CRC_ST = 5'b10100, T11_RD_STATUS_ST  = 5'b10110, T12_END_ST            = 5'b1100?;
localparam logic [1:0] FETCH_IDLE_ST = 2'b00, FETCH_ADDR_ST = 2'b01, FETCH_DATA_ST = 2'b11, FETCH_READY_ST = 2'b10;





// Status Register Setup: 8 x 32-bit registers, held in status_registers.sv (instantiated below)
// Addresses 0 .. 7 map to registers 0..7 (one address per register).
localparam int          STATUS_COUNT = 8;
wire  [31:0] i_status_value;      // value of the addressed status register

// Read path
// i_tx_word_hi/i_tx_word_lo are loaded in the s_clk domain *before* i_rd_ready goes high,
// and the master doesn't clock tick 7 until it sees ready, so they are stable
// by the time the m_clk blocks send them.
logic [15:0] i_tx_word_hi = 16'h0000; // first word the slave sends back (high half of the 32-bit value)
logic [15:0] i_tx_word_lo = 16'h0000; // second word the slave sends back (low half)
wire  [15:0] i_tx_crc;               // CRC of i_tx_word_hi (tick 8) or i_tx_word_lo (tick 10), driven by crc_encoder_inst

logic i_rd_req_async = 1'b0;          // m_clk domain: master asked for a read, address is in {i_rx_word[0], i_rx_word[1]}
wire  i_rd_req;            // i_rd_req_async synchronised into s_clk

// Write path
// After tick 7 of a write: {i_rx_word[0], i_rx_word[1]} = address, {i_rx_word[2], i_rx_word[3]} = data. They aren't reset, so they
// hold until the next transaction overwrites them from tick 1.
logic i_wr_req_async = 1'b0;         // m_clk domain: set at tick 11, cleared at the next handshake
assign m_axi_awaddr = {i_rx_word[0], i_rx_word[1]};
assign m_axi_wdata  = {i_rx_word[2], i_rx_word[3]};
assign {m_axi_awprot, m_axi_arprot, m_axi_wstrb, m_axi_bready, m_axi_rready} = {3'b000, 3'b000, 4'b1111, 1'b1, 1'b1};

// Read fetch FSM state (s_clk domain):
//   FETCH_IDLE_ST  = idle, waiting for a read request
//   FETCH_ADDR_ST  = fetch, waiting for the AXI read (arready, then rvalid in FETCH_DATA_ST)
//   FETCH_READY_ST = ready, data loaded, i_rd_ready is high
logic [1:0] i_fetch_state = FETCH_IDLE_ST, i_rd_resp = 2'b00, i_wr_resp = 2'b00;
wire  i_rd_ready = (i_fetch_state == FETCH_READY_ST);        // s_clk domain: i_tx_word_hi/i_tx_word_lo are loaded and ready to send; driven onto ms_io during a read

// Address decode: {i_rx_word[0], i_rx_word[1]} holds {first address word, second address word} from tick 3 on
wire [31:0] i_rd_addr       = {i_rx_word[0], i_rx_word[1]};
wire        i_is_status     = (i_rd_addr < STATUS_COUNT);

// Status registers: read combinationally, so a status read is ready without delay
status_registers status_registers_inst(.addr(i_rd_addr[2:0]), .rdata(i_status_value));

assign m_axi_araddr = i_rd_addr;

// synchronisers
dff_synchroniser m_clk_sync_inst(.clk(s_clk), .srst(1'b0), .async(m_clk), .sync(i_m_clk));
dff_synchroniser rd_req_sync_inst(.clk(s_clk), .srst(1'b0), .async(i_rd_req_async), .sync(i_rd_req));
dff_synchroniser wr_req_sync_inst(.clk(s_clk), .srst(1'b0), .async(i_wr_req_async), .sync(i_wr_req));
dff_synchroniser done_sync_inst(.clk(s_clk), .srst(1'b0), .async(i_done_async), .sync(i_done));

// ------------------------------------------------------------------------------------------------------------------
// STAGE 1: Handshake
// ------------------------------------------------------------------------------------------------------------------


// During a read's data phase (from tick 6, once the slave takes ms_io) the line carries
// i_rd_ready, so the master knows when it can clock tick 7. Otherwise it carries i_ack.
assign ms_io = i_ack_drive ? i_ack : (i_bus_drive && i_data_phase && !i_wr_transaction) ? i_rd_ready : 1'bz;

always_ff @(posedge s_clk) begin
    i_m_clk_d1  <= i_m_clk;
    i_done_d1     <= i_done;
    i_wr_req_d1   <= i_wr_req;
    i_timeout_cnt <= ((i_bus_state == IDLE_ST) || (i_m_clk != i_m_clk_d1) || (i_rd_req && !i_rd_ready)) ? 6'd0 : i_timeout_cnt + 1;
    case (i_bus_state)
    IDLE_ST      : if (i_m_clk) begin i_ack <= s_valid && !i_axi_wr_busy; i_bus_state <= HANDSHAKE_ST; end
    HANDSHAKE_ST : if (!i_m_clk) i_bus_state <= i_ack ? DATA_ST : IDLE_ST;
    DATA_ST      : if (i_done != i_done_d1) i_bus_state <= IDLE_ST;
    endcase
    if (&i_timeout_cnt) i_bus_state <= IDLE_ST;
    if (i_wr_req && !i_wr_req_d1) begin m_axi_awvalid <= 1'b1; m_axi_wvalid <= 1'b1; i_axi_wr_busy <= 1'b1; end
    if (m_axi_awvalid && m_axi_awready) m_axi_awvalid <= 1'b0;
    if (m_axi_wvalid && m_axi_wready) m_axi_wvalid <= 1'b0;
    if (m_axi_bvalid) begin i_axi_wr_busy <= 1'b0; i_wr_resp <= m_axi_bresp; end
end

// ------------------------------------------------------------------------------------------------------------------
// STAGE 2 (and 3): Data bus
// ------------------------------------------------------------------------------------------------------------------

assign ms_data = (i_bus_drive && i_data_phase) ? (m_clk ? i_bus_out_rise : i_bus_out_fall) : 16'bz;

// In the background we have the CRC decoder and encoder working their magic:
crc_decoder crc_decoder_inst(.data(i_rx_word[i_rise_beat[1:0] - 2'd1]), .crc(i_rx_crc), .correct(i_crc_ok));
crc_encoder crc_encoder_inst(.data(i_rise_beat[0] ? i_tx_word_lo : i_tx_word_hi), .crc(i_tx_crc));


logic i_rx_load, i_crc_check, i_dir_sample, i_out_rise_en, i_wr_req_set, i_rd_req_set;
logic i_rx_crc_load, i_bus_drive_on, i_out_fall_en, i_xfer_end;
logic [15:0] i_out_rise_val;

always_comb begin
    {i_rx_load, i_crc_check, i_dir_sample, i_out_rise_en, i_wr_req_set, i_rd_req_set} = '0;
    {i_rx_crc_load, i_bus_drive_on, i_out_fall_en, i_xfer_end} = '0;
    i_out_rise_val = i_rx_status;

    casez ({i_next_tick, i_wr_transaction})
    T1_ADDR_HI_ST         : i_rx_load = 1'b1;                                                      // tick 1
    T2_ADDR_HI_CRC_ST     : i_rx_crc_load = 1'b1;                                                  // tick 2
    T3_ADDR_LO_ST         : begin i_rx_load = 1'b1; i_crc_check = 1'b1; i_dir_sample = 1'b1; end   // tick 3
    T4_ADDR_LO_CRC_ST     : i_rx_crc_load = 1'b1;                                                  // tick 4
    // Write Cases
    T5_WR_DATA_HI_ST      : begin i_rx_load = 1'b1; i_crc_check = 1'b1; end                        // tick 5
    T6_WR_DATA_HI_CRC_ST  : i_rx_crc_load = 1'b1;                                                  // tick 6
    T7_WR_DATA_LO_ST      : begin i_rx_load = 1'b1; i_crc_check = 1'b1; end                        // tick 7
    T8_WR_DATA_LO_CRC_ST  : i_rx_crc_load = 1'b1;                                                  // tick 8
    T9_WR_CHECK_ST        : i_crc_check = 1'b1;                                                    // tick 9
    T10_WR_TAKE_BUS_ST    : i_bus_drive_on = 1'b1;                                                 // tick 10, hand over control to slave
    T11_WR_STATUS_ST      : begin i_out_rise_en = 1'b1; i_wr_req_set = 1'b1; end                   // tick 11, flag the write for the AXI write (as i_wr_req on s_clk), only if all 4 CRCs passed
    // Read Cases
    T5_RD_FETCH_ST        : begin i_crc_check = 1'b1; i_rd_req_set = 1'b1; end                     // tick 5, master lets go of ms_data and ms_io; address is in {i_rx_word[0], i_rx_word[1]}, start the fetch.
    T6_RD_TAKE_BUS_ST     : i_bus_drive_on = 1'b1;                                                 // tick 6, Take control of ms_data and ms_io lines (ms_io now shows i_rd_ready)
    T7_RD_SEND_HI_ST      : begin i_out_rise_en = 1'b1; i_out_rise_val = i_tx_word_hi; end         // tick 7, This tick happens after the slave tells the master it is ready to send data.
    T8_RD_SEND_HI_CRC_ST  : i_out_fall_en = 1'b1;                                                  // tick 8, CRC of i_tx_word_hi
    T9_RD_SEND_LO_ST      : begin i_out_rise_en = 1'b1; i_out_rise_val = i_tx_word_lo; end         // tick 9
    T10_RD_SEND_LO_CRC_ST : i_out_fall_en = 1'b1;                                                  // tick 10, CRC of i_tx_word_lo
    T11_RD_STATUS_ST      : begin i_out_rise_en = 1'b1; i_out_rise_val = {4'd0, i_wr_resp, i_rd_resp, 8'h00} | (i_rx_status & 16'h00FF); end // tick 11, send over i_crc_ok bits
    T12_END_ST            : i_xfer_end = 1'b1;                                                     // tick 12, Reset
    default               : ; // hold everything
    endcase
end

// Posedge of M_clock: data words + CRC results
always_ff @(posedge m_clk) begin
    if (!i_data_phase) begin
        i_rise_beat    <= 3'd0;
        i_wr_req_async <= 1'b0;
        i_rd_req_async <= 1'b0;
    end else begin
        i_rise_beat <= i_rise_beat + 1;
        if (i_rx_load)     i_rx_word[i_rise_beat[1:0]] <= ms_data;
        if (i_crc_check)   i_crc_pass[i_rise_beat[1:0] - 2'd1] <= i_crc_ok;
        if (i_dir_sample)  i_wr_transaction <= ms_io;
        if (i_out_rise_en) i_bus_out_rise <= i_out_rise_val;
        if (i_wr_req_set)  i_wr_req_async <= &i_crc_pass;
        if (i_rd_req_set)  i_rd_req_async <= 1'b1;
    end
end

// Negedge of M_clock: CRCs
always_ff @(negedge m_clk) begin
    if (!i_data_phase) begin
        i_bus_drive <= 1'b0;
        i_fall_tg   <= 1'b0;
    end else begin
        i_fall_tg <= i_rise_beat[0];
        if (i_rx_crc_load)  i_rx_crc <= ms_data;
        if (i_bus_drive_on) i_bus_drive <= 1'b1;
        if (i_out_fall_en)  i_bus_out_fall <= i_tx_crc;
        if (i_xfer_end) begin i_bus_drive <= 1'b0; i_done_async <= ~i_done_async; end
    end
end

// ------------------------------------------------------------------------------------------------------------------
// STAGE 4: Fetch Read Data
// ------------------------------------------------------------------------------------------------------------------

// If we get a read request, then check if its a status register or external, Then fetch and hold until ready to send.
always_ff @(posedge s_clk) begin
    if (!i_rd_req) begin
        i_fetch_state <= FETCH_IDLE_ST;
    end else begin
        case (i_fetch_state)
        FETCH_IDLE_ST : begin
            if (i_is_status) begin
                // Address is a status register: load the value at that address into the i_tx_word's
                {i_tx_word_hi, i_tx_word_lo} <= i_status_value; i_rd_resp <= 2'b00;
                i_fetch_state <= FETCH_READY_ST;
            end else begin
                m_axi_arvalid <= 1'b1;
                i_fetch_state <= FETCH_ADDR_ST;
            end
        end
        FETCH_ADDR_ST : if (m_axi_arready) begin m_axi_arvalid <= 1'b0; i_fetch_state <= FETCH_DATA_ST; end
        FETCH_DATA_ST : begin
            // keep waiting... until the fetch data flag gets answered
            if (m_axi_rvalid) begin
                {i_tx_word_hi, i_tx_word_lo} <= m_axi_rdata;
                i_rd_resp     <= m_axi_rresp;
                i_fetch_state <= FETCH_READY_ST;
            end
        end
        FETCH_READY_ST : ; // hold until the transaction ends
        endcase
    end
end

endmodule

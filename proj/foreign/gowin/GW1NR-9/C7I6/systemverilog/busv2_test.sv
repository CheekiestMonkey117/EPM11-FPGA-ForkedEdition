module busv2_test
#(
    parameter int           REG_COUNT       = 16,
    parameter logic [31:0]  BASE_ADDR       = 32'h0000_0100,
    parameter int           PROBE_BUS_W     = 128,
    parameter int           PROBE_WATCH_W   = 128
)
(
    // -------------- clocking --------------

    input   logic                           clk,
    input   logic                           srst,


    // -------------- cpu bus (from busv2) --------------
    // NOTE: mock memory for testing busv2 from the
    // RP2350. REG_COUNT 32-bit registers, one word
    // every 4 bytes from BASE_ADDR:
    //
    //      BASE_ADDR + 0x00    register 0
    //      BASE_ADDR + 0x04    register 1
    //      ...
    //
    // Any other address reads cMISS_MARKER, and a
    // write to it is dropped (but still answered, so
    // the bus never hangs). s_wstrb = 0 is a read.

    input   logic   [31:0]                  s_addr,
    input   logic   [31:0]                  s_wdata,
    input   logic   [3:0]                   s_wstrb,
    output  logic   [31:0]                  s_rdata,
    input   logic                           s_valid,
    output  logic                           s_ready,


    // -------------- probes --------------
    // NOTE: probe_watch shows registers 0..3 live
    // over the EIO. probe_bus is the cpu bus, for
    // the ELA:
    //
    //      [0]         valid
    //      [1]         ready
    //      [2]         write       s_wstrb != 0
    //      [31:3]      reserved
    //      [63:32]     addr
    //      [95:64]     wdata
    //      [127:96]    rdata

    output  logic   [PROBE_WATCH_W-1:0]     probe_watch,
    output  logic   [PROBE_BUS_W-1:0]       probe_bus
);

    localparam logic [31:0] cMISS_MARKER = 32'hDEAD_BEEF;
    localparam int          cIDX_W       = (REG_COUNT > 1) ? $clog2(REG_COUNT) : 1;
    localparam int          cWATCH_REGS  = (REG_COUNT < PROBE_WATCH_W / 32) ? REG_COUNT : PROBE_WATCH_W / 32;


    // ----------------------------------------------
    //  Internal signals
    // ----------------------------------------------

    logic   [31:0]              i_regs [0:REG_COUNT-1];

    wire    [31:0]              i_offset = s_addr - BASE_ADDR;
    wire                        i_hit    = (i_offset < (REG_COUNT * 4)) && (s_addr[1:0] == 2'b00);
    wire    [cIDX_W-1:0]        i_index  = i_offset[cIDX_W+1:2];


    // ----------------------------------------------
    //  Implementation
    // ----------------------------------------------

    // NOTE: one request at a time. s_valid stays
    // high until s_ready, and s_ready is a one-clk
    // pulse the clk after the request arrives...

    always @(posedge clk) begin
        // defaults
        s_ready <= 1'b0;

        if (s_valid && !s_ready) begin
            s_ready <= 1'b1;

            if (|s_wstrb) begin
                if (i_hit) begin
                    for (int b = 0; b < 4; b++) begin
                        if (s_wstrb[b]) i_regs[i_index][8*b +: 8] <= s_wdata[8*b +: 8];
                    end
                end
            end else begin
                s_rdata <= i_hit ? i_regs[i_index] : cMISS_MARKER;
            end
        end

        // NOTE: handle reset here in order to
        // reduce control sets...
        if (srst == 1'b1) begin
            s_ready <= 1'b0;
            for (int r = 0; r < REG_COUNT; r++) begin
                i_regs[r] <= 32'h0000_0000;
            end
        end
    end


    // NOTE: Probe
    // assembly
    // ------------

    always_comb begin
        probe_watch = '0;
        for (int r = 0; r < cWATCH_REGS; r++) begin
            probe_watch[32*r +: 32] = i_regs[r];
        end
    end

    assign probe_bus = PROBE_BUS_W'({s_rdata, s_wdata, s_addr, 29'd0, |s_wstrb, s_ready, s_valid});

endmodule

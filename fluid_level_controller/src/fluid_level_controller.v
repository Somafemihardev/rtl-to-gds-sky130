// =============================================================================
// fluid_level_controller.v
// -----------------------------------------------------------------------------
// Finite-state machine that keeps a tank between two level probes.
//
//   Probes (1 = liquid touching the probe):
//     sensor_overflow  - emergency level, above HIGH
//     sensor_high      - stop filling here
//     sensor_low       - start filling below here
//
//   Behaviour
//     * Below LOW the pump runs until the liquid reaches HIGH, then stops.
//       Between LOW and HIGH the pump keeps its previous state (hysteresis),
//       so it does not switch on and off rapidly around a single level.
//     * The controller goes to FAULT (pump off, alarm on) when:
//         - the OVERFLOW probe is wet                         -> F_OVERFLOW
//         - the probes disagree (an upper probe is wet while a
//           lower one is dry), i.e. a sensor or wire failed    -> F_SENSOR
//         - the pump runs for FILL_TIMEOUT cycles without the
//           liquid reaching HIGH (dry source, blocked inlet)   -> F_TIMEOUT
//     * A FAULT is only left when the operator presses fault_clear AND the
//       probes are healthy again.
//     * After reset the controller waits until the probe filters have
//       settled, so the pump never pulses at power-up.
//
//   States
//     S_IDLE  : system disabled, pump off
//     S_FILL  : pump on
//     S_HOLD  : pump off, level above LOW
//     S_FAULT : pump off, alarm on
//
// Outputs are registered (computed from the next state), so pump_on and
// alarm come straight from flip-flops and cannot glitch.
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module fluid_level_controller #(
    parameter integer DEBOUNCE_CYCLES = 16,        // probe must be stable this long
    parameter integer FILL_TIMEOUT    = 1_000_000  // longest allowed pump run (cycles)
) (
    input  wire       clk,
    input  wire       rst_n,            // asynchronous, active-low reset
    input  wire       enable,           // system on/off (synchronous to clk)
    input  wire       fault_clear,      // operator acknowledge (synchronous to clk)
    input  wire       sensor_low,       // 1 = liquid at or above the LOW probe
    input  wire       sensor_high,      // 1 = liquid at or above the HIGH probe
    input  wire       sensor_overflow,  // 1 = liquid at or above the OVERFLOW probe
    output reg        pump_on,          // drives the inlet pump / valve
    output reg        alarm,            // fault indicator
    output wire [1:0] state,            // present state, for a display or debugging
    output reg  [1:0] fault_code        // cause of the current fault
);

    // ---- State and fault encodings --------------------------------------------
    localparam [1:0] S_IDLE  = 2'd0,
                     S_FILL  = 2'd1,
                     S_HOLD  = 2'd2,
                     S_FAULT = 2'd3;

    localparam [1:0] F_NONE     = 2'd0,
                     F_OVERFLOW = 2'd1,
                     F_SENSOR   = 2'd2,
                     F_TIMEOUT  = 2'd3;

    // ---- 1. Clean up the three probe signals --------------------------------
    wire lvl_low, lvl_high, lvl_ovf;

    debounce #(.STABLE_CYCLES(DEBOUNCE_CYCLES)) u_db_low (
        .clk(clk), .rst_n(rst_n), .din(sensor_low),      .dout(lvl_low));
    debounce #(.STABLE_CYCLES(DEBOUNCE_CYCLES)) u_db_high (
        .clk(clk), .rst_n(rst_n), .din(sensor_high),     .dout(lvl_high));
    debounce #(.STABLE_CYCLES(DEBOUNCE_CYCLES)) u_db_ovf (
        .clk(clk), .rst_n(rst_n), .din(sensor_overflow), .dout(lvl_ovf));

    // ---- 2. Wait for the filters to settle after reset -------------------------
    localparam integer SETTLE_CYCLES = DEBOUNCE_CYCLES + 3;
    localparam integer SW            = $clog2(SETTLE_CYCLES + 1);
    localparam integer SETTLE_LAST   = SETTLE_CYCLES - 1;

    reg [SW-1:0] settle_cnt;
    reg          ready;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            settle_cnt <= {SW{1'b0}};
            ready      <= 1'b0;
        end else if (!ready) begin
            if (settle_cnt == SETTLE_LAST[SW-1:0])
                ready <= 1'b1;
            settle_cnt <= settle_cnt + 1'b1;
        end
    end

    // ---- 3. Probe consistency checks ------------------------------------------
    // A wet upper probe above a dry lower one cannot happen physically,
    // so it means a probe or its wiring has failed.
    wire sensor_bad = (lvl_high & ~lvl_low) | (lvl_ovf & ~lvl_high);
    wire overflow   = lvl_ovf & ~sensor_bad;

    // ---- 4. Fill timer (dry-source / blocked-inlet protection) ----------------
    localparam integer TW         = $clog2(FILL_TIMEOUT + 1);
    localparam integer TIMER_LAST = FILL_TIMEOUT - 1;

    reg  [TW-1:0] fill_timer;
    wire          timeout = (fill_timer >= TIMER_LAST[TW-1:0]);

    // ---- 5. Next-state logic ------------------------------------------------
    reg [1:0] state_r, next_state, next_fault;

    always @(*) begin
        next_state = state_r;
        next_fault = fault_code;

        case (state_r)
            S_IDLE:
                if (enable && ready)
                    next_state = lvl_low ? S_HOLD : S_FILL;

            S_FILL:
                if (!enable)
                    next_state = S_IDLE;
                else if (lvl_high)
                    next_state = S_HOLD;
                else if (timeout) begin
                    next_state = S_FAULT;
                    next_fault = F_TIMEOUT;
                end

            S_HOLD:
                if (!enable)
                    next_state = S_IDLE;
                else if (!lvl_low)
                    next_state = S_FILL;

            S_FAULT:
                if (fault_clear && !sensor_bad && !overflow) begin
                    next_state = S_IDLE;
                    next_fault = F_NONE;
                end

            default:
                next_state = S_IDLE;
        endcase

        // Sensor failures and overflow take priority in every other state,
        // even when the system is disabled.
        if (state_r != S_FAULT && ready && (sensor_bad || overflow)) begin
            next_state = S_FAULT;
            next_fault = sensor_bad ? F_SENSOR : F_OVERFLOW;
        end
    end

    // ---- 6. Registers -----------------------------------------------------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_r    <= S_IDLE;
            fault_code <= F_NONE;
            pump_on    <= 1'b0;
            alarm      <= 1'b0;
            fill_timer <= {TW{1'b0}};
        end else begin
            state_r    <= next_state;
            fault_code <= next_fault;
            pump_on    <= (next_state == S_FILL);
            alarm      <= (next_state == S_FAULT);
            fill_timer <= (state_r == S_FILL) ? fill_timer + 1'b1 : {TW{1'b0}};
        end
    end

    assign state = state_r;

endmodule

`default_nettype wire

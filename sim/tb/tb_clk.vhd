----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- testbench of CORE/vhdl/clk.vhd and CORE/vhdl/x16_reset.vhd
--
-- Run: scripts/sim.sh tb clk
-- sim-deps: CORE/vhdl/clk.vhd CORE/vhdl/x16_reset.vhd
--
-- Checks, with Xilinx's own MMCM and XPM models:
--   - every reset is active before the MMCM locks, and each domain's reset is released after it;
--   - the three periods, averaged over 1000 cycles; mem_clk has ten cycles per cpu_clk cycle, edges aligned;
--   - with the reset requests wired as M2M's top file does, the X16's reset sequence for: power-on with a
--     long QNICE hold (ROM loading), a wait for the SDRAM after it, soft reset, hard reset, SMC reset, SMC power off, and a request
--     that comes back while the CPU side is still waiting. Each time both sides are in reset together,
--     and the pixel side is released before the CPU side;
--   - an SMC request does not touch the clock generator's resets, so the picture and the menu stay.
--
-- GNU GPL v3 or later.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_clk is
end entity tb_clk;

architecture sim of tb_clk is

   constant C_CPU_PERIOD : time := 125 ns;

   signal sys_clk       : std_logic := '0';
   signal cpu_clk       : std_logic;
   signal pix_clk       : std_logic;
   signal mem_clk       : std_logic;
   signal cpu_rst       : std_logic;
   signal pix_rst       : std_logic;
   signal mem_rst       : std_logic;

   signal m2m_reset     : std_logic := '0';   -- M2M's main_reset_m2m
   signal core_reset    : std_logic := '0';   -- M2M's main_reset_core
   signal qnice_reset   : std_logic := '1';   -- M2M's main_qnice_reset: on from configuration
   signal reset_hard    : std_logic;
   signal reset_soft    : std_logic;
   signal smc_reset_req : std_logic := '0';
   signal smc_power_off : std_logic := '0';
   signal ram_wait      : std_logic := '0';   -- SDRAM needed and not ready

   signal cpu_reset_n   : std_logic;
   signal pix_reset_n   : std_logic;

   -- order monitor
   signal order_errors  : natural := 0;       -- CPU side out of reset while the pixel side is in reset
   signal cpu_releases  : natural := 0;
   signal pix_released  : time := 0 ns;
   signal cpu_released  : time := 0 ns;
   signal clk_rst_seen  : natural := 0;       -- rising edges of clk.vhd's resets

begin

   sys_clk <= not sys_clk after 5 ns;

   i_clk : entity work.clk
      port map (
         sys_clk_i => sys_clk,
         cpu_clk_o => cpu_clk,
         cpu_rst_o => cpu_rst,
         pix_clk_o => pix_clk,
         pix_rst_o => pix_rst,
         mem_clk_o => mem_clk,
         mem_rst_o => mem_rst
      );

   -- as in M2M/vhdl/top_mega65-r6.vhd, lines 815-816
   reset_hard <= m2m_reset or qnice_reset or cpu_rst;
   reset_soft <= core_reset or qnice_reset;

   i_reset : entity work.x16_reset
      port map (
         cpu_clk_i           => cpu_clk,
         pix_clk_i           => pix_clk,
         reset_hard_i        => reset_hard,
         reset_soft_i        => reset_soft,
         smc_reset_req_i     => smc_reset_req,
         smc_power_off_req_i => smc_power_off,
         ram_wait_i          => ram_wait,
         cpu_reset_n_o       => cpu_reset_n,
         pix_reset_n_o       => pix_reset_n
      );

   p_release_pix : process (pix_reset_n)
   begin
      if rising_edge(pix_reset_n) then
         pix_released <= now;
      end if;
   end process;

   p_release_cpu : process (cpu_reset_n)
   begin
      if rising_edge(cpu_reset_n) then
         cpu_released <= now;
         cpu_releases <= cpu_releases + 1;
         if pix_reset_n /= '1' then
            order_errors <= order_errors + 1;
         end if;
      end if;
   end process;

   p_clk_rst : process (cpu_rst, pix_rst, mem_rst)
   begin
      if rising_edge(cpu_rst) or rising_edge(pix_rst) or rising_edge(mem_rst) then
         clk_rst_seen <= clk_rst_seen + 1;
      end if;
   end process;

   p_watchdog : process
   begin
      wait for 5 ms;
      report "FAIL  watchdog: not finished after 5 ms" severity failure;
      wait;
   end process;

   p_main : process
      variable fails  : natural := 0;
      variable checks : natural := 0;
      variable before : natural;
      variable clk_rst_at_lock : natural;

      procedure check (name : string; ok : boolean; detail : string) is
      begin
         checks := checks + 1;
         if ok then
            report "PASS  " & name & ": " & detail;
         else
            report "FAIL  " & name & ": " & detail severity error;
            fails := fails + 1;
         end if;
      end procedure;

      procedure check_period (name : string; signal clk : in std_logic; expected : time) is
         variable t0, period : time;
      begin
         wait until rising_edge(clk);
         t0 := now;
         for i in 1 to 1000 loop
            wait until rising_edge(clk);
         end loop;
         period := (now - t0) / 1000;
         check(name, abs (period - expected) <= 2 ps,
               "period " & time'image(period) & ", expected " & time'image(expected));
      end procedure;

      -- Over 1000 cycles of cpu_clk: ten of mem_clk in each, and the rising edges at the same moment
      procedure check_aligned is
         variable count, wrong_count, wrong_edge : natural := 0;
      begin
         wait until rising_edge(cpu_clk);
         wait for 6 ns;                                  -- between two edges of mem_clk
         for i in 1 to 1000 loop
            count := 0;
            loop
               wait until rising_edge(mem_clk);
               count := count + 1;
               wait for 1 ps;
               exit when cpu_clk'last_event < 1 ns and cpu_clk = '1';
               exit when count = 20;
            end loop;
            if count /= 10 then
               wrong_count := wrong_count + 1;
            end if;
            if cpu_clk'last_event /= mem_clk'last_event then
               wrong_edge := wrong_edge + 1;
            end if;
            wait for 6 ns;
         end loop;
         check("mem_clk and cpu_clk", wrong_count = 0 and wrong_edge = 0,
               integer'image(wrong_count) & " cycles without ten of mem_clk, " & integer'image(wrong_edge) & " edges not aligned");
      end procedure;

      procedure cpu_cycles (n : positive) is
      begin
         for i in 1 to n loop
            wait until rising_edge(cpu_clk);
         end loop;
         wait for 1 ns;
      end procedure;

      -- After a request ended at t_end: one release, pixel side first, CPU side after hold + 2 us
      procedure check_release (name : string; t_end : time; hold : time) is
         variable expected : time;
      begin
         if cpu_reset_n /= '1' then
            wait until cpu_reset_n = '1' for hold + 10 us;
         end if;
         wait for 1 ns;
         expected := hold + 17 * C_CPU_PERIOD;
         check(name & ", released", cpu_reset_n = '1' and pix_reset_n = '1', "both sides out of reset");
         check(name & ", order", pix_released > t_end and pix_released < cpu_released,
               "pixel side " & time'image(cpu_released - pix_released) & " before the CPU side");
         check(name & ", CPU side", abs ((cpu_released - t_end) - expected) <= 2 * C_CPU_PERIOD,
               time'image(cpu_released - t_end) & " after the request, expected about " & time'image(expected));
         check(name & ", once", cpu_releases = before + 1,
               integer'image(cpu_releases - before) & " release(s) of the CPU side");
      end procedure;

      variable t_end : time;
   begin
      -- 1. Power-on
      wait for 100 ns;
      check("before lock, clock resets", cpu_rst = '1' and pix_rst = '1' and mem_rst = '1', "all active");
      check("before lock, X16 resets", cpu_reset_n = '0' and pix_reset_n = '0', "both active");
      if cpu_rst = '1' then
         wait until cpu_rst = '0' for 200 us;
      end if;
      wait for 1 ns;
      check("lock", cpu_rst = '0' and pix_rst = '0' and mem_rst = '0', "clock resets released at " & time'image(now));
      clk_rst_at_lock := clk_rst_seen;

      -- 2. Frequencies
      check_period("cpu_clk   8 MHz", cpu_clk, 125 ns);
      check_period("pix_clk  25 MHz", pix_clk, 40 ns);
      check_period("mem_clk  80 MHz", mem_clk, 12.5 ns);
      check_aligned;

      -- 3. QNICE still holds the reset (it is loading the ROM), then lets go
      check("ROM loading", cpu_releases = 0 and cpu_reset_n = '0' and pix_reset_n = '0',
            "X16 in reset since power-on, " & time'image(now));
      before := cpu_releases;
      cpu_cycles(1);
      qnice_reset <= '0';
      t_end := now;
      check_release("power-on", t_end, 0 ns);

      -- 4. M2M soft reset (short press)
      before := cpu_releases;
      core_reset <= '1';
      cpu_cycles(20);
      check("soft reset, asserted", cpu_reset_n = '0' and pix_reset_n = '0', "both sides in reset");
      core_reset <= '0';
      t_end := now;
      check_release("soft reset", t_end, 0 ns);

      before := cpu_releases;
      core_reset <= '1';
      cpu_cycles(20);
      ram_wait <= '1';
      core_reset <= '0';
      cpu_cycles(100);
      check("SDRAM not ready", cpu_reset_n = '0' and pix_reset_n = '0', "still in reset after M2M's reset has ended");
      ram_wait <= '0';
      t_end := now;
      check_release("SDRAM ready", t_end, 0 ns);

      -- 5. M2M hard reset (long press): M2M asserts both
      before := cpu_releases;
      core_reset <= '1';
      cpu_cycles(20);
      m2m_reset <= '1';
      cpu_cycles(20);
      check("hard reset, asserted", cpu_reset_n = '0' and pix_reset_n = '0', "both sides in reset");
      core_reset <= '0';
      cpu_cycles(40);
      check("hard reset, alone", cpu_reset_n = '0' and pix_reset_n = '0', "still in reset with main_reset_m2m only");
      m2m_reset <= '0';
      t_end := now;
      check_release("hard reset", t_end, 0 ns);

      -- 6. SMC reset and power off: one-cycle requests
      before := cpu_releases;
      smc_reset_req <= '1';
      cpu_cycles(1);
      smc_reset_req <= '0';
      t_end := now;
      cpu_cycles(4);
      check("SMC reset, asserted", cpu_reset_n = '0' and pix_reset_n = '0', "both sides in reset");
      check_release("SMC reset", t_end, 255 * C_CPU_PERIOD);

      before := cpu_releases;
      smc_power_off <= '1';
      cpu_cycles(1);
      smc_power_off <= '0';
      t_end := now;
      cpu_cycles(4);
      check("SMC power off, asserted", cpu_reset_n = '0' and pix_reset_n = '0', "both sides in reset");
      check_release("SMC power off", t_end, 255 * C_CPU_PERIOD);

      -- 7. A request returns between the two releases: the sequence starts again
      before := cpu_releases;
      core_reset <= '1';
      cpu_cycles(10);
      core_reset <= '0';
      cpu_cycles(8);
      check("interrupted release", pix_reset_n = '1' and cpu_reset_n = '0', "pixel side out, CPU side waiting");
      core_reset <= '1';
      cpu_cycles(4);
      check("interrupted release, again", pix_reset_n = '0' and cpu_reset_n = '0', "both sides back in reset");
      core_reset <= '0';
      t_end := now;
      check_release("interrupted release", t_end, 0 ns);

      -- 8. Whole run
      check("order, whole run", order_errors = 0,
            integer'image(order_errors) & " releases of the CPU side with the pixel side in reset");
      check("clock resets, whole run", clk_rst_seen = clk_rst_at_lock,
            integer'image(clk_rst_seen - clk_rst_at_lock) & " assertions of clk.vhd's resets after lock");

      report "tb_clk: " & integer'image(checks) & " checks, " & integer'image(fails) & " failed";
      assert fails = 0 report "tb_clk: FAILED" severity failure;
      report "tb_clk: PASSED";
      std.env.finish;
      wait;
   end process;

end architecture sim;

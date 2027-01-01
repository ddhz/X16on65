----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- testbench of our debouncer in M2M (patches/0007), alone and in M2M's reset manager
--
-- Run: scripts/sim.sh tb debounce
-- sim-deps: M2M/vhdl/debounce.vhd M2M/vhdl/reset_manager.vhd
--
-- Clock 100 kHz, so 1 ms = 100 cycles. Checks:
--   - with initial = '0' and '1': level at power-on and in reset; a new level is taken after the stable time, not before;
--     bounces and pulses that are too short never pass, and each bounce starts the time again;
--   - reset manager: at power-on, without any key, framework and core are reset and released; a short press resets the core only,
--     a press of more than 1.5 s both; a bounce does nothing.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

entity tb_debounce is
end entity tb_debounce;

architecture sim of tb_debounce is

   constant C_FREQ   : integer := 100_000;
   constant C_PERIOD : time    := 10 us;
   constant C_MS     : integer := C_FREQ / 1000;
   constant C_STABLE : integer := 2 * C_MS;   -- stable_time => 2

   signal clk      : std_logic := '0';
   signal reset_n  : std_logic := '1';
   signal button   : std_logic_vector(0 to 1) := "01";
   signal result   : std_logic_vector(0 to 1);
   signal btn_n    : std_logic := '1';
   signal m2m_n    : std_logic;
   signal core_n   : std_logic;
   signal done     : std_logic_vector(0 to 2) := "000";

begin

   clk <= not clk after C_PERIOD / 2 when done /= "111";

   gen_dut : for i in 0 to 1 generate
      constant C_INIT : std_logic := std_logic'val(std_logic'pos('0') + i);
   begin
      i_dut : entity work.debounce
         generic map (initial => C_INIT, clk_freq => C_FREQ, stable_time => 2)
         port map (clk => clk, reset_n => reset_n, button => button(i), result => result(i));

      p_test : process
         procedure cycles(n : integer) is
         begin
            for k in 1 to n loop wait until falling_edge(clk); end loop;
         end procedure;

         -- cycles until result has the level v
         procedure expect_change(v : std_logic) is
            variable n : integer := 0;
         begin
            while result(i) /= v loop
               cycles(1);
               n := n + 1;
               assert n < C_STABLE + 10 report "no change to " & std_logic'image(v) severity failure;
            end loop;
            assert n >= C_STABLE report "too early: " & integer'image(n) severity failure;
            assert n <= C_STABLE + 4 report "too late: " & integer'image(n) severity failure;
         end procedure;

         procedure expect_still(v : std_logic; n : integer) is
         begin
            for k in 1 to n loop
               cycles(1);
               assert result(i) = v report "changed without reason" severity failure;
            end loop;
         end procedure;
      begin
         wait for 1 ns;
         assert result(i) = C_INIT report "wrong level at power-on" severity failure;
         expect_still(C_INIT, 3 * C_STABLE);

         -- pulses just too short, in both levels' directions
         for k in 1 to 5 loop
            button(i) <= not C_INIT; expect_still(C_INIT, C_STABLE - 2);
            button(i) <= C_INIT;     expect_still(C_INIT, 1);
         end loop;
         expect_still(C_INIT, 2 * C_STABLE);

         -- bounce, then stable: the time counts from the last bounce
         for k in 1 to 20 loop
            button(i) <= not button(i); expect_still(C_INIT, 3 * k);
         end loop;
         button(i) <= C_INIT;     expect_still(C_INIT, 5);
         button(i) <= not C_INIT; expect_change(not C_INIT);
         expect_still(not C_INIT, 3 * C_STABLE);

         -- and back, with a dropout
         button(i) <= C_INIT;     expect_still(not C_INIT, C_STABLE / 2);
         button(i) <= not C_INIT; expect_still(not C_INIT, 1);
         button(i) <= C_INIT;     expect_change(C_INIT);

         -- the reset gives `initial` at once, the button held in it is taken after the full time
         button(i) <= not C_INIT; expect_change(not C_INIT);
         done(i) <= '1';
         wait until reset_n = '0';
         wait for 1 ns;
         assert result(i) = C_INIT report "wrong level in reset" severity failure;
         wait until reset_n = '1';
         expect_change(not C_INIT);
         wait;
      end process p_test;
   end generate gen_dut;

   i_reset_manager : entity work.reset_manager
      generic map (BOARD_CLK_SPEED => C_FREQ)
      port map (clk => clk, reset_n => btn_n, reset_m2m_n_o => m2m_n, reset_core_n_o => core_n);

   p_manager : process
      procedure ms(n : integer) is
      begin
         for k in 1 to n * C_MS loop wait until falling_edge(clk); end loop;
      end procedure;
      procedure expect(m, c : std_logic; what : string) is
      begin
         assert m2m_n = m and core_n = c report what severity failure;
      end procedure;
   begin
      ms(1);    expect('0', '0', "no reset at power-on");
      ms(17);   expect('0', '0', "power-on reset too short");
      ms(100);  expect('1', '1', "power-on reset does not end");
      btn_n <= '0'; ms(15);
      btn_n <= '1'; ms(1);
      btn_n <= '0'; ms(15); expect('1', '1', "a bounce resets");
      btn_n <= '1'; ms(100);
      btn_n <= '0'; ms(300); expect('1', '0', "short press: core only");
      btn_n <= '1'; ms(100); expect('1', '1', "short press does not end");
      btn_n <= '0'; ms(1600); expect('0', '0', "long press: both");
      btn_n <= '1'; ms(100); expect('1', '1', "long press does not end");

      assert done(0 to 1) = "11" report "debouncer tests not finished" severity failure;
      wait for 3 ns;
      reset_n <= '0'; ms(5);
      reset_n <= '1'; ms(5);
      report "tb_debounce: passed";
      done(2) <= '1';
      wait;
   end process p_manager;

end architecture sim;

----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- testbench of the headphone volume: M2M's I2C controller and a model of the audio chip
--
-- Run: scripts/sim.sh tb headphones
-- sim-deps: M2M/vhdl/i2c/cpu_to_i2c_master.vhd M2M/vhdl/i2c/i2c_master.vhd M2M/vhdl/i2c/i2c_controller.vhd
-- sim-deps: M2M/vhdl/i2c/rtc_master.vhd M2M/vhdl/i2c/rtc_controller.vhd M2M/vhdl/qnice_arbit.vhd M2M/vhdl/i2c/rtc_wrapper.vhd
-- sim-deps: sim/models/i2c_slave.vhd
--
-- QNICE's side does what the firmware does (X16_HP_SET in m2m-rom.asm), with the words of sim/programs/headphones.txt;
-- scripts/headphones-test.py checks that the firmware writes these. Wiring and clock as in framework.vhd.
--
-- Checks: the clock chip on bus 0 is read after the reset as before, and its time is kept; for each menu line the AK4432 on bus 5
-- (address 0x19) gets one transfer of five bytes: command 0xC0, register 0x0004, left, right, with 0x18 = 0 dB and 0.5 dB per step;
-- the status still says "idle" right after the start; without an acknowledge the transfer ends by itself, the
-- status says so in one read, and the next transfer works; times of the transfer.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_headphones is
end entity tb_headphones;

architecture sim of tb_headphones is

   signal clk      : std_logic := '0';
   signal rst      : std_logic := '1';
   signal finished : boolean   := false;

   signal rtc      : std_logic_vector(64 downto 0);
   signal i2c_wait : std_logic;
   signal i2c_ce   : std_logic := '0';
   signal i2c_we   : std_logic := '0';
   signal i2c_addr : std_logic_vector(27 downto 0) := (others => '0');
   signal i2c_wr   : std_logic_vector(15 downto 0) := (others => '0');
   signal i2c_rd   : std_logic_vector(15 downto 0);

   signal scl, sda         : std_logic_vector(7 downto 0);
   signal scl_out, sda_out : std_logic_vector(7 downto 0);

   signal chip_there : boolean := true;
   signal chip_count : natural;                           -- transfers finished with a stop
   signal chip_bytes : natural;                           -- bytes of the last one, without the address
   signal chip_data  : std_logic_vector(127 downto 0);    -- they, the first one in bits 7 to 0

begin

   clk <= not clk after 10 ns when not finished;

   i_rtc_wrapper : entity work.rtc_wrapper
      generic map (
         G_BOARD       => "MEGA65_R6",
         G_I2C_CLK_DIV => 250
      )
      port map (
         clk_i         => clk,
         rst_i         => rst,
         rtc_o         => rtc,
         rtc_wait_o    => open,
         rtc_ce_i      => '0',
         rtc_we_i      => '0',
         rtc_addr_i    => (others => '0'),
         rtc_wr_data_i => (others => '0'),
         rtc_rd_data_o => open,
         i2c_wait_o    => i2c_wait,
         i2c_ce_i      => i2c_ce,
         i2c_we_i      => i2c_we,
         i2c_addr_i    => i2c_addr,
         i2c_wr_data_i => i2c_wr,
         i2c_rd_data_o => i2c_rd,
         scl_in_i      => scl,
         sda_in_i      => sda,
         scl_out_o     => scl_out,
         sda_out_o     => sda_out
      ); -- i_rtc_wrapper

   -- Open collector with pull-up resistors
   g_bus : for i in 0 to 7 generate
      scl(i) <= 'H';
      sda(i) <= 'H';
      scl(i) <= '0' when scl_out(i) = '0' else 'Z';
      sda(i) <= '0' when sda_out(i) = '0' else 'Z';
   end generate g_bus;

   -- Clock chip RV-3032: every register reads 0x12, a valid date
   i_rtc_chip : entity work.i2c_slave
      generic map (G_ADDRESS => "1010001", G_READ => x"12")
      port map (scl_io => scl(0), sda_io => sda(0), there_i => true, count_o => open, bytes_o => open, data_o => open);

   -- Audio chip AK4432
   i_audio_chip : entity work.i2c_slave
      generic map (G_ADDRESS => "0011001", G_READ => x"FF")
      port map (scl_io => scl(5), sda_io => sda(5), there_i => chip_there, count_o => chip_count, bytes_o => chip_bytes, data_o => chip_data);

   g_others : for i in 1 to 7 generate
      g_unused : if i /= 5 generate
         assert to_x01(scl(i)) /= '0' and to_x01(sda(i)) /= '0' report "activity on bus " & integer'image(i) severity failure;
      end generate g_unused;
   end generate g_others;

   p_main : process

      -- QNICE: signals change after its rising edge, data is taken just before the next one
      procedure qnice(we : std_logic; addr : natural; data : std_logic_vector(15 downto 0)) is
      begin
         wait until rising_edge(clk);
         i2c_ce   <= '1' after 1 ns;
         i2c_we   <= we after 1 ns;
         i2c_addr <= std_logic_vector(to_unsigned(addr, 28)) after 1 ns;
         i2c_wr   <= data after 1 ns;
         loop
            wait for 19 ns;
            exit when i2c_wait /= '1';
            wait until rising_edge(clk);
         end loop;
      end procedure qnice;

      procedure pause is                                    -- the CPU's other instructions
      begin
         wait until rising_edge(clk);
         i2c_ce <= '0' after 1 ns;
         i2c_we <= '0' after 1 ns;
         for i in 1 to 10 loop
            wait until rising_edge(clk);
         end loop;
      end procedure pause;

      -- Until bit 0 of the status has this value. Returns all bits seen: "no acknowledge" comes 5 us before "idle", and reading clears it
      procedure wait_idle(value : std_logic; status : out std_logic_vector(15 downto 0)) is
         variable start : time;
         variable last  : std_logic_vector(15 downto 0);
      begin
         start  := now;
         status := (others => '0');
         loop
            qnice('0', 16#F1#, x"0000");
            last   := i2c_rd;
            status := status or last;
            pause;
            exit when last(0) = value;
            assert now - start < 2 ms report "the I2C controller does not become " & std_logic'image(value) severity failure;
         end loop;
      end procedure wait_idle;

      type words_t is array (0 to 3) of std_logic_vector(15 downto 0);

      procedure send(words : words_t; acknowledged : boolean) is
         variable status : std_logic_vector(15 downto 0);
         variable start  : time;
         variable begun  : time;
         variable count  : natural;
      begin
         count := chip_count;
         wait_idle('1', status);
         for i in 0 to 2 loop
            qnice('1', i, words(i));
            pause;
         end loop;
         qnice('1', 16#F0#, words(3));
         start := now;
         pause;
         qnice('0', 16#F1#, x"0000");
         assert i2c_rd(0) = '1' report "status not idle right after the start: the firmware could wait more simply" severity warning;
         pause;
         wait_idle('0', status);
         begun := now;
         wait_idle('1', status);
         report "begins after " & time'image(begun - start) & ", ends after " & time'image(now - start);
         -- The routine's limit is 16384 status reads, each longer than 0.2 us (10 clocks)
         assert begun - start < 100 us and now - start < 1 ms report "slower than the firmware expects" severity failure;
         assert (status(2) = '0') = acknowledged report "status " & to_hstring(status) & ": wrong acknowledge bit" severity failure;
         qnice('0', 16#F1#, x"0000");
         assert i2c_rd = x"0001" report "status " & to_hstring(i2c_rd) & " after the end" severity failure;
         pause;
         wait for 20 us;
         if acknowledged then
            assert chip_count = count + 1 report integer'image(chip_count - count) & " transfers instead of one" severity failure;
         else
            assert chip_count = count report "the chip was not there" severity failure;
         end if;
      end procedure send;

      procedure check_chip(level : integer) is
         variable volume : std_logic_vector(7 downto 0);
      begin
         volume := std_logic_vector(to_unsigned(16#18# - 2 * level, 8));
         assert chip_bytes = 5 report integer'image(chip_bytes) & " bytes" severity failure;
         assert chip_data(7 downto 0) = x"C0" report "command " & to_hstring(chip_data(7 downto 0)) severity failure;
         assert chip_data(23 downto 8) = x"0400" report "register " & to_hstring(chip_data(15 downto 8)) & to_hstring(chip_data(23 downto 16))
            severity failure;
         assert chip_data(39 downto 24) = volume & volume
            report integer'image(level) & " dB: right, left = " & to_hstring(chip_data(39 downto 24)) severity failure;
      end procedure check_chip;

      file     f      : text open read_mode is "../../programs/headphones.txt";
      variable l      : line;
      variable level  : integer;
      variable words  : words_t;
      variable lines  : natural := 0;
      variable time_before : std_logic_vector(64 downto 0);
   begin
      wait for 1 us;
      wait until rising_edge(clk);
      rst <= '0';
      wait until rtc(64) = '1' for 5 ms;
      assert rtc(64) = '1' and rtc(55 downto 0) = x"12121212121212" report "clock chip not read: " & to_hstring(rtc) severity failure;
      time_before := rtc;

      while not endfile(f) loop
         readline(f, l);
         next when l'length = 0 or l(l'left to l'left + 1) = "--";
         read(l, level);
         for i in words'range loop
            hread(l, words(i));
         end loop;
         send(words, true);
         check_chip(level);

         -- The same without a chip, then again with it
         chip_there <= false;
         send(words, false);
         chip_there <= true;
         send(words, true);
         check_chip(level);
         lines := lines + 1;
      end loop;
      assert lines = 4 report integer'image(lines) & " levels in headphones.txt" severity failure;
      assert rtc = time_before report "the clock has changed" severity failure;     -- 8 ms: no second has passed
      report "tb_headphones: passed";
      finished <= true;
      wait;
   end process p_main;

end architecture sim;

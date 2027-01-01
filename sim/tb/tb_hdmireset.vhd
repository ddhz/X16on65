----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- why HDMI sometimes stays blue after a reset (patches/0003)
--
-- Run: scripts/sim.sh tb hdmireset
-- sim-deps: M2M/vhdl/memory/avm_decrease.vhd M2M/vhdl/memory/avm_arbit.vhd M2M/vhdl/memory/avm_arbit_general.vhd M2M/vhdl/controllers/hyperram/hyperram_errata.vhd M2M/vhdl/controllers/hyperram/hyperram_config.vhd M2M/vhdl/controllers/hyperram/hyperram_ctrl.vhd M2M/vhdl/av_pipeline/ascal.vhd
--
-- M2M's own scaler, bus adapter, arbiter and HyperRAM controller, connected as in digital_pipeline.vhd and framework.vhd, with a
-- small picture. Behind the controller only a stub: it answers reads with zeros, so the picture's contents are not checked.
-- The reset (hr_rst) comes 8 times, by turns while the scaler writes and while it does not. After each one the scaler must
-- get data from the memory again.
--
-- Two copies: M2M as it is, and one where the scaler's write request is held back for 4 cycles after the reset.
-- Passes if the copy as it is fails exactly after the resets that came during a write, and the other one never.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity hdmi_path is
   generic (G_HOLD : boolean);
   port (
      i_clk, o_clk, hr_clk    : in std_logic;
      i_vs, i_hs, i_de        : in std_logic;
      done_o                  : out boolean := false;
      -- resets during a write, others; how many of each left the picture dead
      in_write_o, idle_o, dead_in_write_o, dead_idle_o : out natural := 0
   );
end entity hdmi_path;

architecture sim of hdmi_path is
   signal rst      : std_logic := '1';
   signal rst_na   : std_logic;
   signal hold     : std_logic_vector(3 downto 0) := (others => '1');
   signal a_write, a_write_in, a_read, a_valid, a_wait : std_logic;
   signal a_addr   : std_logic_vector(18 downto 0);
   signal a_wdata, a_rdata : std_logic_vector(127 downto 0);
   signal a_be     : std_logic_vector(15 downto 0);
   signal a_count  : std_logic_vector(7 downto 0);

   type bus_t is record
      write, read : std_logic;
      addr        : std_logic_vector(31 downto 0);
      wdata       : std_logic_vector(15 downto 0);
      be          : std_logic_vector(1 downto 0);
      count       : std_logic_vector(7 downto 0);
   end record;
   signal d, m, e, c : bus_t;                              -- after the adapter, arbiter, errata stage, configurator
   type back_t is record
      rdata       : std_logic_vector(15 downto 0);
      valid, busy : std_logic;
   end record;
   signal db, mb, eb, cb : back_t;

   signal no_rdata           : std_logic_vector(31 downto 0);   -- the two masters that are not there
   signal no_valid, no_wait  : std_logic_vector(1 downto 0);
   signal hb_read, hb_ie : std_logic;
   signal hb_read_d      : std_logic_vector(3 downto 0) := (others => '0');
   signal beats          : natural := 0;
begin
   d.addr(31 downto 22) <= (others => '0');
   rst_na <= not rst;

   p_hold : process (hr_clk)
   begin
      if rising_edge(hr_clk) then
         hold <= hold(2 downto 0) & '0';
         if rst = '1' then hold <= (others => '1'); end if;
         if a_valid = '1' then beats <= beats + 1; end if;
      end if;
   end process p_hold;
   a_write_in <= a_write and not hold(3) when G_HOLD else a_write;

   p_reset : process
      variable during_write : boolean;
      variable before       : natural;
   begin
      for i in 0 to 8 loop                                 -- 0: power-on
         if i > 0 then
            for k in 1 to 37 * i loop wait until rising_edge(hr_clk); end loop;
            during_write := i mod 2 = 1;
            if during_write then
               loop wait until rising_edge(hr_clk); exit when a_write = '1' and a_wait = '0'; end loop;
               wait for 1 ns;
               assert a_write = '1' severity failure;
            else
               loop wait until rising_edge(hr_clk); wait for 1 ns; exit when a_write = '0'; end loop;
            end if;
         end if;
         rst <= '1';
         wait for 2 us;
         wait until rising_edge(hr_clk);
         rst <= '0';
         wait for 700 us;                                  -- the controller waits 150 us; then some frames
         before := beats;
         wait for 300 us;                                  -- more than one output frame
         if i = 0 then
            assert beats - before > 500 report "no picture after power-on" severity failure;
         elsif during_write then
            in_write_o <= in_write_o + 1;
            if beats - before < 500 then dead_in_write_o <= dead_in_write_o + 1; end if;
         else
            idle_o <= idle_o + 1;
            if beats - before < 500 then dead_idle_o <= dead_idle_o + 1; end if;
         end if;
         report "held back = " & boolean'image(G_HOLD) & ", reset " & integer'image(i) & ", during a write = " & boolean'image(during_write)
              & ": " & integer'image(beats - before) & " words read in 300 us";
         wait for 0 ns;
      end loop;
      done_o <= true;
      wait;
   end process p_reset;

   i_ascal : entity work.ascal
      generic map (
         MASK => x"ff", RAMBASE => (others => '0'), RAMSIZE => to_unsigned(2**20, 32), INTER => false, HEADER => false, DOWNSCALE => false,
         DOWNSCALE_NN => true, BYTESWAP => true, ADAPTIVE => true, PALETTE => false, PALETTE2 => false, FRAC => 6, OHRES => 2048,
         IHRES => 1024, N_DW => 128, N_AW => 19, N_BURST => 128)
      port map (
         i_r => x"00", i_g => x"00", i_b => x"FF", i_hs => i_hs, i_vs => i_vs, i_fl => '0', i_de => i_de, i_ce => '1', i_clk => i_clk,
         o_r => open, o_g => open, o_b => open, o_hs => open, o_vs => open, o_de => open, o_vbl => open, o_brd => open,
         o_ce => '1', o_clk => o_clk, o_lltune => open, i_hdmax => open, i_vdmax => open, pal1_dr => open, pal2_dr => open,
         run => '1', freeze => '0', mode => "00000",
         htotal => 400, hsstart => 340, hsend => 360, hdisp => 320, hmin => 0, hmax => 319,
         vtotal => 50, vsstart => 43, vsend => 45, vdisp => 40, vmin => 0, vmax => 39,
         format => "01", poly_clk => '0', poly_dw => (others => '0'), poly_a => (others => '0'), poly_wr => '0',
         avl_clk => hr_clk, avl_waitrequest => a_wait, avl_readdata => a_rdata, avl_readdatavalid => a_valid, avl_burstcount => a_count,
         avl_writedata => a_wdata, avl_address => a_addr, avl_write => a_write, avl_read => a_read, avl_byteenable => a_be,
         reset_na => rst_na);

   i_decrease : entity work.avm_decrease
      generic map (G_SLAVE_ADDRESS_SIZE => 19, G_SLAVE_DATA_SIZE => 128, G_MASTER_ADDRESS_SIZE => 22, G_MASTER_DATA_SIZE => 16)
      port map (
         clk_i => hr_clk, rst_i => rst, s_avm_write_i => a_write_in, s_avm_read_i => a_read, s_avm_address_i => a_addr,
         s_avm_writedata_i => a_wdata, s_avm_byteenable_i => a_be, s_avm_burstcount_i => a_count, s_avm_readdata_o => a_rdata,
         s_avm_readdatavalid_o => a_valid, s_avm_waitrequest_o => a_wait,
         m_avm_write_o => d.write, m_avm_read_o => d.read, m_avm_address_o => d.addr(21 downto 0), m_avm_writedata_o => d.wdata,
         m_avm_byteenable_o => d.be, m_avm_burstcount_o => d.count, m_avm_readdata_i => db.rdata, m_avm_readdatavalid_i => db.valid,
         m_avm_waitrequest_i => db.busy);

   -- As in framework.vhd: 3 masters, of which only the scaler is active here
   i_arbiter : entity work.avm_arbit_general
      generic map (G_NUM_SLAVES => 3, G_FREQ_HZ => 100_000_000, G_ADDRESS_SIZE => 32, G_DATA_SIZE => 16)
      port map (
         clk_i => hr_clk, rst_i => rst,
         s_avm_write_i => d.write & "00", s_avm_read_i => d.read & "00", s_avm_address_i => d.addr & x"0000000000000000",
         s_avm_writedata_i => d.wdata & x"00000000", s_avm_byteenable_i => d.be & "0000", s_avm_burstcount_i => d.count & x"0000",
         s_avm_readdata_o(47 downto 32) => db.rdata, s_avm_readdata_o(31 downto 0) => no_rdata,
         s_avm_readdatavalid_o(2) => db.valid, s_avm_readdatavalid_o(1 downto 0) => no_valid,
         s_avm_waitrequest_o(2) => db.busy, s_avm_waitrequest_o(1 downto 0) => no_wait,
         m_avm_write_o => m.write, m_avm_read_o => m.read, m_avm_address_o => m.addr, m_avm_writedata_o => m.wdata,
         m_avm_byteenable_o => m.be, m_avm_burstcount_o => m.count, m_avm_readdata_i => mb.rdata, m_avm_readdatavalid_i => mb.valid,
         m_avm_waitrequest_i => mb.busy);

   i_errata : entity work.hyperram_errata
      port map (
         clk_i => hr_clk, rst_i => rst, s_avm_waitrequest_o => mb.busy, s_avm_write_i => m.write, s_avm_read_i => m.read,
         s_avm_address_i => m.addr, s_avm_writedata_i => m.wdata, s_avm_byteenable_i => m.be, s_avm_burstcount_i => m.count,
         s_avm_readdata_o => mb.rdata, s_avm_readdatavalid_o => mb.valid,
         m_avm_waitrequest_i => eb.busy, m_avm_write_o => e.write, m_avm_read_o => e.read, m_avm_address_o => e.addr,
         m_avm_writedata_o => e.wdata, m_avm_byteenable_o => e.be, m_avm_burstcount_o => e.count, m_avm_readdata_i => eb.rdata,
         m_avm_readdatavalid_i => eb.valid);

   i_config : entity work.hyperram_config
      generic map (G_LATENCY => 4)
      port map (
         clk_i => hr_clk, rst_i => rst, s_avm_write_i => e.write, s_avm_read_i => e.read, s_avm_address_i => e.addr,
         s_avm_writedata_i => e.wdata, s_avm_byteenable_i => e.be, s_avm_burstcount_i => e.count, s_avm_readdata_o => eb.rdata,
         s_avm_readdatavalid_o => eb.valid, s_avm_waitrequest_o => eb.busy,
         m_avm_write_o => c.write, m_avm_read_o => c.read, m_avm_address_o => c.addr, m_avm_writedata_o => c.wdata,
         m_avm_byteenable_o => c.be, m_avm_burstcount_o => c.count, m_avm_readdata_i => cb.rdata, m_avm_readdatavalid_i => cb.valid,
         m_avm_waitrequest_i => cb.busy);

   i_ctrl : entity work.hyperram_ctrl
      generic map (G_LATENCY => 4)
      port map (
         clk_i => hr_clk, rst_i => rst, avm_waitrequest_o => cb.busy, avm_write_i => c.write, avm_read_i => c.read, avm_address_i => c.addr,
         avm_writedata_i => c.wdata, avm_byteenable_i => c.be, avm_burstcount_i => c.count, avm_readdata_o => cb.rdata,
         avm_readdatavalid_o => cb.valid, count_long_o => open, count_short_o => open, hb_rstn_o => open, hb_csn_o => open,
         hb_ck_ddr_o => open, hb_dq_ddr_in_i => x"0000", hb_dq_ddr_out_o => open, hb_dq_oe_o => open, hb_dq_ie_i => hb_ie,
         hb_rwds_ddr_out_o => open, hb_rwds_oe_o => open, hb_rwds_in_i => '0', hb_read_o => hb_read);

   -- The memory chip: data from 4 cycles after the start of a read to its end
   hb_read_d <= hb_read_d(2 downto 0) & hb_read when rising_edge(hr_clk);
   hb_ie     <= hb_read and hb_read_d(3);
end architecture sim;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_hdmireset is
end entity tb_hdmireset;

architecture sim of tb_hdmireset is
   signal i_clk, o_clk, hr_clk : std_logic := '0';
   signal i_vs, i_hs, i_de     : std_logic := '0';
   signal x, y                 : natural := 0;
   signal done                 : boolean := false;
   type n_t is array (0 to 1) of natural;
   signal in_write, idle, dead_in_write, dead_idle : n_t;
   type b_t is array (0 to 1) of boolean;
   signal path_done : b_t;
begin
   i_clk  <= not i_clk  after 20 ns   when not done;
   o_clk  <= not o_clk  after 6.734 ns when not done;       -- 74.25 MHz
   hr_clk <= not hr_clk after 5 ns    when not done;

   -- 160 x 20 pixels, 200 x 24 in all: 192 us
   p_picture : process (i_clk)
   begin
      if rising_edge(i_clk) then
         if x = 199 then
            x <= 0;
            y <= (y + 1) mod 24;
         else
            x <= x + 1;
         end if;
         i_de <= '1' when x < 160 and y < 20 else '0';
         i_hs <= '1' when x >= 170 and x < 185 else '0';
         i_vs <= '1' when y = 21 else '0';
      end if;
   end process p_picture;

   gen_paths : for i in 0 to 1 generate
      i_path : entity work.hdmi_path
         generic map (G_HOLD => i = 1)
         port map (i_clk => i_clk, o_clk => o_clk, hr_clk => hr_clk, i_vs => i_vs, i_hs => i_hs, i_de => i_de, done_o => path_done(i),
                   in_write_o => in_write(i), idle_o => idle(i), dead_in_write_o => dead_in_write(i), dead_idle_o => dead_idle(i));
   end generate gen_paths;

   p_check : process
   begin
      wait until path_done(0) and path_done(1);
      for i in 0 to 1 loop
         report "held back = " & boolean'image(i = 1) & ": dead after " & integer'image(dead_in_write(i)) & " of " & integer'image(in_write(i))
              & " resets during a write, " & integer'image(dead_idle(i)) & " of " & integer'image(idle(i)) & " others";
      end loop;
      assert dead_in_write(0) = in_write(0) and dead_idle(0) = 0 report "M2M as it is does not behave as explained" severity failure;
      assert dead_in_write(1) = 0 and dead_idle(1) = 0 report "holding the write back is not enough" severity failure;
      report "tb_hdmireset: passed";
      done <= true;
      wait;
   end process p_check;
end architecture sim;
